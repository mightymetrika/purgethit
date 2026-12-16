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
function Make([string]$name,[string]$text,[int]$age) { $path=Join-Path $root $name; [IO.File]::WriteAllText($path,$text); [IO.File]::SetLastWriteTimeUtc($path,[datetime]::UtcNow.AddDays(-$age)); return $path }
try {
    $old=Make 'old_note.txt' 'old note' 500
    $new=Make 'new_note.txt' 'new note' 1
    $v1=Make 'manual_v2.pdf' 'old version' 500
    $v2=Make 'manual_v10.pdf' 'new version' 20
    $d1=Make 'guide_20240101.pdf' 'old date' 500
    $d2=Make 'guide_20250101.pdf' 'new date' 20
    $original=Make 'handout.pdf' 'same' 500
    $copy=Make 'handout (2).pdf' 'same' 500
    $different=Make 'handout (3).pdf' 'different' 500
    $public=Make 'public-owner-demo-abcdef1.txt' 'export' 500
    $private=Make 'unapproved-owner-demo-abcdef1.txt' 'private export' 500
    $paper=Make 'arxiv-2401.12345.pdf' 'public-looking' 500
    $recent=Make 'arxiv-2401.12346.pdf' 'recent' 1
    $data=Make 'student_v1.pdf' 'sensitive' 500
    $null=Make 'student_v2.pdf' 'sensitive new' 20
    $credential=Make 'credential.txt' 'protected' 500
    $null=Set-CleanupPreferences @cfg -RepositoryOwners @('public-owner') -Approved
    $scan=Invoke-PurgethItScan @cfg -ReportDirectory $reports
    $inventory=Get-Content -LiteralPath (Join-Path $scan.ReportPath 'inventory.json') -Raw | ConvertFrom-Json
    $plan=@(Get-SafestPlan @cfg -Inventory $inventory)
    function Row($path) { $plan | Where-Object Path -eq $path }
    Assert ((Row $old).Level -eq 3 -and (Row $new).Level -eq 4) 'Age lowers advisory risk without authorizing a move'
    Assert ((Row $v1).Level -eq 2 -and (Row $v1).Keeper -eq $v2 -and (Row $v2).Level -eq 4) 'Numeric version ordering identifies older sibling'
    Assert ((Row $d1).Level -eq 2 -and (Row $d1).Keeper -eq $d2) 'Valid appended dates identify older sibling'
    Assert ((Row $copy).Level -eq 2 -and (Row $copy).Keeper -eq $original -and (Row $different).Level -eq 3) 'Numbered copy and matching hash lower risk; different content remains moderate'
    Assert ((Row $public).Level -eq 2 -and (Row $private).Level -eq 4) 'Approved public export provenance does not apply to private exports'
    Assert ((Row $paper).Level -eq 2 -and (Row $recent).Level -eq 4) 'Likely public paper signal is age-sensitive'
    Assert ((Row $data).Level -eq 4 -and (Row $credential).Level -eq 5) 'Sensitive names and protected files override ranking signals'
    $advice=@($plan | Where-Object Level -eq 2)
    Assert ($advice.Count -eq 5 -and @($advice | Where-Object { $_.Rule -or $_.Action -ne 'Review only' }).Count -eq 0) 'Advisory low-risk rows carry no executable rules'
    Assert (@(Invoke-SafestCleanup @cfg -Quarantine $q -Plan $advice -Approved).Count -eq 0) 'Safest engine cannot move advisory rows'
    Assert (@($advice | Where-Object { -not (Test-Path -LiteralPath $_.Path) }).Count -eq 0) 'All advisory files remain in place'
    Write-Host "$script:count risk assertions PASS."
    if ((Split-Path -Parent $fixture) -ne $PSScriptRoot -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture cleanup guard failed' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
} catch { Write-Warning "Fixture retained: $fixture"; throw }
