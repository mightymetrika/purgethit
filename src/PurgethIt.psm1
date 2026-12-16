#requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function ConvertTo-LocalPath {
    param([Parameter(Mandatory)][string]$Path)
    # Require ordinary absolute Windows drive paths; no UNC/device/relative paths or ADS.
    if ($Path -notmatch '^[A-Za-z]:\\' -or $Path.Substring(2).Contains(':')) { throw "Expected absolute local drive path: $Path" }
    $full = [IO.Path]::GetFullPath($Path)
    $drive = New-Object System.IO.DriveInfo -ArgumentList ($full.Substring(0,3))
    if ($drive.DriveType -ne [IO.DriveType]::Fixed) { throw "Only fixed local drives are supported: $Path" }
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function Test-InPath {
    param([string]$Path, [string]$Parent)
    $prefix = $Parent.TrimEnd('\') + '\'
    return ($Path.Equals($Parent, [StringComparison]::OrdinalIgnoreCase) -or $Path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase))
}

function Test-UnsafeAttributes {
    param([IO.FileAttributes]$Attributes)
    # ReparsePoint, Offline, RecallOnOpen/EA, RecallOnDataAccess.
    return (([int64]$Attributes -band 0x441400) -ne 0)
}

function Assert-OrdinaryAncestors {
    param([string]$Path, [switch]$AllowMissing)
    # Walk from the drive toward the target so a known reparse ancestor is never traversed.
    $current = $Path.Substring(0,3)
    $parts = @($Path.Substring(3).Split('\') | Where-Object { $_ -ne '' })
    $paths = New-Object 'System.Collections.Generic.List[string]'
    $paths.Add($current)
    foreach ($part in $parts) { $current = [IO.Path]::Combine($current, $part); $paths.Add($current) }
    foreach ($candidate in $paths) {
        try { $item = Get-Item -LiteralPath $candidate -Force -ErrorAction Stop }
        catch [System.Management.Automation.ItemNotFoundException] { if ($AllowMissing) { return }; throw }
        if (Test-UnsafeAttributes $item.Attributes) { throw "Reparse/offline/recall path refused: $candidate" }
        if (-not $item.PSIsContainer -and $candidate -ne $Path) { throw "Non-directory ancestor: $candidate" }
    }
}

function Read-ConfigObject {
    param([string]$Path)
    $obj = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -eq $obj -or $obj -isnot [pscustomobject]) { throw "Config must be a JSON object: $Path" }
    $allowed = @('roots','excludedPaths','excludedDirectoryNames','excludedFilePatterns','classificationRules')
    foreach ($prop in $obj.PSObject.Properties) {
        if ($allowed -notcontains $prop.Name) { throw "Unknown config property: $($prop.Name)" }
        if ($prop.Value -isnot [array]) { throw "Config property must be an array: $($prop.Name)" }
    }
    return $obj
}

function Get-ConfigArray {
    param($Object, [string]$Name)
    if ($null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]) {
        foreach ($v in $Object.PSObject.Properties[$Name].Value) { ,$v }
    }
}

function Get-PurgethConfig {
    param([string]$DefaultConfigPath, [string]$ConfigPath)
    $base = Read-ConfigObject $DefaultConfigPath
    $local = $null
    if ($ConfigPath) { $local = Read-ConfigObject $ConfigPath }
    $out = [ordered]@{}
    foreach ($key in @('excludedPaths','excludedDirectoryNames','excludedFilePatterns')) {
        $values = @((Get-ConfigArray $base $key); (Get-ConfigArray $local $key))
        foreach ($v in $values) { if ($v -isnot [string] -or [string]::IsNullOrWhiteSpace($v)) { throw "Expected nonempty strings in $key" } }
        $out[$key] = $values
    }
    $roots = @(Get-ConfigArray $local 'roots')
    if ($roots.Count -eq 0) { $roots = @(Get-ConfigArray $base 'roots') }
    foreach ($v in $roots) { if ($v -isnot [string] -or [string]::IsNullOrWhiteSpace($v)) { throw 'Expected nonempty root strings' } }
    $out['roots'] = $roots
    $rules = @((Get-ConfigArray $local 'classificationRules'); (Get-ConfigArray $base 'classificationRules'))
    $ids = @{}
    foreach ($rule in $rules) {
        if ($rule -isnot [pscustomobject]) { throw 'Classification rules must be JSON objects' }
        foreach ($field in @('id','category','pattern')) {
            if ($null -eq $rule.PSObject.Properties[$field] -or $rule.$field -isnot [string] -or [string]::IsNullOrWhiteSpace($rule.$field)) { throw "Invalid classification rule field: $field" }
        }
        if ($ids.ContainsKey($rule.id)) { throw "Duplicate classification rule ID: $($rule.id)" }
        $ids[$rule.id] = $true
        # Explicit timeout bounds user-configured regular expressions.
        $null = [regex]::new($rule.pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase, [TimeSpan]::FromMilliseconds(250))
    }
    foreach ($pattern in $out['excludedFilePatterns']) { $null = [regex]::new($pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase, [TimeSpan]::FromMilliseconds(250)) }
    $out['classificationRules'] = $rules
    return [pscustomobject]$out
}

