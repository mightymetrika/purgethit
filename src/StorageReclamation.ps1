# Irreversible removal is restricted to already-quarantined ordinary files.
# Never delete an original path, retained copy, directory or unknown record.
function Assert-ReclaimRecord {
    param([string]$Id,$Context,[string]$QuarantineRoot)
    if ($Id -notmatch '^[0-9a-f]{32}$') { throw 'Invalid quarantine ID' }
    $dir=Join-Path $QuarantineRoot $Id
    Assert-OrdinaryAncestors $dir
    if (-not (Get-Item -LiteralPath $dir -Force).PSIsContainer) { throw 'Invalid quarantine directory' }
    $mp=Join-Path $dir 'manifest.json'; Assert-OrdinaryAncestors $mp
    $m=Get-Content -LiteralPath $mp -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($m.Version -ne 1 -or $m.Id -ne $Id -or $m.Root -ne $Context.Root -or $m.Sha256 -notmatch '^[0-9a-f]{64}$' -or $m.Bytes -le 0) { throw 'Invalid quarantine manifest' }
    foreach ($marker in @('restored.json','removal-intent.json','removed.json')) {
        if (Test-Path -LiteralPath (Join-Path $dir $marker)) { throw 'Record already restored, removed or requires inspection' }
    }
    $original=ConvertTo-LocalPath $m.Original; $keeperPath=ConvertTo-LocalPath $m.Keeper
    if ((Split-Path -Parent $original) -ne $Context.Root -or (Split-Path -Parent $keeperPath) -ne $Context.Root -or $original -eq $keeperPath) { throw 'Invalid original or keeper path' }
    if (Test-Path -LiteralPath $original) { throw 'Original path exists again; review before removal' }
    foreach ($p in $Context.Protected) { if (Test-InPath $original $p) { throw 'Original path protected' } }
    $name=Split-Path -Leaf $original
    foreach ($pattern in $Context.Config.excludedFilePatterns) { if (Test-Pattern $name $pattern) { throw 'Original name protected' } }
    if (Test-ReviewOnlyName $name) { throw 'Review-only original name' }
    $keeper=Assert-CleanupFile $keeperPath $Context
    $keeperHash=[string]$m.Sha256
    if ($m.Rule -eq 'reviewed-older-installer-v1') {
        Assert-InstallerPair $original $keeperPath $Context
        $keeperHash=[string]$m.KeeperSha256
        if ($keeperHash -notmatch '^[0-9a-f]{64}$' -or (Get-Classification $keeper.Name $Context.Config).Category -ne 'Installer candidate') { throw 'Invalid retained installer record' }
    } else {
        $canonical=Get-CanonicalDownloadName $name
        if (-not $canonical -or -not (Test-RuleName ([string]$m.Rule) $canonical) -or (Join-Path $Context.Root $canonical) -ne $keeperPath -or $keeper.Length -ne $m.Bytes) { throw 'Invalid duplicate record' }
        # Check current family preferences as well as protection/HTML dependencies.
        if ($m.Rule -in @('reviewed-numbered-pdf-v1','reviewed-numbered-html-v1')) {
            if ((Get-UnifiedDuplicateRule $canonical) -ne $m.Rule) { throw 'Reviewed duplicate rule no longer valid' }
        } elseif ((Get-ApprovedDuplicateRule $canonical (Read-CleanupPreferences $Context)) -ne $m.Rule) { throw 'Cleanup preference revoked' }
        $sourceStub=[pscustomobject]@{Name=$name}
        Assert-DuplicateRuleContext $sourceStub $keeper $Context $m.Rule
    }
    if (@(Get-ChildItem -LiteralPath $dir -Force | Where-Object Name -notin @('manifest.json','payload')).Count) { throw 'Unexpected quarantine record contents' }
    $payload=Join-Path $dir 'payload'; Assert-OrdinaryAncestors $payload
    $item=Get-Item -LiteralPath $payload -Force -ErrorAction Stop
    if ($item.PSIsContainer -or $item.Length -ne $m.Bytes -or ($item.Attributes -band ([IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System -bor [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Encrypted)) -or ($item.PSObject.Properties['LinkType'] -and $item.LinkType)) { throw 'Payload is not an ordinary matching file' }
    $streams=@(Get-Item -LiteralPath $payload -Stream * -ErrorAction Stop)
    if (@($streams | Where-Object { $_.Stream -notin @(':$DATA','Zone.Identifier') }).Count) { throw 'Additional payload streams present' }
    [pscustomobject]@{Manifest=$m;Directory=$dir;Payload=$payload;Keeper=$keeperPath;KeeperHash=$keeperHash}
}
function Invoke-QuarantineReclamation {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath,[Parameter(Mandatory)][string]$Quarantine,[Parameter(Mandatory)][string[]]$Ids,[switch]$Approved)
    if (-not $Approved) { throw 'Explicit permanent removal approval required' }
    if (-not $Ids.Count -or @($Ids | Select-Object -Unique).Count -ne $Ids.Count) { throw 'Expected unique selected quarantine IDs' }
    foreach ($id in $Ids) { if ($id -notmatch '^[0-9a-f]{32}$') { throw 'Invalid quarantine ID' } }
    $ctx=Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    $null=Read-CleanupPreferences $ctx
    $q=Get-QuarantineRoot $ctx.Root $Quarantine
    Assert-OrdinaryAncestors (Join-Path $q '.lock') -AllowMissing
    $lock=[IO.File]::Open((Join-Path $q '.lock'),'OpenOrCreate','ReadWrite','None')
    try {
        foreach ($id in $Ids) {
            $state='Skipped'; $detail=''; [long]$bytes=0; $intentWritten=$false
            try {
                $r=Assert-ReclaimRecord $id $ctx $q
                $ks=[IO.File]::Open($r.Keeper,'Open','Read','Read')
                try {
                    if ((Get-StreamSha256 $ks) -ne $r.KeeperHash) { throw 'Retained file contents changed' }
                    # Keep a read handle open with delete sharing, excluding concurrent writers.
                    $payloadStream=[IO.File]::Open($r.Payload,'Open','Read',([IO.FileShare]::Read -bor [IO.FileShare]::Delete))
                    try {
                        if ($payloadStream.Length -ne $r.Manifest.Bytes -or (Get-StreamSha256 $payloadStream) -ne $r.Manifest.Sha256) { throw 'Payload integrity failure' }
                        $fresh=Assert-ReclaimRecord $id $ctx $q
                        if ($fresh.Manifest.Sha256 -ne $r.Manifest.Sha256 -or $fresh.Manifest.Bytes -ne $r.Manifest.Bytes -or $fresh.Keeper -ne $r.Keeper -or $fresh.KeeperHash -ne $r.KeeperHash -or $fresh.Manifest.Original -ne $r.Manifest.Original -or $fresh.Manifest.Rule -ne $r.Manifest.Rule) { throw 'Record changed during verification' }
                        Write-CleanupRecord (Join-Path $r.Directory 'removal-intent.json') ([ordered]@{Id=$id;Utc=[datetime]::UtcNow.ToString('o');Sha256=$r.Manifest.Sha256;Bytes=$r.Manifest.Bytes})
                        $intentWritten=$true
                        # Literal file deletion only. No recursive delete, no Downloads target.
                        [IO.File]::Delete($r.Payload)
                    } finally { $payloadStream.Dispose() }
                    if (Test-Path -LiteralPath $r.Payload) { throw 'Payload remains after removal request' }
                    Write-CleanupRecord (Join-Path $r.Directory 'removed.json') ([ordered]@{Id=$id;Utc=[datetime]::UtcNow.ToString('o');Sha256=$r.Manifest.Sha256;Bytes=$r.Manifest.Bytes})
                    $bytes=[long]$r.Manifest.Bytes; $state='Permanently removed'
                } finally { $ks.Dispose() }
            } catch { $detail=$_.Exception.Message; if ($intentWritten) { $state='Needs attention' } }
            [pscustomobject]@{Id=$id;Status=$state;Bytes=$bytes;Detail=$detail}
        }
    } finally { $lock.Dispose() }
}
