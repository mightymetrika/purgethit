# Advisory ranking only. No heuristic supplies an executable cleanup rule.
function Test-RepositoryExportName {
    param([string]$Name)
    return ($Name -match '^[a-z0-9][a-z0-9-]*-.+-[0-9a-f]{7,40}(?:\s*\(\d+\))*\.(?:txt|zip|pdf|html?)$')
}
function Get-ReviewVersionIdentity {
    param([string]$Name)
    $ext=[IO.Path]::GetExtension($Name).ToLowerInvariant()
    $stem=[IO.Path]::GetFileNameWithoutExtension($Name)
    if ($stem -match '^(.+?)[ _.-]+v(\d+(?:\.\d+){0,3})$') {
        $family=$Matches[1]; $v=$Matches[2]
        if ($v -notmatch '\.') { $v+='.0' }
        try { return [pscustomobject]@{Key=('version|'+$family+'|'+$ext);Value=[version]$v} } catch { return }
    }
    if ($stem -match '^(.+?)[ _.-]+(\d{4}-\d{2}-\d{2}|\d{8})$') {
        $family=$Matches[1]; $v=$Matches[2]; $date=[datetime]::MinValue
        if ([datetime]::TryParseExact($v,[string[]]@('yyyy-MM-dd','yyyyMMdd'),[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date)) {
            return [pscustomobject]@{Key=('date|'+$family+'|'+$ext);Value=$date}
        }
    }
}
function Test-ReviewPublicSignal {
    param([string]$Name,$Preferences)
    foreach ($owner in $Preferences.RepositoryOwners) {
        if ($Name -match ('^'+[regex]::Escape($owner)+'-.+-[0-9a-f]{7,40}\.txt$')) { return 'Approved public export family (name evidence)' }
    }
    if ($Name -match '\.pdf$') {
        foreach ($prefix in $Preferences.PdfPrefixes) { if ($Name.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { return 'Approved disposable PDF family (name evidence)' } }
        if ($Name -match '^(?:arxiv[-_ ]\d{4}\.\d{4,5}(?:v\d+)?|[a-z][a-z0-9]+-\d{1,3}-\d{4,6}(?:-s\d+)?)\.pdf$') { return 'Possible public paper filename (not verified online)' }
    }
    return ''
}
function Get-RiskReviewIndex {
    param($Context,$Files)
    $latest=@{}; $identities=@{}
    foreach ($f in $Files) {
        if ($f.Root -ne $Context.Root -or (Split-Path -Parent $f.Path) -ne $Context.Root -or $f.HashStatus -eq 'ChangedOrUnreadable') { continue }
        $name=Split-Path -Leaf $f.Path
        if (Test-ReviewOnlyName $name) { continue }
        $id=Get-ReviewVersionIdentity $name
        if (-not $id) { continue }
        $identities[$f.Path]=$id
        if (-not $latest.ContainsKey($id.Key) -or $id.Value -gt $latest[$id.Key].Identity.Value) { $latest[$id.Key]=[pscustomobject]@{Identity=$id;File=$f} }
    }
    return [pscustomobject]@{Latest=$latest;Identities=$identities}
}
function Get-AdvisoryRisk {
    param($File,$Context,$Preferences,$FileIndex,$Versions,[int]$Level,[string]$Reason)
    $name=Split-Path -Leaf $File.Path
    $result=[pscustomobject]@{Level=$Level;Reason=$Reason;Keeper=''}
    # Do not lower risk for unreadable files, nested content, workflow evidence,
    # private exports, datasets, records or credential-like names.
    if ($File.Root -ne $Context.Root -or (Split-Path -Parent $File.Path) -ne $Context.Root -or $File.HashStatus -eq 'ChangedOrUnreadable' -or $File.AgeDays -lt 7 -or (Test-ReviewOnlyName $name) -or $File.Category -eq 'Workflow acceptance evidence' -or $File.RuleId -eq 'pattern-error') { return $result }
    # Owner-shaped exports are not presumed public. Only explicit public text-export preferences can lower advisory risk.
    if (Test-RepositoryExportName $name) {
        $exportName=Get-CanonicalDownloadName $name
        if (-not $exportName) { $exportName=$name }
        if ((Test-ReviewPublicSignal $exportName $Preferences) -cne 'Approved public export family (name evidence)') { return $result }
    }
    $ext=[IO.Path]::GetExtension($name)
    if ($ext -notin @('.pdf','.txt','.htm','.html','.zip','.docx','.pptx')) { return $result }
    $signals=New-Object 'System.Collections.Generic.List[string]'
    $canonical=Get-CanonicalDownloadName $name
    $verified=$false
    if ($canonical) {
        $signals.Add('Numbered download name')
        $path=Join-Path $Context.Root $canonical
        if ($FileIndex.ContainsKey($path)) {
            $peer=$FileIndex[$path]
            $signals.Add('Unnumbered sibling present')
            if ($File.HashStatus -eq 'Verified' -and $peer.HashStatus -eq 'Verified' -and $File.Sha256 -and $File.Sha256 -eq $peer.Sha256 -and $File.Bytes -eq $peer.Bytes) { $verified=$true; $signals.Add('Matching scan hash'); $result.Keeper=$path }
        }
    }
    $older=$false
    if ($Versions.Identities.ContainsKey($File.Path)) {
        $id=$Versions.Identities[$File.Path]; $latest=$Versions.Latest[$id.Key]
        if ($id.Value -lt $latest.Identity.Value) { $older=$true; $signals.Add('Newer named version/date exists'); $result.Keeper=$latest.File.Path }
    }
    $publicName=if ($canonical) { $canonical } else { $name }
    $public=Test-ReviewPublicSignal $publicName $Preferences
    if ($public) { $signals.Add($public) }
    if ($File.AgeDays -ge 365) { $signals.Add('At least 365 days old') }
    elseif ($File.AgeDays -ge 90) { $signals.Add('At least 90 days old') }
    # Stronger combinations create low-risk REVIEW rows, never automatic moves.
    # Workflow patches and Office documents are capped at moderate risk here.
    $low=($File.AgeDays -ge 90 -and ($verified -or ($public -and $File.AgeDays -ge 365) -or ($older -and $File.AgeDays -ge 365)))
    if ($File.Category -eq 'Workflow implementation artifact' -or $ext -in @('.docx','.pptx','.zip')) { $low=$false }
    if ($low) {
        try { $null=Assert-CleanupFile $File.Path $Context; $result.Level=2 }
        catch { $signals.Add('Filesystem eligibility not established'); $result.Level=[math]::Min($Level,3) }
    } elseif ($canonical -or $older -or $public -or $File.AgeDays -ge 365) { $result.Level=[math]::Min($Level,3) }
    if ($signals.Count -gt 0) { $result.Reason=($signals -join '; ')+'; review only' }
    return $result
}
