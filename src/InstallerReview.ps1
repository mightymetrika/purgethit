# Older installer review is separate from exact-duplicate cleanup.
function Get-InstallerIdentity {
    param([string]$Name)
    $family=''; $versionText=''
    switch -Regex ($Name) {
        '^R-(\d+\.\d+\.\d+)-win\.exe$' { $family='R'; $versionText=$Matches[1]; break }
        '^rtools(\d+)-(\d+)-(\d+)\.exe$' { $family='Rtools'; $versionText=($Matches[1]+'.'+$Matches[2]+'.'+$Matches[3]); break }
        '^RStudio-(\d{4}\.\d+\.\d+)-(\d+)\.exe$' { $family='RStudio'; $versionText=$Matches[1]+'.'+$Matches[2]; break }
        '^Git-(\d+\.\d+\.\d+(?:\.\d+)?)-64-bit\.exe$' { $family='Git'; $versionText=$Matches[1]; break }
    }
    if (-not $family) { return }
    try { [pscustomobject]@{Family=$family;Version=[version]$versionText} } catch { return }
}
function Assert-InstallerFile {
    param([string]$Path,$Context,[long]$Bytes,[long]$Ticks)
    $item=Assert-CleanupFile $Path $Context
    if (-not (Get-InstallerIdentity $item.Name) -or $item.Length -le 0 -or $item.Length -ne $Bytes -or $item.LastWriteTimeUtc.Ticks -ne $Ticks) { throw 'Installer metadata changed or unsupported' }
    if ((Get-Classification $item.Name $Context.Config).Category -ne 'Installer candidate') { throw 'Installer classification not approved' }
    return $item
}
function Get-OlderInstallerCandidates {
    param($Context,$Inventory,[ValidateRange(90,3650)][int]$MinimumAgeDays=365)
    $items=@(foreach ($f in @($Inventory.Files)) {
        if ($f.Root -ne $Context.Root -or (Split-Path -Parent $f.Path) -ne $Context.Root -or $f.Category -ne 'Installer candidate' -or $f.HashStatus -eq 'ChangedOrUnreadable') { continue }
        $identity=Get-InstallerIdentity (Split-Path -Leaf $f.Path)
        if (-not $identity) { continue }
        try {
            $null=Assert-InstallerFile $f.Path $Context $f.Bytes $f.ModifiedTicks
            [pscustomobject]@{File=$f;Family=$identity.Family;Version=$identity.Version}
        } catch { continue }
    })
    foreach ($group in @($items | Group-Object Family)) {
        $ordered=@($group.Group | Sort-Object Version -Descending)
        $keeper=$ordered[0]
        foreach ($old in $ordered) {
            if ($old.Version -ge $keeper.Version -or $old.File.AgeDays -lt $MinimumAgeDays) { continue }
            [pscustomobject]@{Level=2;Path=$old.File.Path;Keeper=$keeper.File.Path;Bytes=[long]$old.File.Bytes;ModifiedTicks=[long]$old.File.ModifiedTicks;KeeperBytes=[long]$keeper.File.Bytes;KeeperTicks=[long]$keeper.File.ModifiedTicks;Family=$old.Family;MinimumAgeDays=$MinimumAgeDays;Rule='reviewed-older-installer-v1';Reason='Older installer; review required, newer download retained';Sha256='';KeeperSha256=''}
        }
    }
}
function Get-InstallerReviewPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath,[Parameter(Mandatory)]$Inventory,[ValidateRange(90,3650)][int]$MinimumAgeDays=365)
    $ctx=Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    if (@($Inventory.Summary.Roots).Count -ne 1 -or $Inventory.Summary.Roots[0] -ne $ctx.Root -or -not $Inventory.Summary.HashEnabled) { throw 'Expected single-root hashed inventory' }
    $null=Read-CleanupPreferences $ctx
    foreach ($row in @(Get-OlderInstallerCandidates $ctx $Inventory $MinimumAgeDays)) {
        # A fresh content snapshot is made only when the user opens installer review.
        try {
            $source=Assert-InstallerFile $row.Path $ctx $row.Bytes $row.ModifiedTicks
            $keeper=Assert-InstallerFile $row.Keeper $ctx $row.KeeperBytes $row.KeeperTicks
            $ks=[IO.File]::Open($keeper.FullName,'Open','Read','Read')
            try {
                $ss=[IO.File]::Open($source.FullName,'Open','Read','Read')
                try {
                    $row.Sha256=Get-StreamSha256 $ss
                    $row.KeeperSha256=Get-StreamSha256 $ks
                    $null=Assert-InstallerFile $row.Path $ctx $row.Bytes $row.ModifiedTicks
                    $null=Assert-InstallerFile $row.Keeper $ctx $row.KeeperBytes $row.KeeperTicks
                } finally { $ss.Dispose() }
            } finally { $ks.Dispose() }
            $row
        } catch { Write-Warning ('Installer review candidate skipped: '+$_.Exception.Message) }
    }
}
function Assert-InstallerPair {
    param([string]$Source,[string]$Keeper,$Context)
    $a=Get-InstallerIdentity (Split-Path -Leaf $Source)
    $b=Get-InstallerIdentity (Split-Path -Leaf $Keeper)
    if (-not $a -or -not $b -or $a.Family -ne $b.Family -or $a.Version -ge $b.Version -or (Split-Path -Parent $Source) -ne $Context.Root -or (Split-Path -Parent $Keeper) -ne $Context.Root) { throw 'Expected older and newer installer of same family in scan root' }
}
function Invoke-ReviewedInstallerCleanup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath,[Parameter(Mandatory)][string]$Quarantine,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plan,[switch]$Approved)
    if (-not $Approved) { throw 'Explicit installer selection and batch approval required' }
    $ctx=Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    $null=Read-CleanupPreferences $ctx
    $q=Get-QuarantineRoot $ctx.Root $Quarantine
    Assert-OrdinaryAncestors (Join-Path $q '.lock') -AllowMissing
    $lock=[IO.File]::Open((Join-Path $q '.lock'),'OpenOrCreate','ReadWrite','None')
    try {
        $targets=@($Plan | ForEach-Object { ConvertTo-LocalPath $_.Path })
        foreach ($row in $Plan) {
            $id=''; $status='Skipped'; $detail=''
            try {
                if ($row.Level -ne 2 -or $row.Rule -ne 'reviewed-older-installer-v1' -or $row.MinimumAgeDays -lt 90 -or $row.MinimumAgeDays -gt 3650 -or $row.Sha256 -notmatch '^[a-f0-9]{64}$' -or $row.KeeperSha256 -notmatch '^[a-f0-9]{64}$') { throw 'Invalid installer review row' }
                $source=Assert-InstallerFile $row.Path $ctx $row.Bytes $row.ModifiedTicks
                $keeper=Assert-InstallerFile $row.Keeper $ctx $row.KeeperBytes $row.KeeperTicks
                Assert-InstallerPair $source.FullName $keeper.FullName $ctx
                if ($targets -contains $keeper.FullName) { throw 'Retained installer also selected for cleanup' }
                if ($source.LastWriteTimeUtc -gt [DateTime]::UtcNow.AddDays(-[int]$row.MinimumAgeDays)) { throw 'Installer is too recent' }
                $ks=[IO.File]::Open($keeper.FullName,'Open','Read','Read')
                try {
                    $ss=[IO.File]::Open($source.FullName,'Open','Read','Read')
                    try {
                        if ((Get-StreamSha256 $ks) -ne $row.KeeperSha256 -or (Get-StreamSha256 $ss) -ne $row.Sha256) { throw 'Installer content changed since review' }
                        $id=[guid]::NewGuid().ToString('N'); $dir=Join-Path $q $id
                        $null=[IO.Directory]::CreateDirectory($dir); Assert-OrdinaryAncestors $dir
                        $dest=Join-Path $dir 'payload'
                        Write-CleanupRecord (Join-Path $dir 'manifest.json') ([ordered]@{Version=1;Id=$id;Root=$ctx.Root;Original=$source.FullName;Keeper=$keeper.FullName;Sha256=$row.Sha256;KeeperSha256=$row.KeeperSha256;Bytes=$row.Bytes;Utc=[DateTime]::UtcNow.ToString('o');Rule=$row.Rule})
                    } finally { $ss.Dispose() }
                    $null=Assert-InstallerFile $row.Path $ctx $row.Bytes $row.ModifiedTicks
                    $null=Assert-InstallerFile $row.Keeper $ctx $row.KeeperBytes $row.KeeperTicks
                    [IO.File]::Move($source.FullName,$dest)
                    $status='Quarantined'
                    if ((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash -ne $row.Sha256) { $status='NeedsAttention'; $detail='Post-move hash differs; payload retained' }
                } finally { $ks.Dispose() }
            } catch { $detail=$_.Exception.Message; if ($id -and (Test-Path -LiteralPath (Join-Path (Join-Path $q $id) 'payload'))) { $status='NeedsAttention' } }
            [pscustomobject]@{Path=$row.Path;Id=$id;Status=$status;Detail=$detail}
        }
    } finally { $lock.Dispose() }
}
