# Whole-folder recovery: only verified disposable implementation trees, never
# recursively delete. Same-volume rename preserves the original directory.
function Test-ImplementationFolderName {
    param([string]$Name)
    return ($Name -match '^[a-zA-Z0-9][a-zA-Z0-9 ._-]{0,180}$' -and
        $Name -match '(?:^|[ _-])(?:implementation[ _-]+[0-9]+|design[ _-]+continuity)(?:[ _.-]|$)' -and
        -not (Test-ReviewOnlyName $Name) -and $Name -notmatch '(?:recovery|release|production|task|evidence|protected[ _-]?preview|development[ _-]?db|final[ _-]?usability|snapshot|research|data[ _-]?collection)')
}
function Assert-FolderLogicalPath {
    param([string]$Path,[bool]$Directory,$Context)
    if (-not (Test-InPath $Path $Context.Root)) { throw 'Folder item outside original root' }
    foreach ($p in $Context.Protected) { if (Test-InPath $Path $p) { throw 'Original path protected' } }
    $name=Split-Path -Leaf $Path
    if (Test-ReviewOnlyName $name) { throw 'Review-only folder item name' }
    if ($Directory) {
        if ($Context.Config.excludedDirectoryNames -contains $name -or $name -match '(?:^\.|^node_modules$|^venv$|^dist$|^build$|^coverage$|^screenshots?$|^logs?$|^reports?$|^output$)') { throw 'Protected or generated dependency directory' }
    } else {
        foreach ($pattern in $Context.Config.excludedFilePatterns) { if (Test-Pattern $name $pattern) { throw 'Protected folder file name' } }
        # Narrow initial scope: ordinary implementation source and text, not
        # datasets, office documents, nested archives, media or executables.
        if ([IO.Path]::GetExtension($name) -notin @('.ps1','.psm1','.sql','.ts','.tsx','.js','.jsx','.mjs','.cjs','.css','.html','.htm','.md','.txt','.json','.toml','.yaml','.yml','.r','.rmd','.sh','.py','.xml','.gitignore','.gitattributes')) { throw 'File type outside implementation folder scope' }
    }
}
function Assert-FolderPairPaths {
    param([string]$Folder,[string]$Archive,$Context)
    if ((Split-Path -Parent $Folder) -ne $Context.Root -or (Split-Path -Parent $Archive) -ne $Context.Root -or
        -not (Test-ImplementationFolderName (Split-Path -Leaf $Folder)) -or
        -not [string]::Equals((Split-Path -Leaf $Archive),((Split-Path -Leaf $Folder)+'.zip'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Not a supported top-level implementation folder and matching ZIP' }
    Assert-FolderLogicalPath $Folder $true $Context
    Assert-OrdinaryAncestors $Archive
    $zipItem=Get-Item -LiteralPath $Archive -Force -ErrorAction Stop
    Assert-ArchiveReviewItem $zipItem $Context
    if ($zipItem.PSIsContainer -or $zipItem.Length -le 0 -or $zipItem.Length -gt 256MB -or ($zipItem.Attributes -band [IO.FileAttributes]::ReadOnly)) { throw 'Unsupported retained ZIP' }
    return $zipItem
}
function Get-FolderScopedTree {
    param([string]$Actual,[string]$Original,$Context,[switch]$RequireAge)
    Assert-FolderLogicalPath $Original $true $Context
    $actualCtx=[pscustomobject]@{Root=$Actual;Config=$Context.Config;Protected=$Context.Protected}
    $tree=Get-ArchiveReviewTree $Actual $actualCtx
    $top=Get-Item -LiteralPath $Actual -Force -ErrorAction Stop
    $cutoff=[datetime]::UtcNow.AddDays(-1)
    if (($top.Attributes -band [IO.FileAttributes]::ReadOnly) -or ($RequireAge -and $top.LastWriteTimeUtc -gt $cutoff)) { throw 'Folder is read-only or too recent' }
    foreach ($entry in $tree.Values) {
        $logical=Join-Path $Original ($entry.Name.Replace('/','\'))
        Assert-FolderLogicalPath $logical ($entry.Kind -eq 'Directory') $Context
        if (($entry.Attributes -band [long][IO.FileAttributes]::ReadOnly) -or ($RequireAge -and $entry.Kind -eq 'File' -and $entry.Ticks -gt $cutoff.Ticks)) { throw 'Folder contains read-only or recent items' }
    }
    return $tree
}
function Get-FolderRecoverySnapshot {
    param([string]$Actual,[string]$Original,$Context,[switch]$RequireAge)
    $tree=Get-FolderScopedTree $Actual $Original $Context -RequireAge:$RequireAge
    [long]$bytes=0; $files=0
    $entries=@(foreach ($name in @($tree.Keys | Sort-Object)) {
        $f=$tree[$name]; $hash=''
        if ($f.Kind -eq 'File') {
            Assert-OrdinaryAncestors $f.Path
            $item=Get-Item -LiteralPath $f.Path -Force -ErrorAction Stop
            if ($item.PSIsContainer -or $item.Length -ne $f.Bytes -or $item.LastWriteTimeUtc.Ticks -ne $f.Ticks) { throw 'File changed during folder snapshot' }
            $stream=[IO.File]::Open($f.Path,'Open','Read','Read')
            try { $hash=Get-BoundedArchiveHash $stream $f.Bytes } finally { $stream.Dispose() }
            $bytes+=$f.Bytes; $files++
        }
        [pscustomobject][ordered]@{Name=$f.Name;Kind=$f.Kind;Bytes=$f.Bytes;Sha256=$hash}
    })
    $after=Get-FolderScopedTree $Actual $Original $Context -RequireAge:$RequireAge
    if ($tree.Count -ne $after.Count) { throw 'Folder snapshot path count changed' }
    foreach ($name in $tree.Keys) {
        $a=$tree[$name]
        if (-not $after.ContainsKey($name)) { throw 'Folder snapshot path changed' }
        $b=$after[$name]
        if ($a.Name -cne $b.Name -or $a.Kind -ne $b.Kind -or $a.Bytes -ne $b.Bytes -or $a.Attributes -ne $b.Attributes -or ($a.Kind -eq 'File' -and $a.Ticks -ne $b.Ticks)) { throw 'Folder snapshot metadata changed' }
    }
    if ($files -le 0 -or $bytes -le 0) { throw 'Empty folder is not a cleanup candidate' }
    # A deterministic path/content digest (including empty directories). It is
    # not a claim of equivalence of Windows ACLs or alternate stream metadata.
    $json=ConvertTo-Json -InputObject $entries -Depth 4 -Compress
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $digest=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($json))).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
    [pscustomobject]@{Digest=$digest;Files=$files;Bytes=$bytes;Entries=$entries.Count}
}
function Get-FolderCleanupRecommendation {
    param($Review,$Context)
    if ($Review.State -ne 'Content match' -or $Review.Bytes -le 0) { return }
    try {
        $folder=ConvertTo-LocalPath $Review.Folder; $archive=ConvertTo-LocalPath $Review.Archive
        $z=Assert-FolderPairPaths $folder $archive $Context
        if ($z.LastWriteTimeUtc -gt [datetime]::UtcNow.AddDays(-1)) { throw 'ZIP too recent' }
        $tree=Get-FolderScopedTree $folder $folder $Context -RequireAge
        [long]$bytes=0; $files=0; foreach ($f in $tree.Values) { if ($f.Kind -eq 'File') { $files++; $bytes+=$f.Bytes } }
        if ($bytes -ne $Review.Bytes -or $files -ne $Review.Files) { throw 'Folder changed after comparison' }
        $ks=[IO.File]::Open($archive,'Open','Read','Read')
        try { $hash=Get-StreamSha256 $ks } finally { $ks.Dispose() }
        $age=[int][math]::Floor(([datetime]::UtcNow-(Get-Item -LiteralPath $folder -Force).LastWriteTimeUtc).TotalDays)
        [pscustomobject]@{Level=2;Path=$folder;Keeper=$archive;Bytes=$bytes;AgeDays=$age;Sha256=$hash;Reason='Verified implementation folder; retain matching ZIP; recoverable move only';Rule='verified-implementation-folder-v1';Action='Recommended'}
    } catch { Write-Verbose ('Folder remains advisory: '+$_.Exception.Message) }
}
function Invoke-VerifiedFolderCleanup {
    param([string]$Root,[string]$DefaultConfigPath,[string]$ConfigPath,[string]$Quarantine,[object[]]$Plan,[switch]$Approved)
    if (-not $Approved) { throw 'Explicit folder cleanup approval required' }
    $ctx=Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    Add-Type -AssemblyName System.IO.Compression
    $q=Get-QuarantineRoot $ctx.Root $Quarantine
    Assert-OrdinaryAncestors (Join-Path $q '.lock') -AllowMissing
    $lock=[IO.File]::Open((Join-Path $q '.lock'),'OpenOrCreate','ReadWrite','None')
    try {
        foreach ($row in $Plan) {
            $id=''; $status='Skipped'; $detail=''; $dest=''
            try {
                if ($row.Rule -ne 'verified-implementation-folder-v1' -or $row.Level -ne 2 -or $row.Sha256 -notmatch '^[0-9a-f]{64}$' -or $row.Bytes -le 0) { throw 'Invalid folder cleanup row' }
                $folder=ConvertTo-LocalPath $row.Path; $archive=ConvertTo-LocalPath $row.Keeper
                $z=Assert-FolderPairPaths $folder $archive $ctx
                if ($z.LastWriteTimeUtc -gt [datetime]::UtcNow.AddDays(-1)) { throw 'ZIP too recent' }
                $ks=[IO.File]::Open($archive,'Open','Read','Read')
                try {
                    if ((Get-StreamSha256 $ks) -ne $row.Sha256) { throw 'Retained ZIP changed since recommendation' }
                    $snapshot=Get-FolderRecoverySnapshot $folder $folder $ctx -RequireAge
                    $verified=(Invoke-ArchiveReviewStableComparison { Compare-ArchiveReviewPair $archive $folder $ctx }).Comparison
                    if ($verified.Bytes -ne $row.Bytes -or $verified.Bytes -ne $snapshot.Bytes -or $verified.Files -ne $snapshot.Files) { throw 'Folder changed since recommendation' }
                    $null=Get-FolderScopedTree $folder $folder $ctx -RequireAge
                    $id=[guid]::NewGuid().ToString('N'); $record=Join-Path $q $id
                    $null=[IO.Directory]::CreateDirectory($record); Assert-OrdinaryAncestors $record
                    $dest=Join-Path $record 'payload'
                    Write-CleanupRecord (Join-Path $record 'manifest.json') ([ordered]@{Version=2;Id=$id;Root=$ctx.Root;Original=$folder;Keeper=$archive;Sha256=$row.Sha256;TreeDigest=$snapshot.Digest;Bytes=$snapshot.Bytes;Files=$snapshot.Files;Entries=$snapshot.Entries;Utc=[datetime]::UtcNow.ToString('o');Rule=$row.Rule})
                    # Rename, never copy-and-delete. No recursive removal.
                    [IO.Directory]::Move($folder,$dest)
                    $status='NeedsAttention'
                    $post=Get-FolderRecoverySnapshot $dest $folder $ctx
                    if ($post.Digest -ne $snapshot.Digest -or $post.Bytes -ne $snapshot.Bytes -or $post.Entries -ne $snapshot.Entries) { throw 'Moved tree differs from recorded snapshot; retained intact for inspection' }
                    Write-CleanupRecord (Join-Path $record 'folder-verified.json') ([ordered]@{Id=$id;Utc=[datetime]::UtcNow.ToString('o');TreeDigest=$snapshot.Digest})
                    $status='Quarantined'
                } finally { $ks.Dispose() }
            } catch { $detail=$_.Exception.Message; if ($dest -and (Test-Path -LiteralPath $dest)) { $status='NeedsAttention' } }
            [pscustomobject]@{Path=$row.Path;Id=$id;Status=$status;Detail=$detail}
        }
    } finally { $lock.Dispose() }
}
function Restore-VerifiedFolderRecord {
    param($Manifest,[string]$Record,[string]$Id,$Context)
    # Called under the same quarantine lock as legacy file restoration.
    if ($Manifest.Version -ne 2 -or $Manifest.Rule -ne 'verified-implementation-folder-v1' -or $Manifest.TreeDigest -notmatch '^[0-9a-f]{64}$' -or $Manifest.Id -ne $Id -or $Manifest.Root -ne $Context.Root -or $Manifest.Files -le 0 -or $Manifest.Entries -lt $Manifest.Files -or $Manifest.Entries -gt 2000 -or $Manifest.Bytes -le 0 -or $Manifest.Bytes -gt 256MB) { throw 'Invalid folder recovery manifest' }
    $original=ConvertTo-LocalPath $Manifest.Original
    $archive=ConvertTo-LocalPath $Manifest.Keeper
    if ((Split-Path -Parent $original) -ne $Context.Root -or -not (Test-ImplementationFolderName (Split-Path -Leaf $original)) -or $archive -ne ($original+'.zip')) { throw 'Invalid original folder or ZIP path' }
    foreach ($marker in @('restored.json','removed.json','removal-intent.json')) { if (Test-Path -LiteralPath (Join-Path $Record $marker)) { throw 'Folder record already completed or needs inspection' } }
    if (Test-Path -LiteralPath $original) { throw 'Original path occupied; never overwrite' }
    $payload=Join-Path $Record 'payload'; Assert-OrdinaryAncestors $payload
    if (-not (Test-Path -LiteralPath $payload -PathType Container)) { throw 'Folder payload missing' }
    if (@(Get-ChildItem -LiteralPath $Record -Force | Where-Object Name -notin @('manifest.json','payload','folder-verified.json')).Count) { throw 'Unexpected folder recovery record contents' }
    $snapshot=Get-FolderRecoverySnapshot $payload $original $Context
    if ($snapshot.Digest -ne $Manifest.TreeDigest -or $snapshot.Bytes -ne $Manifest.Bytes -or $snapshot.Files -ne $Manifest.Files -or $snapshot.Entries -ne $Manifest.Entries) { throw 'Folder payload integrity failure' }
    Assert-OrdinaryAncestors $original -AllowMissing
    [IO.Directory]::Move($payload,$original)
    Write-CleanupRecord (Join-Path $Record 'restored.json') ([ordered]@{Utc=[datetime]::UtcNow.ToString('o');Id=$Id})
    return $original
}
