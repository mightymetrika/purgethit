#requires -Version 5.1
[CmdletBinding()]
param(
    [string[]]$Root,
    [string]$ConfigPath,
    [string]$ReportDirectory,
    [switch]$NoHash
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'src\PurgethIt.psm1') -Force
if (-not $ReportDirectory) { $ReportDirectory = Join-Path $PSScriptRoot '.purgethit\reports' }
if (-not $ConfigPath) {
    $local = Join-Path $PSScriptRoot '.purgethit\config.json'
    if (Test-Path -LiteralPath $local -PathType Leaf) { $ConfigPath = $local }
}
$params = @{ DefaultConfigPath = (Join-Path $PSScriptRoot 'config\default.json'); ReportDirectory = $ReportDirectory; NoHash = $NoHash }
if ($Root) { $params.Root = $Root }
if ($ConfigPath) { $params.ConfigPath = $ConfigPath }
$result = Invoke-PurgethItScan @params
Write-Host ('Inventory: {0:N0} files; {1:N0} logical bytes' -f $result.Summary.FileCount, $result.Summary.LogicalBytes)
Write-Host ('Hash-verified duplicate groups: {0}; skipped entries/errors: {1}' -f $result.Summary.DuplicateGroups, $result.Summary.SkippedCount)
Write-Host ('Reports: ' + $result.ReportPath)
Write-Host 'Read-only scan complete. No scanned files moved or deleted.'
$result
