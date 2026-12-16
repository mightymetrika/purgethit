# Read-only comparison. Never extract ZIP entries or move directories.
function Assert-ArchiveReviewItem {
    param($Item,$Context)
    Assert-OrdinaryAncestors $Item.FullName
    if ((Get-ProtectionReason $Item $Context.Config $Context.Protected) -or ($Item.Attributes -band ([IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::Encrypted)) -or ($Item.PSObject.Properties['LinkType'] -and $Item.LinkType)) { throw 'Protected, linked or unsupported item' }
    if (-not (Test-InPath $Item.FullName $Context.Root)) { throw 'Item outside review root' }
    if (-not $Item.PSIsContainer) {
        $streams=@(Get-Item -LiteralPath $Item.FullName -Stream * -ErrorAction Stop)
        if (@($streams | Where-Object { $_.Stream -notin @(':$DATA','Zone.Identifier') }).Count) { throw 'Additional alternate file streams present' }
    }
}
function ConvertTo-ArchiveRelativeName {
    param([string]$Name)
    $relative=$Name.Replace('\','/')
    if ($relative.EndsWith('/')) { $relative=$relative.Substring(0,$relative.Length-1) }
    if (-not $relative -or $relative.Length -gt 220) { throw 'Empty or overlong ZIP path' }
    foreach ($part in $relative.Split('/')) {
        if (-not $part -or $part -in @('.','..') -or $part -match '[\x00-\x1f<>:"|?*]' -or $part.EndsWith('.') -or $part.EndsWith(' ') -or $part -match '^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') { throw 'Unsafe or ambiguous ZIP path' }
    }
    return $relative
}
function Add-ArchiveReviewEntry {
    param([hashtable]$Map,[string]$Name,[string]$Kind,$Entry)
    if ($Map.ContainsKey($Name)) {
        if (-not [string]::Equals($Map[$Name].Name,$Name,[StringComparison]::Ordinal) -or $Map[$Name].Kind -ne 'Directory' -or $Kind -ne 'Directory') { throw 'Conflicting or duplicate ZIP paths' }
        return
    }
    $Map[$Name]=[pscustomobject]@{Name=$Name;Kind=$Kind;Entry=$Entry}
    if ($Map.Count -gt 2000) { throw 'ZIP tree entry limit exceeded' }
}
function Get-ArchiveReviewTree {
    param([string]$Folder,$Context)
    $top=Get-Item -LiteralPath $Folder -Force -ErrorAction Stop
    if (-not $top.PSIsContainer) { throw 'Expected an extracted directory' }
    Assert-ArchiveReviewItem $top $Context
    $map=@{}; $stack=New-Object 'System.Collections.Generic.Stack[string]'; $stack.Push($Folder)
    [long]$bytes=0
    while ($stack.Count) {
        $dir=$stack.Pop(); Assert-OrdinaryAncestors $dir
        foreach ($item in Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop) {
            Assert-ArchiveReviewItem $item $Context
            $rel=ConvertTo-ArchiveRelativeName ($item.FullName.Substring($Folder.Length+1))
            if ($map.ContainsKey($rel)) { throw 'Ambiguous directory paths' }
            $kind='Directory'; [long]$length=0
            if ($item.PSIsContainer) { $stack.Push($item.FullName) } else { $kind='File'; $length=$item.Length; $bytes+=$length }
            $map[$rel]=[pscustomobject]@{Name=$rel;Kind=$kind;Path=$item.FullName;Bytes=$length;Ticks=$item.LastWriteTimeUtc.Ticks;Attributes=[long]$item.Attributes}
            if ($map.Count -gt 2000 -or $bytes -gt 256MB) { throw 'Extracted tree exceeds review limits' }
        }
    }
    return $map
}
function Get-BoundedArchiveHash {
    param([IO.Stream]$Stream,[long]$Expected)
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        $buffer=New-Object byte[] 65536; [long]$count=0
        while (($n=$Stream.Read($buffer,0,$buffer.Length)) -gt 0) {
            $count+=$n
            if ($count -gt $Expected -or $count -gt 256MB) { throw 'Stream exceeds declared length' }
            $null=$sha.TransformBlock($buffer,0,$n,$buffer,0)
        }
        if ($count -ne $Expected) { throw 'Stream length differs' }
        $null=$sha.TransformFinalBlock($buffer,0,0)
        return [BitConverter]::ToString($sha.Hash).Replace('-','').ToLowerInvariant()
    } finally { $sha.Dispose() }
}
function Compare-ArchiveReviewPair {
    param([string]$Archive,[string]$Folder,$Context)
    $zipItem=Get-Item -LiteralPath $Archive -Force -ErrorAction Stop
    Assert-ArchiveReviewItem $zipItem $Context
    if ($zipItem.PSIsContainer -or $zipItem.Length -gt 256MB) { throw 'ZIP exceeds review limits or is not a file' }
    $tree=Get-ArchiveReviewTree $Folder $Context
    $fs=[IO.File]::Open($Archive,'Open','Read','Read')
    try {
        $zip=[IO.Compression.ZipArchive]::new($fs,[IO.Compression.ZipArchiveMode]::Read,$true)
        try {
            if ($zip.Entries.Count -gt 2000) { throw 'ZIP entry limit exceeded' }
            $map=@{}; $explicit=@{}; [long]$total=0; $files=0
            foreach ($entry in $zip.Entries) {
                $name=ConvertTo-ArchiveRelativeName $entry.FullName
                if ($explicit.ContainsKey($name)) { throw 'Duplicate explicit ZIP path' }; $explicit[$name]=$true
                $isDirectory=$entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')
                if ($entry.PSObject.Properties['ExternalAttributes']) {
                    $attrs=[long]$entry.ExternalAttributes
                    $unixType=($attrs -shr 16) -band 0xF000
                    if ($unixType -notin @(0,0x4000,0x8000) -or ($attrs -band 0x400)) { throw 'ZIP link or special entry refused' }
                    if (($unixType -eq 0x4000 -and -not $isDirectory) -or ($unixType -eq 0x8000 -and $isDirectory)) { throw 'ZIP entry type conflicts with path' }
                }
                $parts=$name.Split('/')
                for ($i=1;$i -lt $parts.Count;$i++) { Add-ArchiveReviewEntry $map ($parts[0..($i-1)] -join '/') 'Directory' $null }
                if ($isDirectory) {
                    if ($entry.Length -ne 0) { throw 'Directory entry contains data' }
                    Add-ArchiveReviewEntry $map $name 'Directory' $null
                } else {
                    $total+=$entry.Length; $files++
                    if ($total -gt 256MB -or $entry.Length -lt 0) { throw 'ZIP expanded size limit exceeded' }
                    Add-ArchiveReviewEntry $map $name 'File' $entry
                }
            }
            if ($files -eq 0) { throw 'Empty archive is not a cleanup candidate' }
            if ($map.Count -ne $tree.Count) { throw 'Directory and ZIP path counts differ' }
            foreach ($name in $map.Keys) {
                $z=$map[$name]
                if (-not $tree.ContainsKey($name) -or -not [string]::Equals($tree[$name].Name,$name,[StringComparison]::Ordinal) -or $tree[$name].Kind -ne $z.Kind) { throw 'Missing, additional, differently cased or conflicting path' }
                if ($z.Kind -eq 'File' -and $tree[$name].Bytes -ne $z.Entry.Length) { throw 'File sizes differ' }
            }
            foreach ($name in $map.Keys) {
                $z=$map[$name]; if ($z.Kind -ne 'File') { continue }
                $f=$tree[$name]
                $current=Get-Item -LiteralPath $f.Path -Force -ErrorAction Stop
                Assert-ArchiveReviewItem $current $Context
                if ($current.PSIsContainer -or $current.Length -ne $f.Bytes -or $current.LastWriteTimeUtc.Ticks -ne $f.Ticks) { throw 'File changed during review' }
                $disk=[IO.File]::Open($f.Path,'Open','Read','Read')
                try {
                    $entryStream=$z.Entry.Open()
                    try {
                        if ((Get-BoundedArchiveHash $disk $f.Bytes) -ne (Get-BoundedArchiveHash $entryStream $f.Bytes)) { throw 'File contents differ' }
                    } finally { $entryStream.Dispose() }
                } finally { $disk.Dispose() }
            }
            $after=Get-ArchiveReviewTree $Folder $Context
            if ($after.Count -ne $tree.Count) { throw 'Directory changed during review' }
            foreach ($name in $tree.Keys) {
                $a=$tree[$name]
                if (-not $after.ContainsKey($name)) { throw 'Directory changed during review' }
                $b=$after[$name]
                if (-not [string]::Equals($a.Name,$b.Name,[StringComparison]::Ordinal) -or $a.Kind -ne $b.Kind -or $a.Bytes -ne $b.Bytes) { throw 'Directory changed during review' }
                if ($a.Ticks -ne $b.Ticks -or $a.Attributes -ne $b.Attributes) {
                    throw ('Tree metadata changed during review: {0}; UTC write ticks {1} -> {2}; attributes {3} -> {4}' -f $name,$a.Ticks,$b.Ticks,$a.Attributes,$b.Attributes)
                }
            }
            $now=Get-Item -LiteralPath $Archive -Force -ErrorAction Stop
            Assert-ArchiveReviewItem $now $Context
            if ($now.Length -ne $zipItem.Length -or $now.LastWriteTimeUtc.Ticks -ne $zipItem.LastWriteTimeUtc.Ticks) { throw 'ZIP changed during review' }
            return [pscustomobject]@{Files=$files;Bytes=$total}
        } finally { $zip.Dispose() }
    } finally { $fs.Dispose() }
}
# A metadata change invalidates the first observation. Retry the entire read-only
# comparison once, not merely the final snapshot or failed assertion.
function Invoke-ArchiveReviewStableComparison {
    param([Parameter(Mandatory)][scriptblock]$Compare)
    try {
        $verified=& $Compare
        return [pscustomobject]@{Comparison=$verified;Retried=$false;FirstReason=''}
    } catch {
        $firstReason=$_.Exception.Message
        if (-not $firstReason.StartsWith('Tree metadata changed during review: ',[StringComparison]::Ordinal)) { throw }
        Write-Verbose ("First observation refused: {0}. Starting one fresh full comparison." -f $firstReason)
    }
    # Intentionally outside the catch: a second failure propagates, without another retry.
    $verified=& $Compare
    return [pscustomobject]@{Comparison=$verified;Retried=$true;FirstReason=$firstReason}
}
function Get-ArchiveFolderReview {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath,[ValidateRange(1,100)][int]$MaximumPairs=40)
    $ctx=Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    Add-Type -AssemblyName System.IO.Compression
    $items=@(Get-ChildItem -LiteralPath $ctx.Root -Force -ErrorAction Stop)
    $dirs=@{}; foreach ($d in $items) { if ($d.PSIsContainer) { $dirs[$d.Name]=$d.FullName } }
    $pairs=@(foreach ($z in $items) { if (-not $z.PSIsContainer -and $z.Extension -eq '.zip' -and $dirs.ContainsKey($z.BaseName)) { $z } })
    $processed=0
    foreach ($z in @($pairs | Sort-Object Name)) {
        $folder=$dirs[$z.BaseName]; $processed++
        $state='Not verified'; $reason=''; [long]$bytes=0; $files=0
        if ($processed -gt $MaximumPairs) { $state='Not checked'; $reason='Pair limit reached' }
        else {
            try {
                $observation=Invoke-ArchiveReviewStableComparison { Compare-ArchiveReviewPair $z.FullName $folder $ctx }
                $result=$observation.Comparison
                $state='Content match'; $reason='All relative paths and file contents match; review only'; $bytes=$result.Bytes; $files=$result.Files
                if ($observation.Retried) { $reason='Full fresh comparison matched after first metadata change; review only. '+$observation.FirstReason }
            } catch {
                $reason=$_.Exception.Message
                Write-Verbose ("Archive pair {0}: {1}`nError ID: {2}`nPosition: {3}`nStack: {4}" -f $z.Name,$reason,$_.FullyQualifiedErrorId,$_.InvocationInfo.PositionMessage,$_.ScriptStackTrace)
            }
        }
        [pscustomobject]@{Folder=$folder;Archive=$z.FullName;State=$state;Files=$files;Bytes=$bytes;Reason=$reason;CleanupAuthorized=$false}
    }
}
