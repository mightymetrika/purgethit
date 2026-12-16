#requires -Version 5.1
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$repo=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repo 'src\PurgethIt.psm1') -Force
$fixture=Join-Path $PSScriptRoot ('.fixture-'+[guid]::NewGuid().ToString('N'))
$root=Join-Path $fixture 'input'; $q=Join-Path $fixture 'quarantine'; $reports=Join-Path $fixture 'reports'
$null=New-Item -ItemType Directory -Path $root
$cfg=@{Root=$root;DefaultConfigPath=(Join-Path $repo 'config\default.json')}
$script:count=0
function Assert([bool]$ok,[string]$message) { if (-not $ok) { throw "FAIL: $message" }; $script:count++; Write-Host "PASS: $message" }
function Refuses([scriptblock]$action,[string]$message) { $caught=$false; try { $null=& $action } catch { $caught=$true }; Assert $caught $message }
function Make([string]$name,[string]$contents) { $p=Join-Path $root $name; [IO.File]::WriteAllText($p,$contents); [IO.File]::SetLastWriteTimeUtc($p,[DateTime]::UtcNow.AddDays(-10)); return $p }
function Plan { $r=Invoke-PurgethItScan @cfg -ReportDirectory $reports; $i=Get-Content -LiteralPath (Join-Path $r.ReportPath 'inventory.json') -Raw | ConvertFrom-Json; Get-SafestPlan @cfg -Inventory $i }
try {
    $original=Make 'R-4.6.0-win.exe' 'fixture A'
    $copy=Make 'R-4.6.0-win (1).exe' 'fixture A'
    $changed=Make 'R-4.6.0-win (2).exe' 'fixture A'
    $different=Make 'R-4.6.0-win (3).exe' 'fixture B'
    $doc=Make 'report.pdf' 'document'; $docCopy=Make 'report (1).pdf' 'document'
    $unique=Make 'R-4.5.0-win.exe' 'unique'
    $null=Make 'password.txt' 'protected'
    $nested=Join-Path $root 'audit'; $null=New-Item -ItemType Directory -Path $nested
    [IO.File]::WriteAllText((Join-Path $nested 'R-4.6.0-win (1).exe'),'fixture A')
    $plan=@(Plan); $safe=@($plan | Where-Object Level -eq 1)
    Assert ($safe.Count -eq 2) 'Only numbered matching top-level installer copies eligible'
    Assert (@($plan | Where-Object Level -eq 5).Count -eq 1) 'Protected files represented'
    Assert (@($plan | Where-Object { $_.Path -eq $docCopy -and $_.Level -eq 3 }).Count -eq 1) 'Documents require review'
    Refuses { Invoke-SafestCleanup @cfg -Quarantine $q -Plan $safe } 'No cleanup without explicit approval'
    Assert (Test-Path -LiteralPath $copy) 'Preview retains copy'
    [IO.File]::WriteAllText($changed,'fixture C'); [IO.File]::SetLastWriteTimeUtc($changed,[DateTime]::UtcNow.AddDays(-10))
    $result=@(Invoke-SafestCleanup @cfg -Quarantine $q -Plan $safe -Approved)
    Assert (@($result | Where-Object Status -eq 'Quarantined').Count -eq 1) 'Matching copy quarantined'
    Assert (@($result | Where-Object Status -eq 'Skipped').Count -eq 1) 'Changed copy refused'
    Assert ((Test-Path -LiteralPath $original) -and -not (Test-Path -LiteralPath $copy)) 'Keeper remains and copy moved'
    Assert ((Test-Path -LiteralPath $different) -and (Test-Path -LiteralPath $docCopy) -and (Test-Path -LiteralPath $changed)) 'Other files untouched'
    $id=($result | Where-Object Status -eq 'Quarantined').Id
    $history=@(Get-CleanupHistory -Root $root -Quarantine $q)
    Assert (@($history | Where-Object State -eq 'In quarantine').Count -eq 1) 'Recovery record visible'
    Refuses { Restore-CleanupFile @cfg -Quarantine $q -Id $id } 'Restore requires approval'
    [IO.File]::WriteAllText($copy,'collision')
    Refuses { Restore-CleanupFile @cfg -Quarantine $q -Id $id -Approved } 'Restore refuses overwrite'
    Assert ((Get-Content -LiteralPath $copy -Raw) -eq 'collision') 'Collision unchanged'
    Remove-Item -LiteralPath $copy # synthetic file only
    $null=Restore-CleanupFile @cfg -Quarantine $q -Id $id -Approved
    Assert ((Get-FileHash -LiteralPath $copy).Hash -eq (Get-FileHash -LiteralPath $original).Hash) 'Restored bytes match keeper'
    Assert (@(Get-CleanupHistory -Root $root -Quarantine $q | Where-Object State -eq 'Restored').Count -eq 1) 'Restoration history recorded'
    $plan=@(Plan); [IO.File]::WriteAllText($original,'fixture Z'); [IO.File]::SetLastWriteTimeUtc($original,[DateTime]::UtcNow.AddDays(-10))
    $result=@(Invoke-SafestCleanup @cfg -Quarantine $q -Plan $plan -Approved)
    Assert (@($result | Where-Object Status -eq 'Quarantined').Count -eq 0) 'Changed keeper prevents quarantine'
    # Preference tests use only the existing isolated fixture, never real Downloads.
    $prefs=Get-CleanupPreferences @cfg
    Assert ($prefs.RepositoryOwners.Count -eq 0 -and $prefs.HtmlPrefixes.Count -eq 0 -and $prefs.PdfPrefixes.Count -eq 0) 'Missing preferences retain conservative defaults'
    Refuses { Set-CleanupPreferences @cfg -HtmlPrefixes @('generated_') } 'Preference change requires explicit approval'
    Refuses { Set-CleanupPreferences @cfg -HtmlPrefixes @('*') -Approved } 'Wildcard prefix refused'
    $export=Make 'public-owner-demo-1234567.txt' 'export'
    $exportCopy=Make 'public-owner-demo-1234567 (1).txt' 'export'
    $private=Make 'other-owner-demo-1234567.txt' 'private export'
    $privateCopy=Make 'other-owner-demo-1234567 (1).txt' 'private export'
    $html=Make 'generated_output.html' 'html'
    $htmlCopy=Make 'generated_output (1).html' 'html'
    $pdf=Make 'public_tutorial_one.pdf' 'pdf'
    $pdfCopy=Make 'public_tutorial_one (1).pdf' 'pdf'
    $data=Make 'generated_table.csv' 'data'
    $dataCopy=Make 'generated_table (1).csv' 'data'
    $audit=Make 'generated_audit.html' 'audit'
    $auditCopy=Make 'generated_audit (1).html' 'audit'
    $companion=Make 'generated_page.html' 'page'
    $companionCopy=Make 'generated_page (1).html' 'page'
    $null=New-Item -ItemType Directory -Path (Join-Path $root 'generated_page_files')
    $zip=Make 'public-owner-demo-1234567.zip' 'archive'
    $zipCopy=Make 'public-owner-demo-1234567 (1).zip' 'archive'
    $plan=@(Plan)
    Assert (@($plan | Where-Object Level -eq 1).Count -eq 0) 'New families not eligible without preferences'
    $null=Set-CleanupPreferences @cfg -RepositoryOwners @('public-owner') -HtmlPrefixes @('generated_') -PdfPrefixes @('public_tutorial_') -Approved
    $prefs=Get-CleanupPreferences @cfg
    Assert ($prefs.RepositoryOwners[0] -eq 'public-owner' -and $prefs.HtmlPrefixes[0] -eq 'generated_' -and $prefs.PdfPrefixes[0] -eq 'public_tutorial_') 'Scoped preferences persisted and reloaded'
    $plan=@(Plan); $approved=@($plan | Where-Object Level -eq 1)
    Assert ($approved.Count -eq 3 -and $approved.Path -contains $exportCopy -and $approved.Path -contains $htmlCopy -and $approved.Path -contains $pdfCopy) 'Only approved matching export HTML and PDF copies eligible'
    Assert (@($plan | Where-Object { $_.Path -in @($privateCopy,$dataCopy,$auditCopy,$companionCopy,$zipCopy) -and $_.Level -eq 1 }).Count -eq 0) 'Other owners datasets audit companion HTML and ZIP files excluded'
    $null=Set-CleanupPreferences @cfg -Approved
    $denied=@(Invoke-SafestCleanup @cfg -Quarantine $q -Plan $approved -Approved)
    Assert (@($denied | Where-Object Status -eq 'Skipped').Count -eq 3 -and (Test-Path -LiteralPath $exportCopy)) 'Revocation refuses a previously approved plan'
    $null=Set-CleanupPreferences @cfg -RepositoryOwners @('public-owner') -HtmlPrefixes @('generated_') -PdfPrefixes @('public_tutorial_') -Approved
    $plan=@(Plan); $approved=@($plan | Where-Object Level -eq 1)
    [IO.File]::WriteAllText($htmlCopy,'new!'); [IO.File]::SetLastWriteTimeUtc($htmlCopy,[DateTime]::UtcNow.AddDays(-10))
    $null=New-Item -ItemType Directory -Path (Join-Path $root 'generated_output_files')
    $result=@(Invoke-SafestCleanup @cfg -Quarantine $q -Plan $approved -Approved)
    Assert (@($result | Where-Object Status -eq 'Quarantined').Count -eq 2 -and @($result | Where-Object Status -eq 'Skipped').Count -eq 1) 'Approved families quarantine while changed or dependent HTML is refused'
    Assert ((Test-Path -LiteralPath $export) -and (Test-Path -LiteralPath $pdf) -and (Test-Path -LiteralPath $htmlCopy) -and -not (Test-Path -LiteralPath $exportCopy) -and -not (Test-Path -LiteralPath $pdfCopy)) 'All keepers and refused file remain'
    # Restore the synthetic HTML to matching content and remove only the empty fixture companion.
    [IO.File]::WriteAllText($htmlCopy,'html'); [IO.File]::SetLastWriteTimeUtc($htmlCopy,[DateTime]::UtcNow.AddDays(-10))
    [IO.Directory]::Delete((Join-Path $root 'generated_output_files'))
    $htmlPlan=@(Plan | Where-Object { $_.Path -eq $htmlCopy -and $_.Level -eq 1 })
    Assert ($htmlPlan.Count -eq 1) 'HTML without companion and with matching keeper becomes eligible'
    $htmlResult=@(Invoke-SafestCleanup @cfg -Quarantine $q -Plan $htmlPlan -Approved)
    Assert ($htmlResult.Count -eq 1 -and $htmlResult[0].Status -eq 'Quarantined' -and (Test-Path -LiteralPath $html)) 'Approved standalone HTML copy quarantined'
    $result=@($result)+@($htmlResult)
    $null=Set-CleanupPreferences @cfg -Approved
    foreach ($entry in @($result | Where-Object Status -eq 'Quarantined')) { $null=Restore-CleanupFile @cfg -Quarantine $q -Id $entry.Id -Approved }
    Assert ((Get-FileHash -LiteralPath $exportCopy).Hash -eq (Get-FileHash -LiteralPath $export).Hash -and (Get-FileHash -LiteralPath $pdfCopy).Hash -eq (Get-FileHash -LiteralPath $pdf).Hash -and (Get-FileHash -LiteralPath $htmlCopy).Hash -eq (Get-FileHash -LiteralPath $html).Hash) 'Restoration works after preference revoked'
    $prefPath=Join-Path $fixture 'preferences.json'
    [IO.File]::WriteAllText($prefPath,'{"Version":2}')
    Refuses { Get-CleanupPreferences @cfg } 'Invalid preference fails closed'
    Refuses { Set-CleanupPreferences @cfg -Approved } 'Invalid preferences not silently overwritten'
    Refuses { Get-SafestPlan @cfg -Inventory ([pscustomobject]@{Summary=[pscustomobject]@{Roots=@($root);HashEnabled=$true};Files=@();Skipped=@()}) } 'Invalid preferences prevent plan construction'
    Write-Host "$script:count cleanup assertions PASS."
    if ((Split-Path -Parent $fixture) -ne $PSScriptRoot -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture cleanup guard failed' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
} catch { Write-Warning "Fixture retained: $fixture"; throw }