function Get-DefaultProtectedPaths {
    $paths = @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:APPDATA, $env:LOCALAPPDATA, $env:OneDrive, $env:OneDriveConsumer, $env:OneDriveCommercial)
    foreach ($p in $paths) { if ($p -and $p -match '^[A-Za-z]:\\') { [IO.Path]::GetFullPath($p).TrimEnd('\') } }
}

function Test-Pattern {
    param([string]$Name, [string]$Pattern)
    return [regex]::IsMatch($Name, $Pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase, [TimeSpan]::FromMilliseconds(250))
}

function Get-ProtectionReason {
    param($Item, $Config, [string[]]$ProtectedPaths)
    if (Test-UnsafeAttributes $Item.Attributes) { return 'Reparse/offline/recall attribute' }
    if (($Item.Attributes -band [IO.FileAttributes]::System) -ne 0) { return 'System attribute' }
    foreach ($p in $ProtectedPaths) { if (Test-InPath $Item.FullName $p) { return 'Protected path' } }
    if ($Item.PSIsContainer) {
        if ($Config.excludedDirectoryNames -contains $Item.Name) { return 'Protected directory name' }
    } else {
        foreach ($pattern in $Config.excludedFilePatterns) {
            try { if (Test-Pattern $Item.Name $pattern) { return 'Protected file pattern' } }
            catch { return 'Protection pattern could not be evaluated' }
        }
    }
    return $null
}

function Get-Classification {
    param([string]$RelativePath, $Config)
    $parts = $RelativePath.Split('\')
    foreach ($rule in $Config.classificationRules) {
        foreach ($part in $parts) {
            try { if (Test-Pattern $part $rule.pattern) { return [pscustomobject]@{ Category=$rule.category; RuleId=$rule.id } } }
            catch { return [pscustomobject]@{ Category='Unclassified'; RuleId='pattern-error' } }
        }
    }
    return [pscustomobject]@{ Category='Unclassified'; RuleId='none' }
}

function Add-Skip {
    param($List, [string]$Path, [string]$Reason)
    $List.Add([pscustomobject]@{ Path=$Path; Reason=$Reason })
}

function Get-VerifiedHash {
    param($Record, $Config, [string[]]$ProtectedPaths)
    try {
        Assert-OrdinaryAncestors $Record.Path
        $before = Get-Item -LiteralPath $Record.Path -Force
        if ($before.PSIsContainer -or (Get-ProtectionReason $before $Config $ProtectedPaths) -or $before.Length -ne $Record.Bytes -or $before.LastWriteTimeUtc.Ticks -ne $Record.ModifiedTicks) { throw 'File changed or became protected' }
        $stream = [IO.File]::Open($Record.Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        try {
            if ($stream.Length -ne $Record.Bytes) { throw 'File length changed' }
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $hash = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','').ToLowerInvariant() }
            finally { $sha.Dispose() }
        } finally { $stream.Dispose() }
        Assert-OrdinaryAncestors $Record.Path
        $after = Get-Item -LiteralPath $Record.Path -Force
        if ($after.PSIsContainer -or (Get-ProtectionReason $after $Config $ProtectedPaths) -or $after.Length -ne $Record.Bytes -or $after.LastWriteTimeUtc.Ticks -ne $Record.ModifiedTicks) { throw 'File changed during hash' }
        $Record.Sha256 = $hash
        $Record.HashStatus = 'Verified'
    } catch { $Record.HashStatus = 'ChangedOrUnreadable' }
}

function Get-ByteSum {
    param([object[]]$Items)
    [long]$total = 0
    foreach ($item in $Items) { $total += [long]$item.Bytes }
    return $total
}

function Invoke-PurgethItScan {
    [CmdletBinding()]
    param([string[]]$Root, [Parameter(Mandatory)][string]$DefaultConfigPath, [string]$ConfigPath, [Parameter(Mandatory)][string]$ReportDirectory, [switch]$NoHash)
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw 'Purgeth It supports Windows only.' }
    $started = [DateTime]::UtcNow
    $config = Get-PurgethConfig $DefaultConfigPath $ConfigPath
    $protected = @((Get-DefaultProtectedPaths); $(foreach ($p in $config.excludedPaths) { ConvertTo-LocalPath $p }))
    if (-not $Root) { $Root = @($config.roots) }
    if (-not $Root) { $Root = @(Join-Path $HOME 'Downloads') }
    $roots = New-Object 'System.Collections.Generic.List[string]'
    foreach ($r in $Root) {
        $p = ConvertTo-LocalPath $r
        if ($p.Length -eq 3 -or $p.Equals([IO.Path]::GetFullPath($HOME).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { throw 'Choose a narrower scan root than a drive or user profile.' }
        foreach ($q in $protected) { if (Test-InPath $p $q) { throw "Protected scan root: $p" } }
        foreach ($part in $p.Substring(3).Split('\')) { if ($config.excludedDirectoryNames -contains $part) { throw "Protected scan root component: $part" } }
        foreach ($q in $roots) { if ((Test-InPath $p $q) -or (Test-InPath $q $p)) { throw "Overlapping scan roots: $p and $q" } }
        Assert-OrdinaryAncestors $p
        $item = Get-Item -LiteralPath $p -Force
        if (-not $item.PSIsContainer -or (Get-ProtectionReason $item $config $protected)) { throw "Not an eligible directory: $p" }
        $roots.Add($p)
    }
    $reportRoot = ConvertTo-LocalPath $ReportDirectory
    if ($reportRoot.Length -eq 3) { throw 'Choose a dedicated report directory.' }
    foreach ($q in $protected) { if (Test-InPath $reportRoot $q) { throw 'Report directory is protected.' } }
    foreach ($p in $roots) { if (Test-InPath $reportRoot $p) { throw 'Report directory must be outside scan roots.' } }
    Assert-OrdinaryAncestors $reportRoot -AllowMissing
    $records = New-Object 'System.Collections.Generic.List[object]'
    $skips = New-Object 'System.Collections.Generic.List[object]'
    foreach ($r in $roots) {
        $stack = New-Object 'System.Collections.Generic.Stack[string]'
        $stack.Push($r)
        while ($stack.Count -gt 0) {
            $dir = $stack.Pop()
            try {
                Assert-OrdinaryAncestors $dir
                $dirItem = Get-Item -LiteralPath $dir -Force
                $reason = Get-ProtectionReason $dirItem $config $protected
                if ($reason -or -not $dirItem.PSIsContainer) { Add-Skip $skips $dir 'Directory changed or protected'; continue }
                $children = @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)
            } catch { Add-Skip $skips $dir 'Directory inaccessible or changed'; continue }
            foreach ($child in $children) {
                $reason = Get-ProtectionReason $child $config $protected
                if ($reason) { Add-Skip $skips $child.FullName $reason; continue }
                if ($child.PSIsContainer) { $stack.Push($child.FullName); continue }
                $relative = $child.FullName.Substring($r.Length).TrimStart('\')
                $parts = $relative.Split('\')
                $top = if ($parts.Count -gt 1) { $parts[0] } else { '(root files)' }
                try {
                    $class = Get-Classification $relative $config
                    $records.Add([pscustomobject]@{
                        Root=$r; Path=$child.FullName; RelativePath=$relative; TopLevel=$top; Bytes=[long]$child.Length
                        ModifiedUtc=$child.LastWriteTimeUtc.ToString('o'); ModifiedTicks=$child.LastWriteTimeUtc.Ticks
                        AgeDays=[math]::Floor(($started - $child.LastWriteTimeUtc).TotalDays)
                        Category=$class.Category; RuleId=$class.RuleId; Sha256=''; HashStatus='NotCandidate'; DuplicateGroup=''
                    })
                } catch { Add-Skip $skips $child.FullName 'File metadata inaccessible or changed' }
            }
        }
    }
    $files = @($records.ToArray())
    $duplicates = New-Object 'System.Collections.Generic.List[object]'
    if ($NoHash) { foreach ($file in $files) { $file.HashStatus = 'Disabled' } }
    else {
        # Hash only nonempty files that share the same recorded length.
        foreach ($group in @($files | Where-Object { $_.Bytes -gt 0 } | Group-Object Bytes | Where-Object { $_.Count -gt 1 })) {
            foreach ($file in $group.Group) { Get-VerifiedHash $file $config $protected }
        }
        foreach ($group in @($files | Where-Object { $_.HashStatus -eq 'Verified' } | Group-Object Sha256 | Where-Object { $_.Count -gt 1 })) {
            $members = @($group.Group | Sort-Object Path)
            $id = $group.Name
            foreach ($file in $members) { $file.DuplicateGroup = $id }
            $duplicates.Add([pscustomobject]@{ GroupId=$id; MemberCount=$members.Count; BytesPerFile=$members[0].Bytes; NominalDuplicateBytes=([long]$members[0].Bytes * ($members.Count - 1)); Paths=@($members | ForEach-Object { $_.Path }) })
        }
    }
    $categories = @(foreach ($group in @($files | Group-Object Category)) { [pscustomobject]@{ Category=$group.Name; Count=$group.Count; Bytes=(Get-ByteSum @($group.Group)) } })
    $folders = @(foreach ($r in $roots) { foreach ($group in @($files | Where-Object { $_.Root -eq $r } | Group-Object TopLevel)) { [pscustomobject]@{ Root=$r; Folder=$group.Name; Count=$group.Count; Bytes=(Get-ByteSum @($group.Group)) } } })
    $dups = @($duplicates.ToArray())
    [long]$nominal = 0
    foreach ($d in $dups) { $nominal += $d.NominalDuplicateBytes }
    $summary = [pscustomobject]@{
        Version='0.2.0'; StartedUtc=$started.ToString('o'); FinishedUtc=[DateTime]::UtcNow.ToString('o'); Roots=@($roots.ToArray())
        FileCount=$files.Count; LogicalBytes=(Get-ByteSum $files); SkippedCount=$skips.Count
        HashEnabled=(-not $NoHash); HashVerifiedCount=@($files | Where-Object HashStatus -eq 'Verified').Count
        HashFailedCount=@($files | Where-Object HashStatus -eq 'ChangedOrUnreadable').Count
        DuplicateGroups=$dups.Count; NominalDuplicateBytes=$nominal
        ClassificationIsHeuristic=$true; CleanupAuthorized=$false
    }
    $data = [pscustomobject]@{ Summary=$summary; Categories=@($categories | Sort-Object Bytes -Descending); Folders=@($folders | Sort-Object Bytes -Descending); Duplicates=$dups; Files=$files; Skipped=@($skips.ToArray()) }
    $reportPath = Write-PurgethReports $data $reportRoot
    return [pscustomobject]@{ Summary=$summary; ReportPath=$reportPath }
}

. (Join-Path $PSScriptRoot 'Reporting.ps1')
. (Join-Path $PSScriptRoot 'Cleanup.ps1')
. (Join-Path $PSScriptRoot 'InstallerReview.ps1')
. (Join-Path $PSScriptRoot 'ArchiveReview.ps1')
. (Join-Path $PSScriptRoot 'RiskReview.ps1')
. (Join-Path $PSScriptRoot 'FolderCleanup.ps1')
. (Join-Path $PSScriptRoot 'UnifiedCleanup.ps1')
. (Join-Path $PSScriptRoot 'StorageReclamation.ps1')
. (Join-Path $PSScriptRoot 'ReportHousekeeping.ps1')
Export-ModuleMember -Function Invoke-PurgethItScan, Get-SafestPlan, Invoke-SafestCleanup, Get-CleanupHistory, Restore-CleanupFile, Get-CleanupPreferences, Set-CleanupPreferences, Get-InstallerReviewPlan, Invoke-ReviewedInstallerCleanup, Get-ArchiveFolderReview, Get-UnifiedCleanupPlan, Invoke-UnifiedCleanup, Invoke-QuarantineReclamation, Complete-DashboardReport
