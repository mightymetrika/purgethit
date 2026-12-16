#requires -Version 5.1
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$repo=Split-Path -Parent $PSScriptRoot
$module=Import-Module (Join-Path $repo 'src\PurgethIt.psm1') -Force -PassThru
$fixture=Join-Path $PSScriptRoot ('.fixture-'+[guid]::NewGuid().ToString('N'))
$inputRoot=Join-Path $fixture 'input'; $reports=Join-Path $fixture 'reports'
$null=New-Item -ItemType Directory -Path $inputRoot,$reports
$script:passed=0
function Assert-True([bool]$Condition,[string]$Message) { if (-not $Condition) { throw "FAIL: $Message" }; $script:passed++; Write-Host "PASS: $Message" }
function New-SyntheticReport([int]$Index,[switch]$Legacy) {
    $run=Join-Path $reports ('scan-20260101-000000-{0:D3}-{1}' -f $Index,([guid]::NewGuid().ToString('N').Substring(0,12)))
    $null=New-Item -ItemType Directory -Path $run
    foreach ($name in @('inventory.json','files.csv','skipped.csv','categories.csv','folders.csv','duplicates.csv','report.html')) { [IO.File]::WriteAllText((Join-Path $run $name),'synthetic report') }
    [IO.File]::WriteAllText((Join-Path $run 'COMPLETE.txt'),'Completed 2026-01-01T00:00:00Z')
    if (-not $Legacy) {
        & $module { param($rootPath,$runPath) Register-DashboardReport $rootPath $runPath } $reports $run
        (Get-Item -LiteralPath (Join-Path $run 'DASHBOARD-REPORT.json')).LastWriteTimeUtc=[DateTime]::UtcNow.AddDays(-2)
    }
    return $run
}
try {
    $source=Join-Path $inputRoot 'keep.txt'; [IO.File]::WriteAllText($source,'original source')
    $quarantine=Join-Path $fixture 'quarantine'; $null=New-Item -ItemType Directory -Path $quarantine
    $payload=Join-Path $quarantine 'payload.txt'; [IO.File]::WriteAllText($payload,'quarantine data')
    $legacy=New-SyntheticReport 0 -Legacy
    $expired=New-SyntheticReport 1
    $changed=New-SyntheticReport 2; [IO.File]::AppendAllText((Join-Path $changed 'report.html'),' changed')
    $extra=New-SyntheticReport 3; [IO.File]::WriteAllText((Join-Path $extra 'notes.txt'),'keep')
    $incomplete=New-SyntheticReport 4; Remove-Item -LiteralPath (Join-Path $incomplete 'files.csv')
    $recent=New-SyntheticReport 5; (Get-Item -LiteralPath (Join-Path $recent 'DASHBOARD-REPORT.json')).LastWriteTimeUtc=[DateTime]::UtcNow
    $latest=@(6..9 | ForEach-Object { New-SyntheticReport $_ })
    $scan=Invoke-PurgethItScan -Root $inputRoot -DefaultConfigPath (Join-Path $repo 'config\default.json') -ReportDirectory $reports
    Assert-True ($scan.Summary.Version -eq '0.2.0') 'Report version matches release'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $scan.ReportPath 'DASHBOARD-REPORT.json'))) 'Read-only inventory does not register managed reports'
    $result=Complete-DashboardReport -ReportPath $scan.ReportPath
    Assert-True ($result.Removed -eq 1 -and -not (Test-Path -LiteralPath $expired)) 'Only expired unmodified managed report removed'
    Assert-True (Test-Path -LiteralPath $legacy) 'Legacy unregistered reports retained'
    Assert-True ((Test-Path -LiteralPath (Join-Path $changed 'files.csv')) -and (Test-Path -LiteralPath (Join-Path $changed 'report.html'))) 'Changed report refused before deletion'
    Assert-True ((Test-Path -LiteralPath (Join-Path $extra 'notes.txt')) -and (Test-Path -LiteralPath (Join-Path $extra 'inventory.json'))) 'Unexpected extra file prevents housekeeping'
    Assert-True (Test-Path -LiteralPath (Join-Path $incomplete 'inventory.json')) 'Incomplete report retained'
    Assert-True (Test-Path -LiteralPath $recent) 'Recent report grace period respected'
    Assert-True (@($latest | Where-Object { Test-Path -LiteralPath $_ }).Count -eq 4 -and (Test-Path -LiteralPath (Join-Path $scan.ReportPath 'report.html'))) 'Five most recent reports and current details remain available'
    Assert-True ($result.Skipped -eq 3) 'Refused older reports reported separately'
    $refused=$false; try { $null=Complete-DashboardReport -ReportPath (Join-Path $quarantine 'scan-20260101-000000-001-0123456789ab') } catch { $refused=$true }
    Assert-True $refused 'Housekeeping refuses non-report roots'
    Assert-True (([IO.File]::ReadAllText($source) -ceq 'original source') -and ([IO.File]::ReadAllText($payload) -ceq 'quarantine data')) 'Scan input and quarantine are unchanged'
    Write-Host "$script:passed housekeeping assertions PASS."
    if ((Split-Path -Parent $fixture) -ne $PSScriptRoot -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture guard failed' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
} catch { Write-Warning "Fixture retained: $fixture"; throw }
