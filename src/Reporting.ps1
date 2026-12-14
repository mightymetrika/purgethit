# Internal reporting helpers; no external assets or network requests.
function ConvertTo-HtmlText {
    param($Value)
    return [Net.WebUtility]::HtmlEncode([string]$Value)
}
function Format-LogicalSize {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GiB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MiB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N2} KiB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}
function Write-SafeCsv {
    param([object[]]$Rows, [string[]]$Columns, [string]$Path)
    if ($Rows.Count -eq 0) {
        Set-Content -LiteralPath $Path -Value ('"' + ($Columns -join '","') + '"') -Encoding UTF8
        return
    }
    $Rows | ForEach-Object {
        $row = $_
        $safe = [ordered]@{}
        foreach ($c in $Columns) {
            $value = $row.$c
            # Mitigate spreadsheet formula interpretation; JSON retains original strings.
            if ($value -is [string] -and $value -match '^(?:\s*[=+@-]|[\t\r\n])') { $value = "'" + $value }
            $safe[$c] = $value
        }
        [pscustomobject]$safe
    } | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}
function Add-ReportTable {
    param([Text.StringBuilder]$Builder, [string[]]$Headers, [object[]]$Rows)
    [void]$Builder.AppendLine('<table><thead><tr>')
    foreach ($h in $Headers) { [void]$Builder.AppendLine('<th>' + (ConvertTo-HtmlText $h) + '</th>') }
    [void]$Builder.AppendLine('</tr></thead><tbody>')
    if ($Rows.Count -eq 0) { [void]$Builder.AppendLine('<tr><td colspan="' + $Headers.Count + '">None</td></tr>') }
    foreach ($row in $Rows) {
        [void]$Builder.AppendLine('<tr>')
        foreach ($cell in $row.Cells) { [void]$Builder.AppendLine('<td>' + (ConvertTo-HtmlText $cell) + '</td>') }
        [void]$Builder.AppendLine('</tr>')
    }
    [void]$Builder.AppendLine('</tbody></table>')
}
function Write-PurgethReports {
    param($Data, [string]$ReportRoot)
    Assert-OrdinaryAncestors $ReportRoot -AllowMissing
    $null = [IO.Directory]::CreateDirectory($ReportRoot)
    Assert-OrdinaryAncestors $ReportRoot
    $run = Join-Path $ReportRoot ('scan-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss-fff') + '-' + [guid]::NewGuid().ToString('N').Substring(0,12))
    if (Test-Path -LiteralPath $run) { throw 'Report path collision' }
    $null = [IO.Directory]::CreateDirectory($run)
    Assert-OrdinaryAncestors $run
    # Report is marked complete only after all outputs are written.
    $Data | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $run 'inventory.json') -Encoding UTF8
    Write-SafeCsv $Data.Files @('Root','Path','RelativePath','TopLevel','Bytes','ModifiedUtc','AgeDays','Category','RuleId','Sha256','HashStatus','DuplicateGroup') (Join-Path $run 'files.csv')
    Write-SafeCsv $Data.Skipped @('Path','Reason') (Join-Path $run 'skipped.csv')
    Write-SafeCsv $Data.Categories @('Category','Count','Bytes') (Join-Path $run 'categories.csv')
    Write-SafeCsv $Data.Folders @('Root','Folder','Count','Bytes') (Join-Path $run 'folders.csv')
    $members = @($Data.Files | Where-Object { $_.DuplicateGroup -ne '' } | Sort-Object DuplicateGroup,Path)
    Write-SafeCsv $members @('DuplicateGroup','Path','Bytes','Sha256') (Join-Path $run 'duplicates.csv')
    $s = $Data.Summary
    $b = New-Object Text.StringBuilder
    [void]$b.AppendLine(@'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"><title>Purgeth It | Inventory</title><style>
:root{color-scheme:light dark;font-family:Segoe UI,Arial,sans-serif}body{max-width:1200px;margin:2rem auto;padding:0 1rem;line-height:1.5}h1{margin-bottom:0}h2{margin-top:2rem}p{max-width:90ch}.metrics{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:12px}.metric{border:1px solid #8887;border-radius:8px;padding:12px}.metric strong{display:block;font-size:1.55rem}.note{border-left:4px solid #927b42;padding-left:1rem}table{border-collapse:collapse;width:100%;font-size:.9rem;margin:1rem 0}th,td{text-align:left;border-bottom:1px solid #8886;vertical-align:top;padding:8px;overflow-wrap:anywhere}th{font-weight:600}small{opacity:.85}code{overflow-wrap:anywhere}
</style></head><body><h1>Purgeth It</h1><p><em>That it may bring forth more fruit.</em></p><h2>Read-only inventory</h2>
'@)
    [void]$b.AppendLine('<p>Completed ' + (ConvertTo-HtmlText $s.FinishedUtc) + ' UTC | v' + (ConvertTo-HtmlText $s.Version) + '</p>')
    [void]$b.AppendLine('<p>Roots: ' + (ConvertTo-HtmlText ($s.Roots -join ' | ')) + '</p><div class="metrics">')
    foreach ($m in @(@{Label='Inventoried files';Value=$s.FileCount},@{Label='Logical size';Value=(Format-LogicalSize $s.LogicalBytes)},@{Label='Duplicate groups';Value=$s.DuplicateGroups},@{Label='Nominal duplicate bytes';Value=(Format-LogicalSize $s.NominalDuplicateBytes)},@{Label='Skipped entries';Value=$s.SkippedCount},@{Label='Failed/changed hashes';Value=$s.HashFailedCount})) {
        [void]$b.AppendLine('<div class="metric"><small>' + (ConvertTo-HtmlText $m.Label) + '</small><strong>' + (ConvertTo-HtmlText $m.Value) + '</strong></div>')
    }
    [void]$b.AppendLine('</div><p class="note">No cleanup is authorized. Categories are naming heuristics, not proof of redundancy. Duplicate groups share SHA-256 values observed during the scan. No retained copy has been designated. Nominal duplicate bytes are not actual reclaimable disk space (hard links, compression, sparse files and storage allocation are not measured). Protected and inaccessible entries are excluded; skipped directories may contain many files.</p>')
    if (-not $s.HashEnabled) { [void]$b.AppendLine('<p class="note">Hashing disabled. Duplicate detection was not performed.</p>') }
    [void]$b.AppendLine('<h2>Categories</h2>')
    Add-ReportTable $b @('Category','Files','Logical size') @(foreach ($x in $Data.Categories) { @{Cells=@($x.Category,$x.Count,(Format-LogicalSize $x.Bytes))} })
    [void]$b.AppendLine('<h2>Top-level storage (largest 100)</h2>')
    Add-ReportTable $b @('Root','Folder','Files','Logical size') @(foreach ($x in @($Data.Folders | Select-Object -First 100)) { @{Cells=@($x.Root,$x.Folder,$x.Count,(Format-LogicalSize $x.Bytes))} })
    [void]$b.AppendLine('<h2>Largest inventoried files (first 100)</h2>')
    Add-ReportTable $b @('Path','Category','Size','Age (days)') @(foreach ($x in @($Data.Files | Sort-Object Bytes -Descending | Select-Object -First 100)) { @{Cells=@($x.Path,$x.Category,(Format-LogicalSize $x.Bytes),$x.AgeDays)} })
    [void]$b.AppendLine('<h2>Hash-verified duplicate groups (largest 50)</h2>')
    Add-ReportTable $b @('SHA-256','Members','Size per file','Paths (first 10 per group)') @(foreach ($x in @($Data.Duplicates | Sort-Object NominalDuplicateBytes -Descending | Select-Object -First 50)) { @{Cells=@($x.GroupId,$x.MemberCount,(Format-LogicalSize $x.BytesPerFile),(@($x.Paths | Select-Object -First 10) -join ' | '))} })
    [void]$b.AppendLine('<h2>Skipped entries (first 100)</h2>')
    Add-ReportTable $b @('Path','Reason') @(foreach ($x in @($Data.Skipped | Select-Object -First 100)) { @{Cells=@($x.Path,$x.Reason)} })
    [void]$b.AppendLine('<p>Full local outputs: inventory.json, files.csv, categories.csv, folders.csv, duplicates.csv and skipped.csv. Reports contain private local paths and should not be shared without review.</p></body></html>')
    Set-Content -LiteralPath (Join-Path $run 'report.html') -Value $b.ToString() -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $run 'COMPLETE.txt') -Value ('Completed ' + $s.FinishedUtc) -Encoding UTF8
    return $run
}
