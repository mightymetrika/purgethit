# Loaded into the inventory module; shares its path and protection checks.
function Get-CleanupContext {
    param([string]$Root,[string]$DefaultConfigPath,[string]$ConfigPath)
    $r = ConvertTo-LocalPath $Root
    Assert-OrdinaryAncestors $r
    $cfg = Get-PurgethConfig $DefaultConfigPath $ConfigPath
    $protected = @((Get-DefaultProtectedPaths); $(foreach ($p in $cfg.excludedPaths) { ConvertTo-LocalPath $p }))
    if ($r.Length -eq 3 -or $r -eq $HOME -or -not (Get-Item -LiteralPath $r).PSIsContainer) { throw 'Invalid cleanup root' }
    foreach ($p in $protected) { if (Test-InPath $r $p) { throw 'Protected cleanup root' } }
    foreach ($part in $r.Substring(3).Split('\')) { if ($cfg.excludedDirectoryNames -contains $part) { throw 'Protected root component' } }
    # Only ordinary Downloads root or a synthetic test fixture; no arbitrary repo roots.
    $downloads = ConvertTo-LocalPath (Join-Path $HOME 'Downloads')
    $tests = ConvertTo-LocalPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'tests')
    if ($r -ne $downloads -and ($r -notmatch '\\\.fixture-[0-9a-f]{32}\\input$' -or -not (Test-InPath $r $tests))) { throw 'Cleanup is restricted to Downloads and synthetic test fixtures' }
    [pscustomobject]@{Root=$r;Config=$cfg;Protected=$protected}
}
function Get-CanonicalDownloadName {
    param([string]$Name)
    if ($Name -match '^(.+?) ?\([1-9][0-9]*\)(\.[^.]+)$') {
        $base = $Matches[1]; $ext = $Matches[2]
        if ($base -notmatch '\(\d+\)$') { return ($base + $ext) }
    }
}
function Test-SafestFamily {
    param([string]$Name)
    # Narrow initial policy: well-known downloaded installer filename families only.
    return ($Name -match '^(?:R-\d+\.\d+\.\d+-win\.exe|rtools\d+-\d+-\d+\.exe|RStudio-\d{4}\.\d+\.\d+-\d+\.exe|Git-\d+\.\d+\.\d+(?:\.\d+)?-64-bit\.exe)$')
}
# Preferences are explicit, scoped opt-ins. No inference from filenames or repeated actions.
function Get-CleanupPreferencePath {
    param($Context)
    $repo=Split-Path -Parent $PSScriptRoot
    if ($Context.Root -eq (Join-Path $HOME 'Downloads')) { return (Join-Path $repo '.purgethit\preferences.json') }
    return (Join-Path (Split-Path -Parent $Context.Root) 'preferences.json')
}
function ConvertTo-CleanupPreferences {
    param($Data)
    if ($Data -isnot [pscustomobject] -or @($Data.PSObject.Properties).Count -ne 4) { throw 'Invalid cleanup preferences object' }
    foreach ($key in @('Version','RepositoryOwners','HtmlPrefixes','PdfPrefixes')) { if (-not $Data.PSObject.Properties[$key]) { throw "Missing preference: $key" } }
    if ($Data.Version -ne 1) { throw 'Unsupported cleanup preference version' }
    $output=[ordered]@{Version=1}
    foreach ($key in @('RepositoryOwners','HtmlPrefixes','PdfPrefixes')) {
        $values=$Data.$key
        if ($values -isnot [array] -or $values.Count -gt 100) { throw "Expected bounded array: $key" }
        $unique=New-Object 'System.Collections.Generic.List[string]'
        foreach ($value in $values) {
            if ($value -isnot [string]) { throw "Expected string: $key" }
            if ($key -eq 'RepositoryOwners') {
                if ($value -notmatch '^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,37}[a-zA-Z0-9])?$' -or $value.Contains('--')) { throw 'Invalid repository owner' }
            } elseif ($value -notmatch '^[a-zA-Z0-9][a-zA-Z0-9 ._-]{2,78}[a-zA-Z0-9._-]$') { throw 'Prefix must be 4-80 literal letters, numbers, spaces, dots, underscores or hyphens' }
            if ($unique -notcontains $value) { $unique.Add($value) }
        }
        $output[$key]=@($unique.ToArray())
    }
    return [pscustomobject]$output
}
function Read-CleanupPreferences {
    param($Context)
    $path=Get-CleanupPreferencePath $Context
    Assert-OrdinaryAncestors $path -AllowMissing
    if (-not (Test-Path -LiteralPath $path)) { return [pscustomobject]@{Version=1;RepositoryOwners=@();HtmlPrefixes=@();PdfPrefixes=@()} }
    $item=Get-Item -LiteralPath $path -Force
    if ($item.PSIsContainer -or $item.Length -gt 65536 -or ($item.PSObject.Properties['LinkType'] -and $item.LinkType)) { throw 'Unsupported cleanup preferences file' }
    return (ConvertTo-CleanupPreferences (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json))
}
function Get-CleanupPreferences {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath)
    return (Read-CleanupPreferences (Get-CleanupContext $Root $DefaultConfigPath $ConfigPath))
}
function Set-CleanupPreferences {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath,[string[]]$RepositoryOwners=@(),[string[]]$HtmlPrefixes=@(),[string[]]$PdfPrefixes=@(),[switch]$Approved)
    if (-not $Approved) { throw 'Explicit preference approval required' }
    $ctx=Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    $new=ConvertTo-CleanupPreferences ([pscustomobject]@{Version=1;RepositoryOwners=@($RepositoryOwners);HtmlPrefixes=@($HtmlPrefixes);PdfPrefixes=@($PdfPrefixes)})
    $path=Get-CleanupPreferencePath $ctx
    $null=Read-CleanupPreferences $ctx # refuse to overwrite corrupt or unsupported preferences
    $dir=Split-Path -Parent $path
    Assert-OrdinaryAncestors $dir -AllowMissing
    $null=[IO.Directory]::CreateDirectory($dir)
    Assert-OrdinaryAncestors $dir
    $temp=Join-Path $dir ('preferences-'+[guid]::NewGuid().ToString('N')+'.tmp')
    Write-CleanupRecord $temp $new
    Assert-OrdinaryAncestors $path -AllowMissing
    if (Test-Path -LiteralPath $path) { [IO.File]::Replace($temp,$path,[NullString]::Value) } else { [IO.File]::Move($temp,$path) }
    return $new
}
function Test-ReviewOnlyName {
    param([string]$Name)
    # Naming safeguards are supplemental; unknown sensitive contents cannot be detected by name.
    return ($Name -match '(?:audit|acceptance|closeout|manifest|receipt|unblind|credential|secret|password|private[_-]?key|token|consent|patient|student|roster|statement|invoice|contract|backup)')
}
function Test-RuleName {
    param([string]$Rule,[string]$Name)
    if ($Rule -eq 'numbered-installer-v1') { return (Test-SafestFamily $Name) }
    if (Test-ReviewOnlyName $Name) { return $false }
    switch ($Rule) {
        'numbered-public-export-v1' { return ($Name -match '^[a-zA-Z0-9][a-zA-Z0-9-]*-.+-[0-9a-f]{7,40}\.txt$') }
        'numbered-html-prefix-v1' { return ($Name -match '\.html?$') }
        'numbered-pdf-prefix-v1' { return ($Name -match '\.pdf$') }
        'reviewed-numbered-pdf-v1' { return ($Name -match '\.pdf$') }
        'reviewed-numbered-html-v1' { return ($Name -match '\.html?$') }
        default { return $false }
    }
}
function Get-ApprovedDuplicateRule {
    param([string]$Name,$Preferences)
    if (Test-SafestFamily $Name) { return 'numbered-installer-v1' }
    if (Test-ReviewOnlyName $Name) { return '' }
    foreach ($owner in $Preferences.RepositoryOwners) {
        if ($Name -match ('^'+[regex]::Escape($owner)+'-.+-[0-9a-f]{7,40}\.txt$')) { return 'numbered-public-export-v1' }
    }
    if (Test-RuleName 'numbered-html-prefix-v1' $Name) {
        foreach ($prefix in $Preferences.HtmlPrefixes) { if ($Name.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { return 'numbered-html-prefix-v1' } }
    }
    if (Test-RuleName 'numbered-pdf-prefix-v1' $Name) {
        foreach ($prefix in $Preferences.PdfPrefixes) { if ($Name.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { return 'numbered-pdf-prefix-v1' } }
    }
    return ''
}
function Assert-DuplicateRuleContext {
    param($Source,$Keeper,$Context,[string]$Rule)
    if ($Rule -eq 'numbered-installer-v1') { return }
    foreach ($item in @($Source,$Keeper)) {
        if (Test-ReviewOnlyName $item.Name) { throw 'Review-only filename' }
        $class=Get-Classification $item.Name $Context.Config
        if ($class.Category -in @('Workflow acceptance evidence','Workflow implementation artifact') -or $class.RuleId -eq 'pattern-error') { throw 'Workflow evidence or implementation requires review' }
        if ($Rule -in @('numbered-html-prefix-v1','reviewed-numbered-html-v1')) {
            $stem=[IO.Path]::GetFileNameWithoutExtension($item.Name)
            foreach ($suffix in @('_files','.files','-files')) {
                if (Test-Path -LiteralPath (Join-Path $Context.Root ($stem+$suffix))) { throw 'Possible HTML companion files; review required' }
            }
        }
    }
}

function Get-SafestPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath,[Parameter(Mandatory)]$Inventory,[ValidateRange(90,3650)][int]$InstallerMinimumAgeDays=365)
    $ctx = Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    if (@($Inventory.Summary.Roots).Count -ne 1 -or $Inventory.Summary.Roots[0] -ne $ctx.Root -or -not $Inventory.Summary.HashEnabled) { throw 'Expected single-root hashed inventory' }
    $prefs = Read-CleanupPreferences $ctx
    $files = @($Inventory.Files)
    $installerIndex=@{}
    foreach ($candidate in @(Get-OlderInstallerCandidates $ctx $Inventory $InstallerMinimumAgeDays)) { $installerIndex[$candidate.Path]=$candidate }
    $index = @{}
    foreach ($f in $files) { $index[[string]$f.Path] = $f }
    $versions=Get-RiskReviewIndex $ctx $files
    foreach ($f in $files) {
        $level = 4; $reason = 'Unique, uncertain or retained file'; $keeper = ''; $rule = ''
        if ($f.HashStatus -eq 'Verified' -and $f.DuplicateGroup) { $level=3; $reason='Matching content; placement or retention needs review' }
        elseif ($f.Category -eq 'Installer candidate') { $level=3; $reason='Installer; replacement and retention not verified' }
        if ($f.Root -eq $ctx.Root -and (Split-Path -Parent $f.Path) -eq $ctx.Root -and $f.HashStatus -eq 'Verified' -and $f.DuplicateGroup -and $f.AgeDays -ge 7) {
            $name = Get-CanonicalDownloadName (Split-Path -Leaf $f.Path)
            $approvedRule = if ($name) { Get-ApprovedDuplicateRule $name $prefs } else { '' }
            if ($approvedRule) {
                $p = Join-Path $ctx.Root $name
                if ($index.ContainsKey($p)) {
                    $k = $index[$p]
                    if ($k.HashStatus -eq 'Verified' -and $k.Sha256 -eq $f.Sha256 -and $k.Bytes -eq $f.Bytes -and $k.AgeDays -ge 7) {
                        try {
                            $sourceItem=Assert-CleanupFile $f.Path $ctx; $keeperItem=Assert-CleanupFile $p $ctx
                            Assert-DuplicateRuleContext $sourceItem $keeperItem $ctx $approvedRule
                            $level=1; $reason='Verified numbered copy; '+$approvedRule; $keeper=$p; $rule=$approvedRule
                        } catch { $reason='Matching copy requires review: ' + $_.Exception.Message }
                    }
                }
            }
        }
        if ($level -ne 1 -and $installerIndex.ContainsKey([string]$f.Path)) {
            $candidate=$installerIndex[[string]$f.Path]
            $level=2; $reason=$candidate.Reason; $keeper=$candidate.Keeper; $rule=$candidate.Rule
        }
        if ($level -gt 2) {
            $advice=Get-AdvisoryRisk $f $ctx $prefs $index $versions $level $reason
            $level=$advice.Level; $reason=$advice.Reason; $keeper=$advice.Keeper
        }
        $action=if ($level -eq 1) { 'Safest batch' } elseif ($rule -eq 'reviewed-older-installer-v1') { 'Selectable review' } else { 'Review only' }
        [pscustomobject]@{Level=$level;Path=$f.Path;Keeper=$keeper;Bytes=[long]$f.Bytes;AgeDays=$f.AgeDays;Sha256=$f.Sha256;Reason=$reason;Rule=$rule;Action=$action}
    }
    foreach ($s in @($Inventory.Skipped)) { [pscustomobject]@{Level=5;Path=$s.Path;Keeper='';Bytes=0;AgeDays=$null;Sha256='';Reason=$s.Reason;Rule='';Action='Protected'} }
}
function Assert-CleanupFile {
    param([string]$Path,$Context)
    $p = ConvertTo-LocalPath $Path
    if ((Split-Path -Parent $p) -ne $Context.Root) { throw 'Only top-level files are eligible' }
    Assert-OrdinaryAncestors $p
    $item = Get-Item -LiteralPath $p -Force
    if ($item.PSIsContainer -or (Get-ProtectionReason $item $Context.Config $Context.Protected) -or ($item.Attributes -band ([IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Encrypted))) { throw 'Protected or unsupported file' }
    if ($item.LastWriteTimeUtc -gt [DateTime]::UtcNow.AddDays(-7)) { throw 'File modified recently' }
    # Refuse unknown alternate streams; ordinary download zone metadata stays with the file.
    if ($item.PSObject.Properties['LinkType'] -and $item.LinkType) { throw 'Linked file refused' }
    $streams = @(Get-Item -LiteralPath $p -Stream * -ErrorAction Stop)
    if (@($streams | Where-Object { $_.Stream -notin @(':$DATA','Zone.Identifier') }).Count) { throw 'Additional alternate streams present' }
    return $item
}
function Get-StreamSha256 {
    param([IO.Stream]$Stream)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Stream)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function Get-QuarantineRoot {
    param([string]$Root,[string]$Quarantine)
    $q = ConvertTo-LocalPath $Quarantine
    if ($q.Substring(0,3) -ne $Root.Substring(0,3) -or (Test-InPath $q $Root) -or (Test-InPath $Root $q)) { throw 'Quarantine must be disjoint and on the same local drive' }
    $repo = Split-Path -Parent $PSScriptRoot
    $expected = if ($Root -eq (Join-Path $HOME 'Downloads')) { Join-Path $repo '.purgethit\quarantine' } else { Join-Path (Split-Path -Parent $Root) 'quarantine' }
    if ($q -ne $expected) { throw 'Unexpected quarantine path' }
    Assert-OrdinaryAncestors $q -AllowMissing
    $null = [IO.Directory]::CreateDirectory($q)
    Assert-OrdinaryAncestors $q
    return $q
}
function Write-CleanupRecord {
    param([string]$Path,$Data)
    # Create once, flush before returning. Journal state is inferred from the two paths.
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Data | ConvertTo-Json -Depth 5))
    $stream = [IO.File]::Open($Path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
}
function Invoke-SafestCleanup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$DefaultConfigPath,[string]$ConfigPath,[Parameter(Mandatory)][string]$Quarantine,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plan,[switch]$Approved,[switch]$IncludeReviewedDuplicates)
    if (-not $Approved) { throw 'Explicit batch approval required' }
    $ctx = Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    $q = Get-QuarantineRoot $ctx.Root $Quarantine
    Assert-OrdinaryAncestors (Join-Path $q '.lock') -AllowMissing
    $lock = [IO.File]::Open((Join-Path $q '.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try {
        foreach ($row in @($Plan | Where-Object { $_.Level -eq 1 -or ($IncludeReviewedDuplicates -and $_.Level -eq 2 -and $_.Rule -in @('reviewed-numbered-pdf-v1','reviewed-numbered-html-v1')) })) {
            $id=''; $status='Skipped'; $detail=''
            try {
                $source = Assert-CleanupFile $row.Path $ctx
                $name = Get-CanonicalDownloadName $source.Name
                $prefs=Read-CleanupPreferences $ctx
                $reviewed=($IncludeReviewedDuplicates -and $row.Level -eq 2 -and $row.Rule -in @('reviewed-numbered-pdf-v1','reviewed-numbered-html-v1'))
                $rule=if ($reviewed -and $name) { Get-UnifiedDuplicateRule $name } elseif ($name) { Get-ApprovedDuplicateRule $name $prefs } else { '' }
                if (-not $rule -or $row.Rule -ne $rule) { throw 'Filename family not approved or preference changed' }
                $keeperPath = Join-Path $ctx.Root $name
                if ($keeperPath -ne $row.Keeper) { throw 'Keeper mismatch' }
                $keeper = Assert-CleanupFile $keeperPath $ctx
                if ($reviewed) { Assert-UnifiedDuplicatePair $source $keeper $ctx $rule } else { Assert-DuplicateRuleContext $source $keeper $ctx $rule }
                if ($source.Length -ne $row.Bytes -or $keeper.Length -ne $row.Bytes -or $row.Bytes -le 0) { throw 'Length changed' }
                $ks = [IO.File]::Open($keeper.FullName,'Open','Read','Read')
                try {
                    $ss = [IO.File]::Open($source.FullName,'Open','Read','Read')
                    try {
                        if ((Get-StreamSha256 $ks) -ne $row.Sha256 -or (Get-StreamSha256 $ss) -ne $row.Sha256) { throw 'Content changed' }
                        $id=[guid]::NewGuid().ToString('N'); $dir=Join-Path $q $id
                        $null=[IO.Directory]::CreateDirectory($dir)
                        Assert-OrdinaryAncestors $dir
                        $dest=Join-Path $dir 'payload'
                        Write-CleanupRecord (Join-Path $dir 'manifest.json') ([ordered]@{Version=1;Id=$id;Root=$ctx.Root;Original=$source.FullName;Keeper=$keeper.FullName;Sha256=$row.Sha256;Bytes=$row.Bytes;Utc=[DateTime]::UtcNow.ToString('o');Rule=$rule})
                    } finally { $ss.Dispose() }
                    $current = Assert-CleanupFile $source.FullName $ctx
                    if ($current.Length -ne $source.Length -or $current.LastWriteTimeUtc -ne $source.LastWriteTimeUtc) { throw 'Source changed before move' }
                    $currentPrefs=Read-CleanupPreferences $ctx
                    if ($reviewed) { Assert-UnifiedDuplicatePair $current $keeper $ctx $rule } else {
                        if ((Get-ApprovedDuplicateRule $name $currentPrefs) -ne $rule) { throw 'Preference changed before move' }
                        Assert-DuplicateRuleContext $current $keeper $ctx $rule
                    }
                    [IO.File]::Move($source.FullName,$dest)
                    $status='Quarantined'
                    if ((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash -ne $row.Sha256) { $status='NeedsAttention'; $detail='Post-move hash differs; payload retained' }
                } finally { $ks.Dispose() }
            } catch { $detail=$_.Exception.Message; if ($id -and (Test-Path -LiteralPath (Join-Path (Join-Path $q $id) 'payload'))) { $status='NeedsAttention' } }
            [pscustomobject]@{Path=$row.Path;Id=$id;Status=$status;Detail=$detail}
        }
    } finally { $lock.Dispose() }
}
function Get-CleanupHistory {
    param([string]$Root,[string]$Quarantine)
    $q = Get-QuarantineRoot (ConvertTo-LocalPath $Root) $Quarantine
    foreach ($d in @(Get-ChildItem -LiteralPath $q -Directory | Where-Object Name -match '^[0-9a-f]{32}$')) {
        try {
            Assert-OrdinaryAncestors $d.FullName
            $mPath=Join-Path $d.FullName 'manifest.json'; Assert-OrdinaryAncestors $mPath
            $m=Get-Content -LiteralPath $mPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($m.Id -ne $d.Name -or $m.Root -ne $Root) { continue }
            $present=Test-Path -LiteralPath (Join-Path $d.FullName 'payload')
            $removed=Test-Path -LiteralPath (Join-Path $d.FullName 'removed.json') -PathType Leaf
            $intent=Test-Path -LiteralPath (Join-Path $d.FullName 'removal-intent.json') -PathType Leaf
            $restored=Test-Path -LiteralPath (Join-Path $d.FullName 'restored.json') -PathType Leaf
            $folder=($m.Version -eq 2 -and $m.Rule -eq 'verified-implementation-folder-v1')
            $payloadPath=Join-Path $d.FullName 'payload'
            $state=if ($folder -and $present -and -not $restored -and -not $intent -and -not $removed -and (Test-Path -LiteralPath $payloadPath -PathType Container)) { if (Test-Path -LiteralPath (Join-Path $d.FullName 'folder-verified.json') -PathType Leaf) { 'In quarantine' } else { 'Folder needs attention' } } elseif ($removed -and $intent -and -not $present -and -not $restored) { 'Permanently removed' } elseif ($intent -or $removed) { 'Removal interrupted / inspect' } elseif ($present -and -not $restored -and (Test-Path -LiteralPath (Join-Path $d.FullName 'payload') -PathType Leaf)) { 'In quarantine' } elseif ($restored -and -not $present) { 'Restored' } else { 'No payload / inspect' }
            [pscustomobject]@{Id=$m.Id;Original=$m.Original;Bytes=$m.Bytes;State=$state;Utc=$m.Utc;Rule=$m.Rule}
        } catch { Write-Warning "Unreadable quarantine record: $($d.Name)" }
    }
}
function Restore-CleanupFile {
    [CmdletBinding()]
    param([string]$Root,[string]$DefaultConfigPath,[string]$ConfigPath,[string]$Quarantine,[string]$Id,[switch]$Approved)
    if (-not $Approved -or $Id -notmatch '^[0-9a-f]{32}$') { throw 'Explicit restoration approval and valid ID required' }
    $ctx=Get-CleanupContext $Root $DefaultConfigPath $ConfigPath
    $q=Get-QuarantineRoot $ctx.Root $Quarantine
    Assert-OrdinaryAncestors (Join-Path $q '.lock') -AllowMissing
    $lock=[IO.File]::Open((Join-Path $q '.lock'),'OpenOrCreate','ReadWrite','None')
    try {
        $dir=Join-Path $q $Id; Assert-OrdinaryAncestors $dir
        foreach ($marker in @('removal-intent.json','removed.json')) { if (Test-Path -LiteralPath (Join-Path $dir $marker)) { throw 'Permanent removal record exists; inspect before restoration' } }
        $mp=Join-Path $dir 'manifest.json'; Assert-OrdinaryAncestors $mp
        $m=Get-Content -LiteralPath $mp -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($m.Version -eq 2) { return (Restore-VerifiedFolderRecord $m $dir $Id $ctx) }
        if ($m.Version -ne 1) { throw 'Unsupported recovery manifest version' }
        $original=ConvertTo-LocalPath $m.Original
        if ($m.Id -ne $Id -or $m.Root -ne $ctx.Root -or (Split-Path -Parent $original) -ne $ctx.Root) { throw 'Invalid recovery manifest' }
        if ($m.Rule -eq 'reviewed-older-installer-v1') {
            $retained=ConvertTo-LocalPath $m.Keeper
            Assert-InstallerPair $original $retained $ctx
        } else {
            $name=Get-CanonicalDownloadName (Split-Path -Leaf $original)
            if (-not $name -or -not (Test-RuleName ([string]$m.Rule) $name) -or (Join-Path $ctx.Root $name) -ne $m.Keeper) { throw 'Invalid original name or recorded keeper' }
        }
        if (Test-Path -LiteralPath $original) { throw 'Original path occupied; never overwrite' }
        foreach ($p in $ctx.Protected) { if (Test-InPath $original $p) { throw 'Original path protected' } }
        foreach ($pattern in $ctx.Config.excludedFilePatterns) { if (Test-Pattern (Split-Path -Leaf $original) $pattern) { throw 'Original name protected' } }
        $payload=Join-Path $dir 'payload'; Assert-OrdinaryAncestors $payload
        $file=Get-Item -LiteralPath $payload -Force
        if ($file.PSIsContainer -or $file.Length -ne $m.Bytes -or (Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash -ne $m.Sha256) { throw 'Payload integrity failure' }
        [IO.File]::Move($payload,$original)
        Write-CleanupRecord (Join-Path $dir 'restored.json') ([ordered]@{Utc=[DateTime]::UtcNow.ToString('o');Id=$Id})
        return $original
    } finally { $lock.Dispose() }
}
