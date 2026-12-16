# Only dashboard-owned generated reports. Never traverse or prune quarantine or scan roots.
function Assert-DashboardReportRoot {
    param([string]$ReportRoot)
    $p=ConvertTo-LocalPath $ReportRoot
    $repo=Split-Path -Parent $PSScriptRoot
    $normal=Join-Path $repo '.purgethit\reports'
    $parent=Split-Path -Parent $p
    if ($p -ne $normal -and ((Split-Path -Leaf $p) -ne 'reports' -or (Split-Path -Leaf $parent) -notmatch '^\.fixture-[0-9a-f]{32}$' -or (Split-Path -Parent $parent) -ne (Join-Path $repo 'tests'))) { throw 'Not a managed dashboard report root' }
    foreach ($protected in @(Get-DefaultProtectedPaths)) { if (Test-InPath $p $protected) { throw 'Protected report root' } }
    Assert-OrdinaryAncestors $p
    if (-not (Get-Item -LiteralPath $p -Force).PSIsContainer) { throw 'Report root is not a directory' }
    return $p
}
function Assert-ManagedReportItem {
    param($Item)
    Assert-OrdinaryAncestors $Item.FullName
    $forbidden=[IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System -bor [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Encrypted
    if (($Item.Attributes -band $forbidden) -or ($Item.PSObject.Properties['LinkType'] -and $Item.LinkType)) { throw 'Unsupported managed report item' }
    if (-not $Item.PSIsContainer) {
        if (@(Get-Item -LiteralPath $Item.FullName -Stream * -ErrorAction Stop | Where-Object Stream -ne ':$DATA').Count) { throw 'Additional stream on managed report' }
    }
}
function Get-ManagedReportFiles {
    param([string]$Root,[string]$Run,[switch]$Registered)
    $p=ConvertTo-LocalPath $Run
    if ((Split-Path -Parent $p) -ne $Root -or (Split-Path -Leaf $p) -notmatch '^scan-\d{8}-\d{6}-\d{3}-[0-9a-f]{12}$') { throw 'Unexpected report run path' }
    Assert-OrdinaryAncestors $p
    $dir=Get-Item -LiteralPath $p -Force
    Assert-ManagedReportItem $dir
    if (-not $dir.PSIsContainer) { throw 'Expected report directory' }
    $names=@('inventory.json','files.csv','skipped.csv','categories.csv','folders.csv','duplicates.csv','report.html','COMPLETE.txt')
    $expected=@($names); if ($Registered) { $expected+= 'DASHBOARD-REPORT.json' }
    $items=@(Get-ChildItem -LiteralPath $p -Force)
    if ($items.Count -ne $expected.Count -or @($items | Where-Object { $_.Name -cnotin $expected -or $_.PSIsContainer }).Count) { throw 'Unexpected or incomplete report contents' }
    foreach ($item in $items) { Assert-ManagedReportItem $item }
    $complete=Get-Content -LiteralPath (Join-Path $p 'COMPLETE.txt') -Raw -Encoding UTF8
    if ($complete -notmatch '^Completed \d{4}-\d{2}-\d{2}T') { throw 'Missing report completion evidence' }
    foreach ($name in $names) {
        $file=Join-Path $p $name
        [pscustomobject]@{Name=$name;Sha256=(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash}
    }
}
function Register-DashboardReport {
    param([string]$Root,[string]$Run)
    $files=@(Get-ManagedReportFiles $Root $Run)
    $marker=Join-Path $Run 'DASHBOARD-REPORT.json'
    Write-CleanupRecord $marker ([ordered]@{Version=1;Run=(Split-Path -Leaf $Run);Files=$files})
}
function Remove-ExpiredDashboardReports {
    param([string]$Root,[string]$CurrentRun)
    $root=Assert-DashboardReportRoot $Root
    $runs=@(Get-ChildItem -LiteralPath $root -Force -Directory | Where-Object { $_.Name -match '^scan-\d{8}-\d{6}-\d{3}-[0-9a-f]{12}$' -and -not (Test-UnsafeAttributes $_.Attributes) } | Sort-Object Name -Descending)
    $registered=New-Object 'System.Collections.Generic.List[object]'
    foreach ($run in $runs) {
        try {
            Assert-ManagedReportItem $run
            $marker=Join-Path $run.FullName 'DASHBOARD-REPORT.json'
            if (Test-Path -LiteralPath $marker -PathType Leaf) { $registered.Add($run) }
        } catch { continue }
    }
    $removed=0; $skipped=0
    foreach ($run in @($registered | Select-Object -Skip 5)) {
        if ($run.FullName -eq $CurrentRun) { continue }
        try {
            $marker=Join-Path $run.FullName 'DASHBOARD-REPORT.json'
            $markerItem=Get-Item -LiteralPath $marker -Force
            Assert-ManagedReportItem $markerItem
            if ($markerItem.LastWriteTimeUtc -gt [DateTime]::UtcNow.AddDays(-1)) { continue }
            $files=@(Get-ManagedReportFiles $root $run.FullName -Registered)
            $record=Get-Content -LiteralPath $marker -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($record.Version -ne 1 -or $record.Run -cne $run.Name -or @($record.Files).Count -ne $files.Count) { throw 'Invalid managed report marker' }
            foreach ($file in $files) {
                $saved=@($record.Files | Where-Object Name -ceq $file.Name)
                if ($saved.Count -ne 1 -or $saved[0].Sha256 -ne $file.Sha256) { throw 'Managed report content changed' }
            }
            # All eight named outputs were verified before any mutation. Never recurse.
            foreach ($file in $files) {
                $path=Join-Path $run.FullName $file.Name
                Assert-ManagedReportItem (Get-Item -LiteralPath $path -Force)
                if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $file.Sha256) { throw 'Managed report changed before removal' }
                Remove-Item -LiteralPath $path -ErrorAction Stop
            }
            Assert-ManagedReportItem (Get-Item -LiteralPath $marker -Force)
            Remove-Item -LiteralPath $marker -ErrorAction Stop
            [IO.Directory]::Delete($run.FullName,$false)
            $removed++
        } catch { $skipped++; Write-Verbose "Retained or interrupted managed report: $($run.Name): $($_.Exception.Message)" }
    }
    [pscustomobject]@{Removed=$removed;Skipped=$skipped}
}
function Complete-DashboardReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ReportPath)
    $run=ConvertTo-LocalPath $ReportPath
    $root=Assert-DashboardReportRoot (Split-Path -Parent $run)
    Register-DashboardReport $root $run
    Remove-ExpiredDashboardReports $root $run
}
