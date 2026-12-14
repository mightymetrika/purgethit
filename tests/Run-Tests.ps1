#requires -Version 5.1
[CmdletBinding()]
param([switch]$KeepFixture)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Split-Path -Parent $PSScriptRoot
$entry = Join-Path $repo 'PurgethIt.ps1'
$fixture = Join-Path $PSScriptRoot ('.fixture-' + [guid]::NewGuid().ToString('N'))
if (Test-Path -LiteralPath $fixture) { throw 'Unexpected fixture collision' }
$inputRoot = Join-Path $fixture 'input'
$output = Join-Path $fixture 'output'
$emptyRoot = Join-Path $fixture 'empty'
$protectedRoot = Join-Path $inputRoot 'raw'
$workflow = Join-Path $inputRoot 'BlindStats_v53_Design_Continuity_Fix2'
$extraRoot = Join-Path $inputRoot 'private-fixture'
foreach ($dir in @($inputRoot,$emptyRoot,$protectedRoot,$workflow,$extraRoot)) { $null = New-Item -ItemType Directory -Path $dir -Force }
function Write-Fixture { param([string]$Path,[string]$Value) [IO.File]::WriteAllText($Path,$Value,[Text.Encoding]::ASCII) }
function Assert-True { param([bool]$Condition,[string]$Message) if (-not $Condition) { throw "FAIL: $Message" }; Write-Host "PASS: $Message"; $script:passed++ }
function Assert-Throws { param([scriptblock]$Action,[string]$Message) $failed=$false; try { $null = & $Action } catch { $failed=$true }; Assert-True $failed $Message }
$script:passed = 0
try {
    Write-Fixture (Join-Path $inputRoot 'copy.txt') 'abcd'
    Write-Fixture (Join-Path $inputRoot 'copy (1).txt') 'abcd'
    Write-Fixture (Join-Path $inputRoot 'different.txt') 'wxyz'
    Write-Fixture (Join-Path $workflow 'apply.ps1') 'longer patch'
    Write-Fixture (Join-Path $inputRoot 'Pasted text(123).txt') 'log content'
    Write-Fixture (Join-Path $inputRoot '=formula.txt') 'unique length 1234'
    Write-Fixture (Join-Path $protectedRoot 'student.csv') 'abcd'
    Write-Fixture (Join-Path $inputRoot '.env.local') 'abcd'
    Write-Fixture (Join-Path $extraRoot 'private.txt') 'abcd'
    $localConfig = Join-Path $fixture 'config.json'
    @{ excludedDirectoryNames=@('private-fixture'); classificationRules=@(@{id='custom-log';category='Custom log';pattern='^Pasted text'}) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $localConfig -Encoding UTF8
    $before = @(Get-ChildItem -LiteralPath $inputRoot -Recurse -Force -File | Sort-Object FullName | ForEach-Object { $_.FullName + '|' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash })
    $result = & $entry -Root $inputRoot -ConfigPath $localConfig -ReportDirectory $output
    $report = Get-Content -LiteralPath (Join-Path $result.ReportPath 'inventory.json') -Raw | ConvertFrom-Json
    Assert-True ($report.Summary.FileCount -eq 6) 'Six eligible files inventoried'
    Assert-True ($report.Summary.SkippedCount -eq 3) 'Protected directory, credential and local exclusion skipped'
    Assert-True ($report.Summary.DuplicateGroups -eq 1) 'One verified duplicate group'
    Assert-True ($report.Summary.NominalDuplicateBytes -eq 4) 'Nominal duplicate bytes correct'
    Assert-True ($report.Summary.HashVerifiedCount -eq 3) 'Only same-length candidates hashed'
    Assert-True (@($report.Files | Where-Object { $_.RelativePath -eq 'different.txt' -and $_.DuplicateGroup -eq '' }).Count -eq 1) 'Equal length does not imply duplicate'
    Assert-True (@($report.Files | Where-Object { $_.Category -eq 'Workflow implementation artifact' }).Count -eq 1) 'Folder-based workflow classification'
    Assert-True (@($report.Files | Where-Object { $_.RuleId -eq 'custom-log' }).Count -eq 1) 'Local rule precedence'
    Assert-True (-not $report.Summary.CleanupAuthorized) 'No cleanup authorization'
    Assert-True (Test-Path -LiteralPath (Join-Path $result.ReportPath 'COMPLETE.txt')) 'Complete report marker'
    Assert-True (Test-Path -LiteralPath (Join-Path $result.ReportPath 'report.html')) 'Local HTML generated'
    $csv = Import-Csv -LiteralPath (Join-Path $result.ReportPath 'files.csv')
    Assert-True (@($csv | Where-Object { $_.RelativePath -eq "'=formula.txt" }).Count -eq 1) 'CSV formula prefix escaped'
    $after = @(Get-ChildItem -LiteralPath $inputRoot -Recurse -Force -File | Sort-Object FullName | ForEach-Object { $_.FullName + '|' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash })
    Assert-True (($before -join "`n") -ceq ($after -join "`n")) 'Source files unchanged'
    $noHash = & $entry -Root $inputRoot -ConfigPath $localConfig -ReportDirectory $output -NoHash
    Assert-True ($noHash.Summary.DuplicateGroups -eq 0 -and -not $noHash.Summary.HashEnabled) 'Metadata-only mode'
    $empty = & $entry -Root $emptyRoot -ConfigPath $localConfig -ReportDirectory $output
    Assert-True ($empty.Summary.FileCount -eq 0 -and $empty.Summary.LogicalBytes -eq 0) 'Empty folder scan'
    Assert-True ((Get-Content -LiteralPath (Join-Path $empty.ReportPath 'files.csv') -TotalCount 1) -match 'RelativePath') 'Empty CSV retains header'
    Assert-Throws { & $entry -Root $inputRoot -ReportDirectory (Join-Path $inputRoot 'reports') } 'Output inside scan root refused'
    Assert-Throws { & $entry -Root @($inputRoot,$workflow) -ReportDirectory $output } 'Overlapping roots refused'
    Assert-Throws { & $entry -Root $protectedRoot -ReportDirectory $output } 'Protected root refused'
    $badConfig = Join-Path $fixture 'bad.json'
    '{"unknown":[]}' | Set-Content -LiteralPath $badConfig -Encoding UTF8
    Assert-Throws { & $entry -Root $inputRoot -ConfigPath $badConfig -ReportDirectory $output } 'Unknown config property refused'
    $defaultRules = Get-Content -LiteralPath (Join-Path $repo 'config\default.json') -Raw | ConvertFrom-Json
    $exportRule = $defaultRules.classificationRules | Where-Object { $_.id -eq 'repo-export' }
    Assert-True ('example-owner-demo-abcdef123 (2).txt' -match $exportRule.pattern) 'Generic repository export owner recognized'
    Assert-True ('example-owner-demo-notahash.txt' -notmatch $exportRule.pattern) 'Repository export rule requires hexadecimal suffix'
    Write-Host "`n$script:passed assertions PASS."
    if ($KeepFixture) { Write-Host "Synthetic fixture retained: $fixture" }
    else {
        # This test alone removes its own newly created, GUID-named synthetic fixture.
        # No scanner operation removes files.
        if ((Split-Path -Parent $fixture) -ne $PSScriptRoot -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture cleanup guard failed' }
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
} catch { Write-Warning "Synthetic fixture retained for diagnosis: $fixture"; throw }
