#requires -Version 5.1
$ErrorActionPreference='Stop'; Set-StrictMode -Version Latest
$repo=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repo 'src\PurgethIt.psm1') -Force
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$fixture=Join-Path $PSScriptRoot ('.fixture-'+[guid]::NewGuid().ToString('N'))
$root=Join-Path $fixture 'input'; $q=Join-Path $fixture 'quarantine'; $reports=Join-Path $fixture 'reports'
$null=New-Item -ItemType Directory -Path $root
$cfg=@{Root=$root;DefaultConfigPath=(Join-Path $repo 'config\default.json')}
$script:count=0
function Assert([bool]$ok,[string]$message) { if (-not $ok) { throw "FAIL: $message" }; $script:count++; Write-Host "PASS: $message" }
function Refuses([scriptblock]$action,[string]$message) { $caught=$false; try { $null=& $action } catch { $caught=$true }; Assert $caught $message }
function MakeFolder([string]$name,[string]$leaf='patch.txt',[int]$age=10) {
    $path=Join-Path $root $name; $null=New-Item -ItemType Directory -Path $path
    $nested=Join-Path $path 'nested'; $empty=Join-Path $path 'empty'; $null=New-Item -ItemType Directory -Path $nested,$empty
    $file=Join-Path $nested $leaf; [IO.File]::WriteAllText($file,'abc')
    $zero=Join-Path $path 'zero.txt'; [IO.File]::WriteAllBytes($zero,[byte[]]@())
    $zip=$path+'.zip'; [IO.Compression.ZipFile]::CreateFromDirectory($path,$zip)
    Start-Sleep -Milliseconds 150 # Allow delayed synthetic directory timestamps to settle.
    $time=[datetime]::UtcNow.AddDays(-$age)
    foreach ($p in @($file,$zero,$zip)) { [IO.File]::SetLastWriteTimeUtc($p,$time) }
    foreach ($p in @($nested,$empty,$path)) { [IO.Directory]::SetLastWriteTimeUtc($p,$time) }
    return $path
}
try {
    $good=MakeFolder 'Example_Implementation_01'; $changed=MakeFolder 'Example_Implementation_02'; $keeperChanged=MakeFolder 'Example_Implementation_03'; $tampered=MakeFolder 'Example_Implementation_04'; $missingZip=MakeFolder 'Example_Implementation_05'
    $audit=MakeFolder 'Example_Implementation_06_Audit'; $sensitive=MakeFolder 'Example_Implementation_07' 'student.txt'; $data=MakeFolder 'Example_Implementation_08' 'sample.csv'; $recent=MakeFolder 'Example_Implementation_09' 'patch.txt' 0; $unknown=MakeFolder 'OtherFolder'
    $pdf=Join-Path $root 'handout.pdf'; $pdfCopy=Join-Path $root 'handout (1).pdf'
    foreach ($p in @($pdf,$pdfCopy)) { [IO.File]::WriteAllText($p,'synthetic PDF'); [IO.File]::SetLastWriteTimeUtc($p,[datetime]::UtcNow.AddDays(-500)) }
    $scan=Invoke-PurgethItScan @cfg -ReportDirectory $reports
    $inventory=Get-Content -LiteralPath (Join-Path $scan.ReportPath 'inventory.json') -Raw | ConvertFrom-Json
    $archiveRows=@(Get-ArchiveFolderReview @cfg)
    $plan=@(Get-UnifiedCleanupPlan @cfg -Inventory $inventory -ArchiveRows $archiveRows)
    $folders=@($plan | Where-Object Rule -eq 'verified-implementation-folder-v1')
    Assert ($folders.Count -eq 5 -and @($folders | Where-Object Path -in @($good,$changed,$keeperChanged,$tampered,$missingZip)).Count -eq 5) 'Only scoped older verified implementation folders recommended'
    Assert (@($plan | Where-Object { $_.Path -in @($audit,$sensitive,$data,$recent,$unknown) -and $_.Rule }).Count -eq 0) 'Audit, sensitive, data, recent and unknown folders remain advisory'
    Assert (@($plan | Where-Object { $_.Path -eq $good -and $_.Bytes -eq 3 }).Count -eq 1 -and @($plan | Where-Object Path -eq (Join-Path $good 'nested\patch.txt')).Count -eq 0) 'Folder bytes counted once'
    Refuses { Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan $folders } 'Folder batch requires approval'
    $goodRow=$folders | Where-Object Path -eq $good
    $fake=$goodRow.PSObject.Copy(); $fake.Path=Join-Path $good 'nested\patch.txt'
    Refuses { Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan @($goodRow,$fake) -Approved } 'Overlapping targets refused before moving anything'
    [IO.File]::WriteAllText((Join-Path $changed 'nested\patch.txt'),'bad'); [IO.File]::SetLastWriteTimeUtc((Join-Path $changed 'nested\patch.txt'),[datetime]::UtcNow.AddDays(-10))
    [IO.File]::WriteAllText(($keeperChanged+'.zip'),'not the same archive'); [IO.File]::SetLastWriteTimeUtc(($keeperChanged+'.zip'),[datetime]::UtcNow.AddDays(-10))
    $duplicate=@($plan | Where-Object { $_.Path -eq $pdfCopy -and $_.Rule -eq 'reviewed-numbered-pdf-v1' })
    Assert ($duplicate.Count -eq 1) 'Verified file remains recommended alongside folders'
    $results=@(Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan @($folders+$duplicate) -Approved)
    Assert (@($results | Where-Object Status -eq 'Quarantined').Count -eq 4 -and @($results | Where-Object Status -eq 'Skipped').Count -eq 2) 'Fresh checks refuse changed folder and changed ZIP'
    Assert (-not (Test-Path -LiteralPath $good) -and (Test-Path -LiteralPath ($good+'.zip')) -and (Test-Path -LiteralPath $changed) -and (Test-Path -LiteralPath $keeperChanged)) 'Only approved equivalent folders moved; ZIPs retained'
    Assert (-not (Test-Path -LiteralPath $pdfCopy) -and (Test-Path -LiteralPath $pdf)) 'Same batch quarantines duplicate file and folders'
    $id=($results | Where-Object Path -eq $good).Id
    $payload=Join-Path (Join-Path $q $id) 'payload'
    Assert ((Test-Path -LiteralPath (Join-Path $payload 'empty') -PathType Container) -and (Get-Item -LiteralPath (Join-Path $payload 'zero.txt')).Length -eq 0 -and (Get-Content -LiteralPath (Join-Path $payload 'nested\patch.txt') -Raw) -eq 'abc') 'Whole-folder move preserves empty directories and exact files'
    Assert (@(Get-CleanupHistory -Root $root -Quarantine $q | Where-Object { $_.Id -eq $id -and $_.State -eq 'In quarantine' }).Count -eq 1) 'Folder recovery appears in shared history'
    $remove=@(Invoke-QuarantineReclamation @cfg -Quarantine $q -Ids @($id) -Approved)
    Assert ($remove.Count -eq 1 -and $remove[0].Status -eq 'Skipped' -and (Test-Path -LiteralPath $payload -PathType Container)) 'Permanent reclamation refuses folder manifests and keeps payload intact'
    Refuses { Restore-CleanupFile @cfg -Quarantine $q -Id $id } 'Folder restoration requires approval'
    $null=New-Item -ItemType Directory -Path $good
    Refuses { Restore-CleanupFile @cfg -Quarantine $q -Id $id -Approved } 'Folder restoration refuses existing original path'
    [IO.Directory]::Delete($good) # empty synthetic collision only
    $null=Restore-CleanupFile @cfg -Quarantine $q -Id $id -Approved
    Assert ((Test-Path -LiteralPath (Join-Path $good 'empty') -PathType Container) -and (Get-Content -LiteralPath (Join-Path $good 'nested\patch.txt') -Raw) -eq 'abc' -and -not (Test-Path -LiteralPath $payload)) 'Restoration returns exact original directory'
    $tid=($results | Where-Object Path -eq $tampered).Id; $tp=Join-Path (Join-Path $q $tid) 'payload\nested\patch.txt'
    [IO.File]::WriteAllText($tp,'bad')
    Refuses { Restore-CleanupFile @cfg -Quarantine $q -Id $tid -Approved } 'Changed folder payload cannot be restored automatically'
    Assert ((Test-Path -LiteralPath $tp) -and -not (Test-Path -LiteralPath $tampered)) 'Changed payload retained for inspection'
    $mid=($results | Where-Object Path -eq $missingZip).Id
    [IO.File]::Delete($missingZip+'.zip') # synthetic keeper only
    [IO.File]::Delete((Join-Path (Join-Path $q $mid) 'folder-verified.json')) # synthetic interrupted move
    Assert (@(Get-CleanupHistory -Root $root -Quarantine $q | Where-Object { $_.Id -eq $mid -and $_.State -eq 'Folder needs attention' }).Count -eq 1) 'Interrupted folder verification visible in history'
    $null=Restore-CleanupFile @cfg -Quarantine $q -Id $mid -Approved
    Assert ((Test-Path -LiteralPath (Join-Path $missingZip 'nested\patch.txt')) -and @(Get-CleanupHistory -Root $root -Quarantine $q | Where-Object State -eq 'Restored').Count -eq 2) 'Recovery uses the quarantined tree and does not depend on retained ZIP'
    Write-Host "$script:count folder assertions PASS."
    if ((Split-Path -Parent $fixture) -ne $PSScriptRoot -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture cleanup guard failed' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
} catch { Write-Warning "Fixture retained: $fixture"; throw }
