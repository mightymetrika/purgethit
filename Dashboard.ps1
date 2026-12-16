#requires -Version 5.1
[CmdletBinding()]
param([switch]$EnableCleanup,[switch]$SelfTest,[switch]$OpenHistory,[ValidateRange(90,3650)][int]$InstallerMinimumAgeDays=365)
if ($SelfTest -and $EnableCleanup) { throw 'Self-test is preview only' }
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
Import-Module (Join-Path $PSScriptRoot 'src\PurgethIt.psm1') -Force
$root=Join-Path $HOME 'Downloads'
$base=Join-Path $PSScriptRoot 'config\default.json'
$local=Join-Path $PSScriptRoot '.purgethit\config.json'
$cfg=@{Root=$root;DefaultConfigPath=$base}
if (Test-Path -LiteralPath $local -PathType Leaf) { $cfg.ConfigPath=$local }
$q=Join-Path $PSScriptRoot '.purgethit\quarantine'
$reportDirectory=Join-Path $PSScriptRoot '.purgethit\reports'
$script:plan=@(); $script:inventory=$null; $script:reportPath=''; $script:history=@(); $script:view='plan'; $script:archiveRows=@(); $script:selection=@{}; $script:rendering=$false; $script:quarantineSummary=''
$form=New-Object Windows.Forms.Form
$form.Text='Purgeth It | Cleanup dashboard (v0.2.0)'
$form.ClientSize=New-Object Drawing.Size(1020,680)
$form.MinimumSize=New-Object Drawing.Size(850,600)
$form.Font=New-Object Drawing.Font('Segoe UI',10)
$title=New-Object Windows.Forms.Label
$title.Text="Purgeth It   |   Downloads`r`nThat it may bring forth more fruit."
$title.Dock='Top'; $title.Height=58; $title.Padding=New-Object Windows.Forms.Padding(10)
$summary=New-Object Windows.Forms.Label
$summary.Dock='Top'; $summary.Height=104; $summary.Padding=New-Object Windows.Forms.Padding(10)
$summary.Text='Scan Downloads to classify cleanup opportunities. No files are moved by a scan.'
$bar=New-Object Windows.Forms.FlowLayoutPanel
$bar.Dock='Top'; $bar.Height=86; $bar.Padding=New-Object Windows.Forms.Padding(8)
function New-Button([string]$Text,[int]$Width) { $b=New-Object Windows.Forms.Button; $b.Text=$Text; $b.Width=$Width; $b.Height=32; $bar.Controls.Add($b); return $b }
$scan=New-Button 'Scan Downloads' 145
$clean=New-Button 'Clean up selected' 155
$hist=New-Button 'Cleanup history' 145
$restore=New-Button 'Restore selected' 145
$reclaim=New-Button 'Reclaim space' 145
$reclaim.Enabled=$false; $reclaim.Visible=$false
$reportButton=New-Button 'Details' 95
$clean.Enabled=$false; $restore.Enabled=$false; $restore.Visible=$false; $reportButton.Enabled=$false
$filter=New-Object Windows.Forms.ComboBox
$filter.DropDownStyle='DropDownList'; $filter.Width=160
$null=$filter.Items.AddRange([object[]]@('Recommended','1 - Very low risk','2 - Low risk','3 - Moderate risk','4 - High risk','5 - Protected / skipped','All levels'))
$filter.SelectedIndex=0
$bar.Controls.Add($filter)
$preferencesButton=New-Button 'Preferences' 145
$grid=New-Object Windows.Forms.DataGridView
$grid.Dock='Fill'; $grid.ReadOnly=$false; $grid.BackgroundColor=[Drawing.Color]::White; $grid.AllowUserToAddRows=$false; $grid.AllowUserToDeleteRows=$false
$grid.SelectionMode='FullRowSelect'; $grid.MultiSelect=$false; $grid.RowHeadersVisible=$false; $grid.AutoSizeColumnsMode='Fill'
$status=New-Object Windows.Forms.Label
$status.Dock='Bottom'; $status.Height=36; $status.Padding=New-Object Windows.Forms.Padding(8)
$status.Text=if ($EnableCleanup) {'Ready to scan. Cleanup is recoverable; reclaiming space requires separate approval.'} else {'Preview mode: selections are illustrative; cleanup and restoration disabled.'}
$form.Controls.Add($grid); $form.Controls.Add($status); $form.Controls.Add($bar); $form.Controls.Add($summary); $form.Controls.Add($title)
function Get-SelectedBatch {
    @($script:plan | Where-Object { $_.Rule -and $script:selection.ContainsKey($_.Path) -and $script:selection[$_.Path] })
}
function Update-QuarantineSummary {
    param([AllowEmptyCollection()][object[]]$Records=@())
    $pending=@($Records | Where-Object State -in @('In quarantine','Folder needs attention'))
    $attention=@($Records | Where-Object State -eq 'Folder needs attention').Count
    [long]$bytes=0; foreach ($r in $pending) { $bytes+=$r.Bytes }
    $script:quarantineSummary="Quarantine: $($pending.Count) recoverable items | $('{0:N2}' -f ($bytes/1MB)) MiB logical size. Open Cleanup history to restore or reclaim eligible files."
    if ($attention) { $script:quarantineSummary += " $attention folder records need attention." }
}
function Update-Summary {
    $n=@(1..5 | ForEach-Object { $level=$_; @($script:plan | Where-Object Level -eq $level).Count })
    $batch=@(Get-SelectedBatch); $available=@($script:plan | Where-Object Rule)
    [long]$bytes=0; foreach ($r in $batch) { $bytes+=$r.Bytes }
    $older=@($batch | Where-Object Rule -eq 'reviewed-older-installer-v1').Count
    $folders=@($script:archiveRows | Where-Object State -eq 'Content match').Count
    $summary.Text="Selected: $($batch.Count) of $($available.Count) recommended items | $('{0:N2}' -f ($bytes/1MB)) MiB to quarantine ($older older installers, not equivalent to retained versions).`r`nVery low: $($n[0]) | Low: $($n[1]) | Moderate: $($n[2]) | High: $($n[3]) | Protected/skipped: $($n[4]) | ZIP folder matches: $folders.`r`n$script:quarantineSummary"
    $clean.Enabled=($EnableCleanup -and $script:view -eq 'plan' -and $batch.Count -gt 0)
}
function Get-DisplayPath([string]$Path) {
    if ($Path -and $Path.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)) { return $Path.Substring($root.Length+1) }
    return $Path
}
function Show-Plan {
    $script:view='plan'; $script:rendering=$true
    try {
        $grid.Columns.Clear(); $grid.ReadOnly=$false
        $check=New-Object Windows.Forms.DataGridViewCheckBoxColumn; $check.Name='Selected'; $check.HeaderText='Clean'; $check.FillWeight=40; $null=$grid.Columns.Add($check)
        foreach ($name in @('Level','Path','MiB','Age (days)','Reason','Keeper','Action')) { $null=$grid.Columns.Add($name,$name); $grid.Columns[$name].ReadOnly=$true }
        $grid.Columns['Path'].FillWeight=210; $grid.Columns['Keeper'].FillWeight=160; $grid.Columns['Reason'].FillWeight=180; $grid.Columns['Level'].FillWeight=35; $grid.Columns['MiB'].FillWeight=45; $grid.Columns['Age (days)'].FillWeight=50; $grid.Columns['Action'].FillWeight=70
        foreach ($r in @($script:plan | Where-Object { $filter.SelectedIndex -eq 6 -or ($filter.SelectedIndex -eq 0 -and $_.Rule) -or ($filter.SelectedIndex -ge 1 -and $filter.SelectedIndex -le 5 -and $_.Level -eq $filter.SelectedIndex) })) {
            $checked=[bool]($r.Rule -and $script:selection.ContainsKey($r.Path) -and $script:selection[$r.Path])
            $i=$grid.Rows.Add([object[]]@($checked,$r.Level,(Get-DisplayPath $r.Path),('{0:N2}' -f ($r.Bytes/1MB)),$r.AgeDays,$r.Reason,(Get-DisplayPath $r.Keeper),$r.Action))
            $g=$grid.Rows[$i]; $g.Tag=$r; $g.Cells['Selected'].ReadOnly=(-not $r.Rule); $g.Cells['Path'].ToolTipText=$r.Path; $g.Cells['Reason'].ToolTipText=$r.Reason; $g.Cells['Keeper'].ToolTipText=$r.Keeper
        }
    } finally { $script:rendering=$false }
    $restore.Enabled=$false; $restore.Visible=$false; $reclaim.Enabled=$false; $reclaim.Visible=$false; $hist.Text='Cleanup history'; $filter.Enabled=$true
    if ($null -ne $script:inventory) { Update-Summary; if ($grid.Rows.Count -eq 0) { $status.Text='No items in this view. Choose another filter or scan again.' } } else { $summary.Text="Scan Downloads to build cleanup recommendations.`r`n$script:quarantineSummary"; $clean.Enabled=$false }
}
function Update-Plan {
    $clean.Enabled=$false; $restore.Enabled=$false; $script:plan=@(); $script:selection=@{}
    if ($null -eq $script:inventory) { return }
    $script:plan=@(Get-UnifiedCleanupPlan @cfg -Inventory $script:inventory -InstallerMinimumAgeDays $InstallerMinimumAgeDays -ArchiveRows $script:archiveRows)
    foreach ($r in $script:plan) { if ($r.Rule) { $script:selection[$r.Path]=$true } }
    Show-Plan
}
function Edit-Preferences {
    $prefs=Get-CleanupPreferences @cfg
    $dialog=New-Object Windows.Forms.Form
    $dialog.Text='Purgeth It | Cleanup preferences'
    $dialog.ClientSize=New-Object Drawing.Size(650,530)
    $dialog.StartPosition='CenterParent'; $dialog.FormBorderStyle='FixedDialog'
    $dialog.MinimizeBox=$false; $dialog.MaximizeBox=$false; $dialog.Font=$form.Font
    $intro=New-Object Windows.Forms.Label
    $intro.SetBounds(12,10,625,88)
    $intro.Text='Only approve disposable downloads you know are not sensitive or relied on by other work. One literal owner or prefix per line; empty lists disable these additional rules. All files still need an old, matching, unnumbered copy in the same top-level Downloads folder. These are optional extra safest-tier rules. Ordinary verified older PDF and HTML duplicates can be recommended without these rules; protected files remain excluded.'
    $dialog.Controls.Add($intro)
    function New-PrefField([string]$Caption,[string]$Value,[int]$Top) {
        $label=New-Object Windows.Forms.Label; $label.SetBounds(12,$Top,625,24); $label.Text=$Caption; $dialog.Controls.Add($label)
        $field=New-Object Windows.Forms.TextBox; $field.SetBounds(12,($Top+25),625,75); $field.Multiline=$true; $field.ScrollBars='Vertical'; $field.Text=$Value; $dialog.Controls.Add($field)
        return $field
    }
    $owners=New-PrefField 'Public repository export owners (.txt only; e.g. public-owner)' ($prefs.RepositoryOwners -join "`r`n") 108
    $html=New-PrefField 'Disposable HTML output filename prefixes (e.g. generated_report_)' ($prefs.HtmlPrefixes -join "`r`n") 221
    $pdf=New-PrefField 'Disposable PDF download filename prefixes (e.g. public_tutorial_)' ($prefs.PdfPrefixes -join "`r`n") 334
    $save=New-Object Windows.Forms.Button; $save.SetBounds(295,470,200,34); $save.Text='Approve and save rules'; $save.DialogResult='OK'
    $cancel=New-Object Windows.Forms.Button; $cancel.SetBounds(505,470,132,34); $cancel.Text='Cancel'; $cancel.DialogResult='Cancel'
    $dialog.Controls.Add($save); $dialog.Controls.Add($cancel); $dialog.CancelButton=$cancel
    try {
        if ($dialog.ShowDialog($form) -ne 'OK') { return }
        $a=@($owners.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $b=@($html.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $c=@($pdf.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $null=Set-CleanupPreferences @cfg -RepositoryOwners $a -HtmlPrefixes $b -PdfPrefixes $c -Approved
        $script:plan=@(); $clean.Enabled=$false; $restore.Enabled=$false
        if ($null -ne $script:inventory) { Update-Plan; $status.Text='Preferences saved. Last scan reclassified; files rechecked before cleanup.' }
        else { $status.Text='Preferences saved locally. Scan Downloads to apply them.' }
    } finally { $dialog.Dispose() }
}
function Refresh-Scan {
    $clean.Enabled=$false; $restore.Enabled=$false; $scan.Enabled=$false; $hist.Enabled=$false; $reportButton.Enabled=$false; $preferencesButton.Enabled=$false; $script:plan=@(); $script:inventory=$null; $script:archiveRows=@(); $script:selection=@{}
    $form.UseWaitCursor=$true; $status.Text='Scanning and hashing matching-size files...'; $form.Refresh()
    try {
        $result=Invoke-PurgethItScan @cfg -ReportDirectory $reportDirectory
        $script:reportPath=Join-Path $result.ReportPath 'report.html'
        $script:inventory=Get-Content -LiteralPath (Join-Path $result.ReportPath 'inventory.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $status.Text='Comparing ZIP files with extracted folders...'; $form.Refresh()
        $script:archiveRows=@(Get-ArchiveFolderReview @cfg)
        $filter.SelectedIndex=0
        Update-Plan; $reportButton.Enabled=$true; $status.Text=if ($grid.Rows.Count) { 'Scan complete. Review is optional; uncheck anything you wish to keep. Quarantine does not reclaim disk space.' } else { 'Scan complete. No recommended cleanup items.' }
        if ($EnableCleanup) {
            try {
                $housekeeping=Complete-DashboardReport -ReportPath $result.ReportPath
                if ($housekeeping.Removed) { $status.Text += " Expired reports removed: $($housekeeping.Removed)." }
                if ($housekeeping.Skipped) { $status.Text += ' Some old reports were retained or need attention.' }
            } catch { $status.Text += ' Report housekeeping skipped; current results are available.'; Write-Warning $_.Exception.Message }
        }
    } finally { $form.UseWaitCursor=$false; $scan.Enabled=$true; $hist.Enabled=$true; $preferencesButton.Enabled=$true }
}
function Get-ReclaimSelection {
    foreach ($g in $grid.Rows) {
        if ($g.Tag -and $g.Tag.State -eq 'In quarantine' -and $g.Tag.Rule -ne 'verified-implementation-folder-v1' -and [bool]$g.Cells['Reclaim'].Value) { $g.Tag }
    }
}
function Update-HistorySummary {
    if ($script:view -ne 'history' -or $script:rendering) { return }
    $batch=@(Get-ReclaimSelection); [long]$bytes=0
    foreach ($r in $batch) { $bytes+=$r.Bytes }
    $older=@($batch | Where-Object Rule -eq 'reviewed-older-installer-v1').Count
    $summary.Text="Checked for permanent removal: $($batch.Count) | $('{0:N2}' -f ($bytes/1MB)) MiB logical size ($older older installers, not equivalent).`r`nRestore a highlighted row, or reclaim space from checked items. Older installers start unchecked. Folders are restore-only. Permanent removal cannot be undone."
    $reclaim.Enabled=($EnableCleanup -and $batch.Count -gt 0)
    $restore.Enabled=($EnableCleanup -and $grid.SelectedRows.Count -eq 1 -and $grid.SelectedRows[0].Tag -and $grid.SelectedRows[0].Tag.State -in @('In quarantine','Folder needs attention'))
}
function Show-History {
    $script:view='history'; $hist.Text='Back to results'; $restore.Visible=$true; $reclaim.Visible=$true; $filter.Enabled=$false; $script:history=@(Get-CleanupHistory -Root $root -Quarantine $q)
    Update-QuarantineSummary -Records $script:history
    $script:rendering=$true
    try {
        $grid.Columns.Clear(); $grid.ReadOnly=$false
        $check=New-Object Windows.Forms.DataGridViewCheckBoxColumn; $check.Name='Reclaim'; $check.HeaderText='Reclaim'; $check.FillWeight=55; $null=$grid.Columns.Add($check)
        foreach ($name in @('Original','MiB','State','Type','UTC')) { $null=$grid.Columns.Add($name,$name); $grid.Columns[$name].ReadOnly=$true }
        $grid.Columns['Original'].FillWeight=260; $grid.Columns['MiB'].FillWeight=55; $grid.Columns['State'].FillWeight=135; $grid.Columns['Type'].FillWeight=100; $grid.Columns['UTC'].FillWeight=115
        foreach ($r in @($script:history | Sort-Object Utc -Descending)) {
            $eligible=$r.State -eq 'In quarantine'
            $older=$r.Rule -eq 'reviewed-older-installer-v1'
            $folder=$r.Rule -eq 'verified-implementation-folder-v1'
            $kind=if ($folder) { 'Folder' } elseif ($older) { 'Older installer' } else { 'Duplicate' }
            $i=$grid.Rows.Add([object[]]@(($eligible -and -not $older -and -not $folder),(Get-DisplayPath $r.Original),('{0:N2}' -f ($r.Bytes/1MB)),$r.State,$kind,$r.Utc))
            $g=$grid.Rows[$i]; $g.Tag=$r; $g.Cells['Original'].ToolTipText=$r.Original; $g.Cells['Reclaim'].ReadOnly=(-not $eligible -or $folder)
        }
    } finally { $script:rendering=$false }
    $clean.Enabled=$false; Update-HistorySummary
    $status.Text=if ($EnableCleanup) {'History loaded. Restore is recoverable; reclaiming space is permanent.'} else {'History loaded in preview mode.'}
}
function Show-Error($e) { $status.Text='Operation stopped. Review the message.'; $null=[Windows.Forms.MessageBox]::Show($e.Exception.Message,'Purgeth It') }
$scan.Add_Click({ try { Refresh-Scan } catch { Show-Error $_ } })
$filter.Add_SelectedIndexChanged({ if ($script:view -eq 'plan') { try { Show-Plan; if ($grid.Rows.Count -gt 0) { $status.Text='Selections apply across filters. Quarantine does not reclaim disk space.' } } catch { $clean.Enabled=$false; Show-Error $_ } } })
$reportButton.Add_Click({ if ($script:reportPath) { Invoke-Item -LiteralPath $script:reportPath } })
$hist.Add_Click({ try { if ($script:view -eq 'history') { Show-Plan; $status.Text=if ($null -ne $script:inventory) {'Scan results restored.'} else {'Scan Downloads to build recommendations.'} } else { Show-History } } catch { Show-Error $_ } })
$preferencesButton.Add_Click({ try { Edit-Preferences } catch { $clean.Enabled=$false; Show-Error $_ } })
$grid.Add_CurrentCellDirtyStateChanged({ if ($grid.IsCurrentCellDirty -and -not $script:rendering) { $null=$grid.CommitEdit([Windows.Forms.DataGridViewDataErrorContexts]::Commit) } })
$grid.Add_CellValueChanged({ param($sender,$e)
    if ($script:rendering) { return }
    if ($script:view -eq 'history') { Update-HistorySummary; return }
    if ($script:view -ne 'plan' -or $e.RowIndex -lt 0 -or $e.ColumnIndex -lt 0 -or $grid.Columns[$e.ColumnIndex].Name -ne 'Selected') { return }
    $g=$grid.Rows[$e.RowIndex]; $r=$g.Tag
    if ($r -and $r.Rule) { $script:selection[$r.Path]=[bool]$g.Cells['Selected'].Value; Update-Summary }
})
$clean.Add_Click({
    try {
        $null=$grid.EndEdit(); $batch=@(Get-SelectedBatch)
        if (-not $EnableCleanup -or -not $batch.Count) { return }
        $older=@($batch | Where-Object Rule -eq 'reviewed-older-installer-v1')
        $prepared=@($batch | Where-Object Rule -ne 'reviewed-older-installer-v1')
        $clean.Enabled=$false; $form.UseWaitCursor=$true; $status.Text='Preparing selected cleanup batch...'; $form.Refresh()
        if ($older.Count) {
            $snapshots=@(Get-InstallerReviewPlan @cfg -Inventory $script:inventory -MinimumAgeDays $InstallerMinimumAgeDays)
            $prepared+=@($snapshots | Where-Object { $_.Path -in @($older | ForEach-Object Path) })
        }
        $form.UseWaitCursor=$false
        if ($prepared.Count -ne $batch.Count) { throw 'A selected installer changed or could not be verified. Scan again.' }
        [long]$bytes=0; foreach ($r in $prepared) { $bytes+=$r.Bytes }
        $answer=[Windows.Forms.MessageBox]::Show("Quarantine $($prepared.Count) selected items ($('{0:N2}' -f ($bytes/1MB)) MiB), including $($older.Count) older installers? Older installers are NOT equivalent to newer ones. All retained copies stay in place. You can restore from history; no disk space is reclaimed.",'Approve cleanup batch','YesNo','Question')
        if ($answer -ne 'Yes') { Update-Summary; $status.Text='Cleanup cancelled.'; return }
        $form.UseWaitCursor=$true; $status.Text='Revalidating and moving selected items...'; $form.Refresh()
        $results=@(Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan $prepared -Approved)
        $ok=@($results | Where-Object Status -eq 'Quarantined').Count
        $script:plan=@(); $script:inventory=$null; $script:selection=@{}; $script:archiveRows=@(); Show-History
        $status.Text="Quarantined: $ok; skipped or needs attention: $($results.Count-$ok). Scan again for a new plan."
        $results | Format-Table Status,Path,Detail -AutoSize | Out-Host
    } catch { $script:plan=@(); $script:inventory=$null; $script:selection=@{}; $clean.Enabled=$false; Show-Error $_ } finally { $form.UseWaitCursor=$false }
})
$grid.Add_SelectionChanged({ if ($script:view -eq 'history' -and -not $script:rendering) { Update-HistorySummary } })
$restore.Add_Click({
    try {
        if (-not $EnableCleanup -or $script:view -ne 'history' -or $grid.SelectedRows.Count -ne 1) { return }
        $row=$grid.SelectedRows[0].Tag
        if (-not $row -or $row.State -notin @('In quarantine','Folder needs attention')) { return }
        $id=[string]$row.Id
        if ([Windows.Forms.MessageBox]::Show('Restore selected item to its original path?','Restore','YesNo','Question') -ne 'Yes') { return }
        $null=Restore-CleanupFile @cfg -Quarantine $q -Id $id -Approved
        $script:plan=@(); $script:inventory=$null; Show-History; $status.Text='Item restored. Scan again for a new plan.'
    } catch { Show-Error $_ }
})
$reclaim.Add_Click({
    try {
        if (-not $EnableCleanup -or $script:view -ne 'history') { return }
        $null=$grid.EndEdit(); $batch=@(Get-ReclaimSelection)
        if (-not $batch.Count) { return }
        [long]$bytes=0; foreach ($r in $batch) { $bytes+=$r.Bytes }
        $older=@($batch | Where-Object Rule -eq 'reviewed-older-installer-v1').Count
        $message="Permanently delete $($batch.Count) checked quarantined files ($('{0:N2}' -f ($bytes/1MB)) MiB logical size)? This includes $older older installers that are NOT equivalent to retained versions. This bypasses the Recycle Bin and cannot be undone. Retained copies are checked again. Actual space freed may differ."
        $answer=[Windows.Forms.MessageBox]::Show($form,$message,'Confirm irreversible removal','YesNo','Warning','Button2')
        if ($answer -ne 'Yes') { $status.Text='Permanent removal cancelled.'; return }
        $reclaim.Enabled=$false; $restore.Enabled=$false; $form.UseWaitCursor=$true; $status.Text='Verifying quarantine and retained copies...'; $form.Refresh()
        $results=@(Invoke-QuarantineReclamation @cfg -Quarantine $q -Ids @($batch | ForEach-Object Id) -Approved)
        $ok=@($results | Where-Object Status -eq 'Permanently removed'); [long]$total=0; foreach ($r in $ok) { $total+=$r.Bytes }
        $script:plan=@(); $script:inventory=$null; $script:selection=@{}; $script:archiveRows=@(); Show-History
        $status.Text="Permanently removed: $($ok.Count); $('{0:N2}' -f ($total/1MB)) MiB logical size; skipped or needs attention: $($results.Count-$ok.Count)."
        $results | Format-Table Status,Id,Detail -AutoSize | Out-Host
    } catch { $reclaim.Enabled=$false; Show-Error $_ } finally { $form.UseWaitCursor=$false }
})
function Assert-Dashboard([bool]$Condition,[string]$Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
    $script:dashboardAssertions++
    Write-Host "PASS: $Message"
}
if ($SelfTest) {
    # Exercise the real scan-to-controls path without displaying a dialog or touching Downloads.
    $testParent=Join-Path $PSScriptRoot 'tests'
    $fixture=Join-Path $testParent ('.fixture-'+[guid]::NewGuid().ToString('N'))
    $root=Join-Path $fixture 'input'
    $q=Join-Path $fixture 'quarantine'
    $reportDirectory=Join-Path $fixture 'reports'
    $cfg=@{Root=$root;DefaultConfigPath=$base}
    $script:dashboardAssertions=0
    $null=New-Item -ItemType Directory -Path $root
    try {
        Refresh-Scan
        Assert-Dashboard ($grid.Rows.Count -eq 0) 'Empty recommended view renders'
        Assert-Dashboard ($reportButton -is [Windows.Forms.Button] -and $reportButton.Enabled -and (Test-Path -LiteralPath $script:reportPath -PathType Leaf)) 'Report button and report path remain separate after scan'
        Assert-Dashboard (-not $clean.Enabled -and -not $restore.Enabled) 'Empty preview disables cleanup and restoration'
        Assert-Dashboard ($status.Text -like 'Scan complete*') 'Successful scan status visible'
        $original=Join-Path $root 'R-4.6.0-win.exe'
        $copy=Join-Path $root 'R-4.6.0-win (1).exe'
        foreach ($path in @($original,$copy)) {
            [IO.File]::WriteAllText($path,'synthetic dashboard fixture')
            [IO.File]::SetLastWriteTimeUtc($path,[DateTime]::UtcNow.AddDays(-10))
        }
        Refresh-Scan
        Assert-Dashboard ($grid.Rows.Count -eq 1 -and $grid.Rows[0].Tag.Path -eq $copy) 'Eligible copy renders in recommended view'
        Assert-Dashboard ($reportButton.Enabled -and -not $clean.Enabled) 'Report enabled and cleanup disabled in preview with eligible file'
        $filter.SelectedIndex=6
        Assert-Dashboard ($grid.Rows.Count -eq 2) 'All-level filter renders both files'
        Show-History
        Assert-Dashboard ($grid.Rows.Count -eq 0 -and -not $restore.Enabled -and $status.Text -like 'History loaded*') 'Empty history renders and clears stale status'
        $filter.SelectedIndex=1
        Refresh-Scan
        Assert-Dashboard ($grid.Rows.Count -eq 1 -and $reportButton.Enabled) 'Scan after history restores the inventory view'
        Assert-Dashboard ((Test-Path -LiteralPath $original -PathType Leaf) -and (Test-Path -LiteralPath $copy -PathType Leaf)) 'Preview retains both fixture files'
        foreach ($path in @((Join-Path $root 'generated_report.html'),(Join-Path $root 'generated_report (1).html'))) {
            [IO.File]::WriteAllText($path,'synthetic HTML fixture')
            [IO.File]::SetLastWriteTimeUtc($path,[DateTime]::UtcNow.AddDays(-10))
        }
        Refresh-Scan
        Assert-Dashboard ($grid.Rows.Count -eq 1) 'Unapproved HTML remains outside safest tier'
        $lastReport=$script:reportPath
        $null=Set-CleanupPreferences @cfg -HtmlPrefixes @('generated_') -Approved
        Update-Plan
        Assert-Dashboard ($grid.Rows.Count -eq 2 -and $script:reportPath -eq $lastReport -and -not $clean.Enabled) 'Saved preference reclassifies cached inventory without rescanning or enabling preview cleanup'
        $null=Set-CleanupPreferences @cfg -Approved
        Update-Plan
        Assert-Dashboard ($grid.Rows.Count -eq 1) 'Revoked preference removes eligibility immediately'
        $oldInstaller=Join-Path $root 'R-4.4.1-win.exe'
        [IO.File]::WriteAllText($oldInstaller,'synthetic older installer')
        [IO.File]::SetLastWriteTimeUtc($oldInstaller,[DateTime]::UtcNow.AddDays(-4000))
        Refresh-Scan
        $filter.SelectedIndex=2
        Assert-Dashboard ($grid.Rows.Count -eq 1 -and $grid.Rows[0].Tag.Path -eq $oldInstaller -and @((Get-SelectedBatch) | Where-Object Path -eq $oldInstaller).Count -eq 1) 'Older installer appears in general low-risk review'
        Assert-Dashboard (-not $clean.Enabled -and (Test-Path -LiteralPath $oldInstaller)) 'Older installer preview leaves all files intact'
        $filter.SelectedIndex=0
        Assert-Dashboard ($grid.Rows.Count -eq 2 -and @((Get-SelectedBatch)).Count -eq 2) 'Recommended view includes safest copy and older installer in one batch'
        $grid.Rows[0].Cells['Selected'].Value=$false
        Assert-Dashboard (@((Get-SelectedBatch)).Count -eq 1) 'Unchecking an item updates batch selection'
        $filter.SelectedIndex=6; $filter.SelectedIndex=0
        Assert-Dashboard (@((Get-SelectedBatch)).Count -eq 1) 'Selection survives filter changes'
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $folder=Join-Path $root 'bundle'; $null=New-Item -ItemType Directory -Path $folder
        [IO.File]::WriteAllText((Join-Path $folder 'item.txt'),'archive fixture')
        [IO.Compression.ZipFile]::CreateFromDirectory($folder,(Join-Path $root 'bundle.zip'))
        Refresh-Scan; $filter.SelectedIndex=2
        Assert-Dashboard (@($script:archiveRows | Where-Object State -eq 'Content match').Count -eq 1) 'Scan automatically compares ZIP folders'
        Assert-Dashboard (@($script:plan | Where-Object { $_.Path -eq $folder -and $_.Level -eq 2 -and -not $_.Rule }).Count -eq 1) 'Matching folder is a single advisory low-risk row'
        Assert-Dashboard (@($script:plan | Where-Object Path -eq (Join-Path $folder 'item.txt')).Count -eq 0) 'Matched folder contents not counted twice'
        Assert-Dashboard (-not $clean.Enabled -and (Test-Path -LiteralPath $folder)) 'Preview cannot move folders or files'
        $implementationFolder=Join-Path $root 'Example_Implementation_01'
        $null=New-Item -ItemType Directory -Path $implementationFolder
        $implementationFile=Join-Path $implementationFolder 'patch.txt'
        [IO.File]::WriteAllText($implementationFile,'synthetic patch')
        $implementationZip=$implementationFolder+'.zip'
        [IO.Compression.ZipFile]::CreateFromDirectory($implementationFolder,$implementationZip)
        Start-Sleep -Milliseconds 150 # Allow delayed synthetic directory timestamps to settle.
        $oldTime=[datetime]::UtcNow.AddDays(-10)
        [IO.File]::SetLastWriteTimeUtc($implementationFile,$oldTime)
        [IO.File]::SetLastWriteTimeUtc($implementationZip,$oldTime)
        [IO.Directory]::SetLastWriteTimeUtc($implementationFolder,$oldTime)
        Refresh-Scan
        Assert-Dashboard (@(Get-SelectedBatch | Where-Object { $_.Path -eq $implementationFolder -and $_.Rule -eq 'verified-implementation-folder-v1' }).Count -eq 1) 'Eligible implementation folder appears in recommended batch'
        Assert-Dashboard (-not $clean.Enabled -and (Test-Path -LiteralPath $implementationFolder -PathType Container)) 'Folder cleanup remains disabled in preview'
        $folderBatch=@(Get-SelectedBatch | Where-Object Path -eq $implementationFolder)
        $folderResult=@(Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan $folderBatch -Approved)
        Assert-Dashboard ($folderResult.Count -eq 1 -and $folderResult[0].Status -eq 'Quarantined') 'Synthetic folder cleanup creates a history item'
        Show-History
        $folderGrid=@($grid.Rows | Where-Object { $_.Tag.Rule -eq 'verified-implementation-folder-v1' })
        Assert-Dashboard ($folderGrid.Count -eq 1 -and $folderGrid[0].Cells['Reclaim'].ReadOnly -and -not $folderGrid[0].Cells['Reclaim'].Value -and @(Get-ReclaimSelection).Count -eq 0) 'Folder history is restore-only and not reclaimable'
        Assert-Dashboard ($script:quarantineSummary -like 'Quarantine: 1 recoverable items*') 'Main dashboard quarantine summary includes folders'
        $null=Restore-CleanupFile @cfg -Quarantine $q -Id $folderResult[0].Id -Approved
        Show-History
        Assert-Dashboard ($script:quarantineSummary -like 'Quarantine: 0 recoverable items*') 'Quarantine summary updates after restoration'
        Assert-Dashboard ($reclaim.Visible -eq $restore.Visible -and -not $reclaim.Enabled -and @((Get-ReclaimSelection)).Count -eq 0) 'Empty preview history cannot permanently remove items'
        Show-Plan
        Assert-Dashboard (-not $reclaim.Visible -and -not $reclaim.Enabled) 'Reclaim action restricted to history'
        Write-Host "$script:dashboardAssertions dashboard assertions PASS."
        if ((Split-Path -Parent $fixture) -ne $testParent -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture cleanup guard failed' }
        Remove-Item -LiteralPath $fixture -Recurse -Force
    } catch { Write-Warning "Fixture retained: $fixture"; throw }
    finally { $form.Dispose() }
} else {
    try {
        if ($OpenHistory) { Show-History } else {
            try {
                if (Test-Path -LiteralPath $q) { Update-QuarantineSummary -Records @(Get-CleanupHistory -Root $root -Quarantine $q) } else { Update-QuarantineSummary }
            } catch { $script:quarantineSummary='Quarantine summary unavailable. Open Cleanup history for details.' }
            Show-Plan
        }
        $null=$form.ShowDialog()
    } finally { $form.Dispose() }
}
