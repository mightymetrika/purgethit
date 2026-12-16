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
function Make([string]$name,[string]$contents,[int]$age=500) { $p=Join-Path $root $name; [IO.File]::WriteAllText($p,$contents); [IO.File]::SetLastWriteTimeUtc($p,[DateTime]::UtcNow.AddDays(-$age)); return $p }
function Inventory { $r=Invoke-PurgethItScan @cfg -ReportDirectory $reports; Get-Content -LiteralPath (Join-Path $r.ReportPath 'inventory.json') -Raw | ConvertFrom-Json }
try {
    $old=Make 'R-4.4.1-win.exe' 'old R'
    $new=Make 'R-4.6.0-win.exe' 'new R' 100
    $middle=Make 'R-4.5.0-win.exe' 'middle R' 180
    $toolsOld=Make 'rtools44-6104-6039.exe' 'old tools'
    $toolsNew=Make 'rtools45-6768-6492.exe' 'new tools' 100
    $studioOld=Make 'RStudio-2024.04.2-764.exe' 'old studio'
    $studioNew=Make 'RStudio-2026.04.0-526.exe' 'new studio' 100
    $gitOld=Make 'Git-2.9.0-64-bit.exe' 'old git'
    $gitNew=Make 'Git-2.10.0-64-bit.exe' 'new git' 100
    $unknown=Make 'setup.exe' 'unknown'
    $numbered=Make 'R-4.3.0-win (1).exe' 'numbered'
    $i=Inventory
    $plan=@(Get-SafestPlan @cfg -Inventory $i)
    $tier=@($plan | Where-Object Level -eq 2)
    Assert ($tier.Count -eq 4 -and $tier.Path -contains $old -and $tier.Path -contains $toolsOld -and $tier.Path -contains $studioOld -and $tier.Path -contains $gitOld) 'Four recognized older installer families classified separately'
    Assert (@($plan | Where-Object { $_.Path -in @($new,$toolsNew,$studioNew,$gitNew,$unknown,$numbered,$middle) -and $_.Level -eq 2 }).Count -eq 0) 'Newest unknown numbered and below-age installers excluded'
    Assert (@(Get-SafestPlan @cfg -Inventory $i -InstallerMinimumAgeDays 90 | Where-Object Level -eq 2).Count -eq 5) 'Age threshold configurable'
    $review=@(Get-InstallerReviewPlan @cfg -Inventory $i)
    Assert ($review.Count -eq 4 -and @($review | Where-Object { $_.Sha256 -notmatch '^[0-9a-f]{64}$' -or $_.KeeperSha256 -notmatch '^[0-9a-f]{64}$' }).Count -eq 0) 'Fresh source and keeper hashes captured for review'
    Assert (@($review | Where-Object { $_.Sha256 -eq $_.KeeperSha256 }).Count -eq 0) 'Older installer review does not assert content equivalence'
    Refuses { Invoke-ReviewedInstallerCleanup @cfg -Quarantine $q -Plan $review } 'Installer cleanup requires explicit approval'
    Assert (@(Invoke-SafestCleanup @cfg -Quarantine $q -Plan $review -Approved).Count -eq 0) 'Safest cleanup cannot execute older installer rows'
    $changed=@($review | Where-Object Path -eq $old)[0]
    $changedTicks=(Get-Item -LiteralPath $old).LastWriteTimeUtc
    [IO.File]::WriteAllText($old,'bad R'); [IO.File]::SetLastWriteTimeUtc($old,$changedTicks)
    $r=@(Invoke-ReviewedInstallerCleanup @cfg -Quarantine $q -Plan @($changed) -Approved)
    Assert ($r.Count -eq 1 -and $r[0].Status -eq 'Skipped' -and (Test-Path -LiteralPath $old)) 'Same-length changed older installer refused'
    $keeperChange=@($review | Where-Object Path -eq $toolsOld)[0]
    $ticks=(Get-Item -LiteralPath $toolsNew).LastWriteTimeUtc
    [IO.File]::WriteAllText($toolsNew,'bad tools'); [IO.File]::SetLastWriteTimeUtc($toolsNew,$ticks)
    $r=@(Invoke-ReviewedInstallerCleanup @cfg -Quarantine $q -Plan @($keeperChange) -Approved)
    Assert ($r.Count -eq 1 -and $r[0].Status -eq 'Skipped' -and (Test-Path -LiteralPath $toolsOld)) 'Changed retained installer refused'
    $chosen=@($review | Where-Object Path -eq $studioOld)
    $r=@(Invoke-ReviewedInstallerCleanup @cfg -Quarantine $q -Plan $chosen -Approved)
    Assert ($r.Count -eq 1 -and $r[0].Status -eq 'Quarantined' -and -not (Test-Path -LiteralPath $studioOld) -and (Test-Path -LiteralPath $studioNew) -and (Test-Path -LiteralPath $gitOld)) 'Only explicitly selected older installer quarantined'
    Assert (@(Get-CleanupHistory -Root $root -Quarantine $q | Where-Object State -eq 'In quarantine').Count -eq 1) 'Older installer recorded in existing recovery history'
    $null=Restore-CleanupFile @cfg -Quarantine $q -Id $r[0].Id -Approved
    Assert ((Get-FileHash -LiteralPath $studioOld).Hash -eq $chosen[0].Sha256 -and (Test-Path -LiteralPath $studioNew)) 'Restored older installer matches original content not newer version'
    Write-Host "$script:count installer assertions PASS."
    if ((Split-Path -Parent $fixture) -ne $PSScriptRoot -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture cleanup guard failed' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
} catch { Write-Warning "Fixture retained: $fixture"; throw }
