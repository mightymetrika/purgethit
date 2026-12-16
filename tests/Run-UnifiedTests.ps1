#requires -Version 5.1
$ErrorActionPreference='Stop'; Set-StrictMode -Version Latest
$repo=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repo 'src\PurgethIt.psm1') -Force
$fixture=Join-Path $PSScriptRoot ('.fixture-'+[guid]::NewGuid().ToString('N'))
$root=Join-Path $fixture 'input'; $q=Join-Path $fixture 'quarantine'; $reports=Join-Path $fixture 'reports'
$null=New-Item -ItemType Directory -Path $root
$cfg=@{Root=$root;DefaultConfigPath=(Join-Path $repo 'config\default.json')}
$script:count=0
function Assert([bool]$ok,[string]$message) { if (-not $ok) { throw "FAIL: $message" }; $script:count++; Write-Host "PASS: $message" }
function Refuses([scriptblock]$action,[string]$message) { $caught=$false; try { $null=& $action } catch { $caught=$true }; Assert $caught $message }
function Make([string]$name,[string]$text,[int]$age=500) { $path=Join-Path $root $name; [IO.File]::WriteAllText($path,$text); [IO.File]::SetLastWriteTimeUtc($path,[datetime]::UtcNow.AddDays(-$age)); return $path }
try {
    $original=Make 'handout.pdf' 'same PDF'; $copy=Make 'handout (2).pdf' 'same PDF'; $changed=Make 'handout(3).pdf' 'same PDF'; $different=Make 'handout (4).pdf' 'different'
    $html=Make 'plot.html' 'same HTML'; $htmlCopy=Make 'plot (1).html' 'same HTML'
    $null=Make 'page.html' 'page'; $companion=Make 'page (1).html' 'page'; $null=New-Item -ItemType Directory -Path (Join-Path $root 'page_files')
    $null=Make 'student.pdf' 'sensitive'; $sensitive=Make 'student (1).pdf' 'sensitive'
    $null=Make 'new.pdf' 'recent' 10; $recent=Make 'new (1).pdf' 'recent' 10
    $paper=Make 'arxiv-2401.12345.pdf' 'unique paper'
    $null=Make 'unapproved-owner-demo-abcdef1.pdf' 'export PDF'
    $exportCopy=Make 'unapproved-owner-demo-abcdef1 (1).pdf' 'export PDF'
    $new=Make 'R-4.6.0-win.exe' 'new installer'; $old=Make 'R-4.4.1-win.exe' 'old installer'
    $null=Make 'Git-2.54.0-64-bit.exe' 'same installer' 10; $safe=Make 'Git-2.54.0-64-bit (1).exe' 'same installer' 10
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $folder=Join-Path $root 'bundle'; $null=New-Item -ItemType Directory -Path $folder
    $nested=Join-Path $folder 'item.txt'; [IO.File]::WriteAllText($nested,'archive fixture')
    $zipPath=Join-Path $root 'bundle.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($folder,$zipPath)
    $scan=Invoke-PurgethItScan @cfg -ReportDirectory $reports
    $inventory=Get-Content -LiteralPath (Join-Path $scan.ReportPath 'inventory.json') -Raw | ConvertFrom-Json
    $plan=@(Get-UnifiedCleanupPlan @cfg -Inventory $inventory)
    function Row($path) { $plan | Where-Object Path -eq $path }
    Assert ((Row $copy).Rule -eq 'reviewed-numbered-pdf-v1' -and (Row $changed).Rule -eq 'reviewed-numbered-pdf-v1' -and (Row $htmlCopy).Rule -eq 'reviewed-numbered-html-v1') 'Older matching numbered PDF and HTML copies recommended without preferences, including no-space suffix'
    Assert (-not (Row $different).Rule -and -not (Row $recent).Rule -and -not (Row $paper).Rule) 'Different, recent and merely public-looking files not executable'
    Assert (-not (Row $sensitive).Rule -and -not (Row $companion).Rule) 'Sensitive filenames and HTML companions remain excluded'
    Assert (-not (Row $exportCopy).Rule -and (Row $exportCopy).Level -eq 3) 'Unapproved owner-shaped duplicate remains advisory'
    Assert ((Row $safe).Level -eq 1 -and (Row $old).Rule -eq 'reviewed-older-installer-v1') 'Existing safest and older installer recommendations preserved'
    # Exercise both explicit empty and populated archive lists while regex-based
    # duplicate recommendations are evaluated in the same planner invocation.
    $emptyArchivePlan=@(Get-UnifiedCleanupPlan @cfg -Inventory $inventory -ArchiveRows @())
    Assert (@($emptyArchivePlan | Where-Object Rule -eq 'reviewed-numbered-pdf-v1').Count -eq 2 -and @($emptyArchivePlan | Where-Object Path -eq $nested).Count -eq 1) 'Explicit empty archive list survives duplicate regex matching'
    $archiveRows=@(Get-ArchiveFolderReview @cfg)
    Assert ($archiveRows.Count -eq 1 -and $archiveRows[0].State -eq 'Content match') 'Mixed-plan fixture has a verified archive folder'
    $mixedPlan=@(Get-UnifiedCleanupPlan @cfg -Inventory $inventory -ArchiveRows $archiveRows)
    $folderRows=@($mixedPlan | Where-Object Path -eq $folder)
    Assert (@($mixedPlan | Where-Object Rule -eq 'reviewed-numbered-pdf-v1').Count -eq 2 -and @($mixedPlan | Where-Object Rule -eq 'reviewed-numbered-html-v1').Count -eq 1 -and $folderRows.Count -eq 1 -and $folderRows[0].Level -eq 2 -and -not $folderRows[0].Rule -and $folderRows[0].Keeper -eq $zipPath -and @($mixedPlan | Where-Object Path -eq $nested).Count -eq 0) 'Verified archive rows survive duplicate regex matching without double counting or authorizing folder cleanup'
    $snapshot=@(Get-InstallerReviewPlan @cfg -Inventory $inventory)
    $batch=@((Row $copy);(Row $changed);(Row $htmlCopy);(Row $safe);$snapshot)
    Refuses { Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan $batch } 'Unified batch needs explicit approval'
    Refuses { Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan @((Row $copy);(Row $paper)) -Approved } 'Advisory row cannot enter executable batch'
    $forged=(Row $copy).PSObject.Copy(); $forged.Path=$original
    Refuses { Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan @((Row $copy);$forged) -Approved } 'Batch cannot target a retained original'
    Assert (@(Invoke-SafestCleanup @cfg -Quarantine $q -Plan @((Row $copy)) -Approved).Count -eq 0) 'Legacy safest-only operation does not execute reviewed rows'
    [IO.File]::WriteAllText($changed,'BAD PDF!'); [IO.File]::SetLastWriteTimeUtc($changed,[datetime]::UtcNow.AddDays(-500))
    $results=@(Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan $batch -Approved)
    Assert (@($results | Where-Object Status -eq 'Quarantined').Count -eq 4 -and @($results | Where-Object Status -eq 'Skipped').Count -eq 1) 'One batch quarantines approved safe copies, reviewed copies and old installer; changed file refused'
    Assert ((Test-Path -LiteralPath $original) -and (Test-Path -LiteralPath $html) -and (Test-Path -LiteralPath $new) -and (Test-Path -LiteralPath $changed) -and (Test-Path -LiteralPath $companion)) 'Retained copies and refused files remain in place'
    foreach ($r in @($results | Where-Object Status -eq 'Quarantined')) { $null=Restore-CleanupFile @cfg -Quarantine $q -Id $r.Id -Approved }
    Assert ((Get-FileHash -LiteralPath $copy).Hash -eq (Get-FileHash -LiteralPath $original).Hash -and (Get-FileHash -LiteralPath $htmlCopy).Hash -eq (Get-FileHash -LiteralPath $html).Hash -and (Get-Content -LiteralPath $old -Raw) -eq 'old installer' -and (Test-Path -LiteralPath $safe)) 'Mixed batch restores each exact original'
    Assert (@(Get-CleanupHistory -Root $root -Quarantine $q | Where-Object State -eq 'Restored').Count -eq 4) 'Unified history records all restored files'
    $localConfig=Join-Path $fixture 'local-config.json'
    [IO.File]::WriteAllText($localConfig, '{"excludedFilePatterns":["^private-owner-"]}')
    $privateOriginal=Make 'private-owner-notes.pdf' 'local private PDF'
    $privateCopy=Make 'private-owner-notes (1).pdf' 'local private PDF'
    $localCfg=@{Root=$root;DefaultConfigPath=$cfg.DefaultConfigPath;ConfigPath=$localConfig}
    $localScan=Invoke-PurgethItScan @localCfg -ReportDirectory $reports
    $localInventory=Get-Content -LiteralPath (Join-Path $localScan.ReportPath 'inventory.json') -Raw | ConvertFrom-Json
    $localPlan=@(Get-UnifiedCleanupPlan @localCfg -Inventory $localInventory)
    Assert (@($localPlan | Where-Object { $_.Path -in @($privateOriginal,$privateCopy) -and $_.Level -eq 5 -and -not $_.Rule }).Count -eq 2) 'Local private prefix protects original and numbered copy'
    Write-Host "$script:count unified cleanup assertions PASS."
    if ((Split-Path -Parent $fixture) -ne $PSScriptRoot -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture cleanup guard failed' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
} catch { Write-Warning "Fixture retained: $fixture"; throw }
