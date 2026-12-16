# Unified recommendation policy. Advisory ranking is not execution authorization.
function Get-UnifiedDuplicateRule {
    param([string]$Name)
    if ($Name -match '\.pdf$' -and -not (Test-ReviewOnlyName $Name)) { return 'reviewed-numbered-pdf-v1' }
    if ($Name -match '\.html?$' -and -not (Test-ReviewOnlyName $Name)) { return 'reviewed-numbered-html-v1' }
    return ''
}
function Assert-UnifiedDuplicatePair {
    param($Source,$Keeper,$Context,[string]$Rule)
    if ($Source.LastWriteTimeUtc -gt [datetime]::UtcNow.AddDays(-90) -or (Test-RepositoryExportName $Source.Name) -or (Test-RepositoryExportName $Keeper.Name)) { throw 'Reviewed duplicate is too recent or private export' }
    if ((Get-UnifiedDuplicateRule $Keeper.Name) -ne $Rule -or (Get-CanonicalDownloadName $Source.Name) -ne $Keeper.Name) { throw 'Reviewed duplicate family mismatch' }
    Assert-DuplicateRuleContext $Source $Keeper $Context $Rule
}
function Get-UnifiedCleanupPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath,[Parameter(Mandatory)]$Inventory,[ValidateRange(90,3650)][int]$InstallerMinimumAgeDays=365,[AllowEmptyCollection()][object[]]$ArchiveRows=@())
    $ctx=Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    $index=@{}; foreach ($f in @($Inventory.Files)) { $index[[string]$f.Path]=$f }
    $rows=@(Get-SafestPlan -Root $Root -DefaultConfigPath $DefaultConfigPath -ConfigPath $ConfigPath -Inventory $Inventory -InstallerMinimumAgeDays $InstallerMinimumAgeDays)
    # Fold verified complete folders into one row, never count both a folder and its contents.
    # Do not use $Matches: PowerShell regex operators overwrite that automatic variable.
    $verifiedArchiveRows=@($ArchiveRows | Where-Object State -eq 'Content match')
    foreach ($r in $rows) {
        $covered=$false
        foreach ($a in $verifiedArchiveRows) { if ($r.Level -ne 5 -and (Test-InPath $r.Path $a.Folder)) { $covered=$true; break } }
        if ($covered) { continue }
        if (-not $r.Rule -and $r.Level -eq 2 -and $r.AgeDays -ge 90 -and $r.Keeper -and $r.Sha256 -match '^[a-f0-9]{64}$' -and $index.ContainsKey($r.Path) -and $index.ContainsKey($r.Keeper)) {
            $f=$index[$r.Path]; $k=$index[$r.Keeper]
            if ($f.HashStatus -eq 'Verified' -and $k.HashStatus -eq 'Verified' -and $f.Sha256 -eq $k.Sha256 -and $f.Bytes -eq $k.Bytes -and $f.Bytes -gt 0) {
                try {
                    $source=Assert-CleanupFile $r.Path $ctx; $keeper=Assert-CleanupFile $r.Keeper $ctx
                    $rule=Get-UnifiedDuplicateRule $keeper.Name
                    if ($rule -and $source.Length -eq $f.Bytes -and $keeper.Length -eq $k.Bytes -and $source.LastWriteTimeUtc.Ticks -eq $f.ModifiedTicks -and $keeper.LastWriteTimeUtc.Ticks -eq $k.ModifiedTicks) {
                        Assert-UnifiedDuplicatePair $source $keeper $ctx $rule
                        $r.Rule=$rule; $r.Reason='Verified numbered duplicate; retain matching original'; $r.Action='Recommended'
                    }
                } catch { Write-Verbose ('Duplicate remains advisory: '+$_.Exception.Message) }
            }
        }
        if ($r.Rule) { $r.Action='Recommended' }
        $r
    }
    foreach ($a in $ArchiveRows) {
        $folderRecommendation=Get-FolderCleanupRecommendation $a $ctx
        if ($null -ne $folderRecommendation) { $folderRecommendation; continue }
        # Nonmatches are visible as separate evidence, but carry zero bytes to avoid double counting.
        $level=3; [long]$bytes=0; $reason=$a.Reason
        if ($a.State -eq 'Content match') { $level=2; $bytes=$a.Bytes; $reason='Verified ZIP folder match; retain ZIP. Folder outside the current recoverable cleanup scope. '+$a.Reason }
        [pscustomobject]@{Level=$level;Path=$a.Folder;Keeper=$a.Archive;Bytes=$bytes;AgeDays=$null;Sha256='';Reason=$reason;Rule='';Action='Review only'}
    }
}
function Invoke-UnifiedCleanup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath,[Parameter(Mandatory)][string]$Quarantine,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plan,[switch]$Approved)
    if (-not $Approved) { throw 'Explicit batch approval required' }
    $ctx=Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    $null=Read-CleanupPreferences $ctx
    $targets=@{}; $accepted=@('numbered-installer-v1','numbered-public-export-v1','numbered-html-prefix-v1','numbered-pdf-prefix-v1','reviewed-numbered-pdf-v1','reviewed-numbered-html-v1','reviewed-older-installer-v1','verified-implementation-folder-v1')
    foreach ($row in $Plan) {
        if ($row.Rule -notin $accepted -or $row.Level -notin @(1,2)) { throw 'Batch contains a non-executable recommendation' }
        $p=ConvertTo-LocalPath $row.Path
        if ($targets.ContainsKey($p)) { throw 'Duplicate target in cleanup batch' }; $targets[$p]=$true
    }
    foreach ($row in $Plan) {
        $target=ConvertTo-LocalPath $row.Path; $keeper=ConvertTo-LocalPath $row.Keeper
        foreach ($path in $targets.Keys) {
            if (Test-InPath $keeper $path) { throw 'Batch would remove a retained copy' }
            if ($path -ne $target -and (Test-InPath $target $path)) { throw 'Overlapping cleanup targets' }
        }
    }
    $cfg=@{Root=$Root;DefaultConfigPath=$DefaultConfigPath;ConfigPath=$ConfigPath;Quarantine=$Quarantine}
    $duplicates=@($Plan | Where-Object { $_.Rule -notin @('reviewed-older-installer-v1','verified-implementation-folder-v1') })
    $installers=@($Plan | Where-Object Rule -eq 'reviewed-older-installer-v1')
    if ($duplicates.Count) { Invoke-SafestCleanup @cfg -Plan $duplicates -IncludeReviewedDuplicates -Approved }
    if ($installers.Count) { Invoke-ReviewedInstallerCleanup @cfg -Plan $installers -Approved }
    $folders=@($Plan | Where-Object Rule -eq 'verified-implementation-folder-v1')
    if ($folders.Count) { Invoke-VerifiedFolderCleanup @cfg -Plan $folders -Approved }
}
