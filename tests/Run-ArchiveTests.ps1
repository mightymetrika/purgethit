#requires -Version 5.1
$ErrorActionPreference='Stop'; Set-StrictMode -Version Latest
$repo=Split-Path -Parent $PSScriptRoot
$module=Import-Module (Join-Path $repo 'src\PurgethIt.psm1') -Force -PassThru
Add-Type -AssemblyName System.IO.Compression
$fixture=Join-Path $PSScriptRoot ('.fixture-'+[guid]::NewGuid().ToString('N'))
$root=Join-Path $fixture 'input'
$null=New-Item -ItemType Directory -Path $root
$cfg=@{Root=$root;DefaultConfigPath=(Join-Path $repo 'config\default.json')}
$script:count=0
function Assert([bool]$ok,[string]$message) { if (-not $ok) { throw "FAIL: $message" }; $script:count++; Write-Host "PASS: $message" }
function Write-Files([string]$Folder,[object[]]$Entries) {
    $null=[IO.Directory]::CreateDirectory($Folder)
    foreach ($e in $Entries) {
        $path=Join-Path $Folder ($e.Name.Replace('/','\'))
        if ($e.Name.EndsWith('/')) { $null=[IO.Directory]::CreateDirectory($path); continue }
        $null=[IO.Directory]::CreateDirectory((Split-Path -Parent $path))
        [IO.File]::WriteAllText($path,$e.Text,(New-Object Text.UTF8Encoding($false)))
    }
}
function Write-Zip([string]$Path,[object[]]$Entries) {
    $fs=[IO.File]::Open($Path,'CreateNew','ReadWrite','None')
    try {
        $zip=[IO.Compression.ZipArchive]::new($fs,[IO.Compression.ZipArchiveMode]::Create,$true)
        try {
            foreach ($e in $Entries) {
                $entry=$zip.CreateEntry($e.Name)
                if ($entry.PSObject.Properties['ExternalAttributes']) { $entry.ExternalAttributes=0 }
                if ($e.Name.EndsWith('/')) { continue }
                $stream=$entry.Open()
                try { $b=[Text.Encoding]::UTF8.GetBytes($e.Text); $stream.Write($b,0,$b.Length) } finally { $stream.Dispose() }
            }
        } finally { $zip.Dispose() }
    } finally { $fs.Dispose() }
}
function Entry([string]$Name,[string]$Text='') { [pscustomobject]@{Name=$Name;Text=$Text} }
function Pair([string]$Name,[object[]]$FolderEntries,[object[]]$ZipEntries) {
    Write-Files (Join-Path $root $Name) $FolderEntries
    Write-Zip (Join-Path $root ($Name+'.zip')) $ZipEntries
}
function Row([object[]]$Rows,[string]$Name) { @($Rows | Where-Object { (Split-Path -Leaf $_.Folder) -eq $Name })[0] }
try {
    $basic=@((Entry 'nested/a.txt' 'abc'),(Entry 'zero.txt'),(Entry 'empty/'))
    Pair '01_exact' $basic $basic
    Pair '02_changed' @((Entry 'a.txt' 'xyz')) @((Entry 'a.txt' 'abc'))
    Pair '03_extra' @((Entry 'a.txt' 'abc'),(Entry 'extra.txt' 'extra')) @((Entry 'a.txt' 'abc'))
    Pair '04_missing' @((Entry 'a.txt' 'abc')) @((Entry 'a.txt' 'abc'),(Entry 'missing.txt' 'xyz'))
    Pair '05_traversal' @((Entry 'a.txt' 'abc')) @((Entry '../a.txt' 'abc'))
    Pair '06_duplicate' @((Entry 'a.txt' 'abc')) @((Entry 'a.txt' 'abc'),(Entry 'a.txt' 'abc'))
    Pair '07_protected' @((Entry 'raw/a.txt' 'abc')) @((Entry 'raw/a.txt' 'abc'))
    Pair '08_case' @((Entry 'a.txt' 'abc')) @((Entry 'A.txt' 'abc'))
    Pair '09_extra_empty_directory' @((Entry 'a.txt' 'abc'),(Entry 'extra/')) @((Entry 'a.txt' 'abc'))
    Pair '10_empty' @() @()
    Pair '11_conflict' @((Entry 'a.txt' 'abc')) @((Entry 'a.txt' 'abc'),(Entry 'a.txt/b.txt' 'xyz'))
    Write-Files (Join-Path $root '12_invalid') @((Entry 'a.txt' 'abc'))
    [IO.File]::WriteAllText((Join-Path $root '12_invalid.zip'),'not a ZIP')
    Write-Zip (Join-Path $root '13_unmatched.zip') @((Entry 'a.txt' 'abc'))
    $before=(Get-FileHash -LiteralPath (Join-Path $root '01_exact.zip')).Hash
    $rows=@(Get-ArchiveFolderReview @cfg)
    Assert ($rows.Count -eq 12) 'Only matching top-level ZIP and directory names considered'
    $match=Row $rows '01_exact'
    if ($match.State -ne 'Content match' -or $match.Files -ne 2 -or $match.Bytes -ne 3) { $match | ConvertTo-Json -Depth 4 | Out-Host }
    Assert ($match.State -eq 'Content match' -and $match.Files -eq 2 -and $match.Bytes -eq 3) 'Exact nested contents including zero-length file and empty directory verified'
    Write-Host ('Exact pair: '+$match.Reason)
    Assert ((Row $rows '02_changed').State -eq 'Not verified') 'Same-size changed content refused'
    Assert ((Row $rows '03_extra').State -eq 'Not verified') 'Additional file refused'
    Assert ((Row $rows '04_missing').State -eq 'Not verified') 'Missing file refused'
    Assert ((Row $rows '05_traversal').State -eq 'Not verified') 'ZIP traversal path refused without extracting'
    Assert ((Row $rows '06_duplicate').State -eq 'Not verified') 'Duplicate ZIP path refused'
    Assert ((Row $rows '07_protected').State -eq 'Not verified') 'Protected subtree refused'
    Assert ((Row $rows '08_case').State -eq 'Not verified') 'Case difference refused'
    Assert ((Row $rows '09_extra_empty_directory').State -eq 'Not verified') 'Unexpected empty directory refused'
    Assert ((Row $rows '10_empty').State -eq 'Not verified') 'Empty archive refused'
    Assert ((Row $rows '11_conflict').State -eq 'Not verified') 'File-directory conflict refused'
    Assert ((Row $rows '12_invalid').State -eq 'Not verified') 'Malformed ZIP refused'
    $limited=@(Get-ArchiveFolderReview @cfg -MaximumPairs 1)
    Assert (@($limited | Where-Object State -eq 'Not checked').Count -eq 11) 'Bounded comparison reports unchecked pairs'
    Assert (@($rows | Where-Object CleanupAuthorized).Count -eq 0) 'No review row authorizes cleanup'
    Assert ((Get-FileHash -LiteralPath (Join-Path $root '01_exact.zip')).Hash -eq $before -and [IO.File]::ReadAllText((Join-Path $root '01_exact\nested\a.txt')) -eq 'abc' -and -not (Test-Path -LiteralPath (Join-Path $root 'a.txt'))) 'ZIP and source remain unchanged; no extraction'
    # Exercise the internal bounded retry with deterministic injected observations.
    # No filesystem timing assumptions or changes to the public comparison API.
    $retryCases=& $module {
        $cases=@(
            [pscustomobject]@{Name='Stable first';Failures=@();ExpectedCalls=1;ExpectedSuccess=$true;ExpectedRetry=$false}
            [pscustomobject]@{Name='Metadata drift then stable';Failures=@('Tree metadata changed during review: synthetic');ExpectedCalls=2;ExpectedSuccess=$true;ExpectedRetry=$true}
            [pscustomobject]@{Name='Persistent metadata drift';Failures=@('Tree metadata changed during review: synthetic','Tree metadata changed during review: synthetic');ExpectedCalls=2;ExpectedSuccess=$false;ExpectedRetry=$false}
            [pscustomobject]@{Name='Content mismatch';Failures=@('File contents differ');ExpectedCalls=1;ExpectedSuccess=$false;ExpectedRetry=$false}
            [pscustomobject]@{Name='Drift then content mismatch';Failures=@('Tree metadata changed during review: synthetic','File contents differ');ExpectedCalls=2;ExpectedSuccess=$false;ExpectedRetry=$false}
        )
        foreach ($case in $cases) {
            $counter=@{Calls=0}; $success=$false; $retried=$false; $failure=''; $first=''; $verifiedFiles=0
            try {
                $outcome=Invoke-ArchiveReviewStableComparison {
                    $i=$counter.Calls; $counter.Calls++
                    if ($i -lt $case.Failures.Count) { throw $case.Failures[$i] }
                    [pscustomobject]@{Files=2;Bytes=3}
                }
                $success=$true; $retried=$outcome.Retried; $first=$outcome.FirstReason; $verifiedFiles=$outcome.Comparison.Files
            } catch { $failure=$_.Exception.Message }
            $ok=($counter.Calls -eq $case.ExpectedCalls -and $success -eq $case.ExpectedSuccess -and $retried -eq $case.ExpectedRetry)
            if ($success) { $ok=$ok -and $verifiedFiles -eq 2; if ($retried) { $ok=$ok -and $first -eq $case.Failures[0] } }
            else { $ok=$ok -and $failure -eq $case.Failures[-1] }
            [pscustomobject]@{Name=$case.Name;Ok=$ok}
        }
    }
    foreach ($caseResult in $retryCases) { Assert $caseResult.Ok ('Bounded full comparison retry: '+$caseResult.Name) }
    Write-Host "$script:count archive assertions PASS."
    if ((Split-Path -Parent $fixture) -ne $PSScriptRoot -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture cleanup guard failed' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
} catch { Write-Warning "Fixture retained: $fixture"; throw }
