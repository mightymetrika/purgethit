#requires -Version 5.1
$ErrorActionPreference='Stop'; Set-StrictMode -Version Latest
$repo=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repo 'src\PurgethIt.psm1') -Force
$fixture=Join-Path $PSScriptRoot ('.fixture-'+[guid]::NewGuid().ToString('N'))
$root=Join-Path $fixture 'input'; $q=Join-Path $fixture 'quarantine'; $reports=Join-Path $fixture 'reports'
$null=New-Item -ItemType Directory -Path $root
$cfg=@{Root=$root;DefaultConfigPath=(Join-Path $repo 'config\default.json')}
$script:count=0
function Assert([bool]$ok,[string]$message) { if (-not $ok) { throw "FAIL: $message" }; $script:count++; Write-Host "PASS: $message" }
function Refuses([scriptblock]$action,[string]$message) { $caught=$false; try { $null=& $action } catch { $caught=$true }; Assert $caught $message }
function Make([string]$name,[string]$contents) { $p=Join-Path $root $name; [IO.File]::WriteAllText($p,$contents); [IO.File]::SetLastWriteTimeUtc($p,[datetime]::UtcNow.AddDays(-500)); return $p }
try {
    $names=@('good','restore','changed','keeperchanged','collision','interrupted','directory')
    $originals=@{}; $copies=@{}
    foreach ($name in $names) { $originals[$name]=Make "$name.pdf" "$name fixture"; $copies[$name]=Make "$name (1).pdf" "$name fixture" }
    $new=Make 'R-4.6.0-win.exe' 'new installer'; $old=Make 'R-4.4.1-win.exe' 'old installer'
    $scan=Invoke-PurgethItScan @cfg -ReportDirectory $reports
    $inventory=Get-Content -LiteralPath (Join-Path $scan.ReportPath 'inventory.json') -Raw | ConvertFrom-Json
    $plan=@(Get-UnifiedCleanupPlan @cfg -Inventory $inventory | Where-Object { $_.Rule -and $_.Rule -ne 'reviewed-older-installer-v1' })
    $plan+=@(Get-InstallerReviewPlan @cfg -Inventory $inventory)
    $results=@(Invoke-UnifiedCleanup @cfg -Quarantine $q -Plan $plan -Approved)
    Assert (@($results | Where-Object Status -eq 'Quarantined').Count -eq 8) 'Synthetic batch quarantined before reclamation'
    $ids=@{}; foreach ($name in $names) { $ids[$name]=($results | Where-Object Path -eq $copies[$name]).Id }
    $older=($results | Where-Object Path -eq $old).Id
    function Payload($id) { Join-Path (Join-Path $q $id) 'payload' }
    Refuses { Invoke-QuarantineReclamation @cfg -Quarantine $q -Ids @($ids['good']) } 'Permanent removal needs separate explicit approval'
    Refuses { Invoke-QuarantineReclamation @cfg -Quarantine $q -Ids @($ids['good'],$ids['good']) -Approved } 'Duplicate IDs refused before mutation'
    Refuses { Invoke-QuarantineReclamation @cfg -Quarantine $q -Ids @($ids['good'],'..\outside') -Approved } 'Invalid ID refuses entire batch before mutation'
    Assert (Test-Path -LiteralPath (Payload $ids['good'])) 'Refused operations preserve payload'
    $null=Restore-CleanupFile @cfg -Quarantine $q -Id $ids['restore'] -Approved
    [IO.File]::WriteAllText((Payload $ids['changed']),('X' * ('changed fixture'.Length)))
    [IO.File]::WriteAllText($originals['keeperchanged'],('X' * ('keeperchanged fixture'.Length)))
    [IO.File]::SetLastWriteTimeUtc($originals['keeperchanged'],[datetime]::UtcNow.AddDays(-500))
    [IO.File]::WriteAllText($copies['collision'],'new file')
    [IO.File]::WriteAllText((Join-Path (Join-Path $q $ids['interrupted']) 'removal-intent.json'),'{}')
    # Simulate an unsupported directory payload in the synthetic fixture, never a real quarantine.
    $directoryPayload=Payload $ids['directory']
    [IO.File]::Move($directoryPayload,($directoryPayload+'.saved'))
    $null=New-Item -ItemType Directory -Path $directoryPayload
    [IO.File]::WriteAllText((Join-Path $directoryPayload 'keep.txt'),'must remain')
    $purged=@(Invoke-QuarantineReclamation @cfg -Quarantine $q -Ids @($ids['good'],$ids['restore'],$ids['changed'],$ids['keeperchanged'],$ids['collision'],$ids['interrupted'],$ids['directory'],$older) -Approved)
    Assert (@($purged | Where-Object Status -eq 'Permanently removed').Count -eq 2 -and @($purged | Where-Object Status -eq 'Skipped').Count -eq 6) 'Only verified duplicate and explicitly approved older installer removed'
    Assert (-not (Test-Path -LiteralPath (Payload $ids['good'])) -and -not (Test-Path -LiteralPath (Payload $older))) 'Approved payloads absent after removal'
    Assert ((Get-Content -LiteralPath $originals['good'] -Raw) -eq 'good fixture' -and (Get-Content -LiteralPath $new -Raw) -eq 'new installer') 'Retained copies are untouched'
    Assert ((Test-Path -LiteralPath $copies['restore']) -and (Get-Content -LiteralPath $copies['collision'] -Raw) -eq 'new file') 'Restored and recreated originals never targeted'
    Assert ((Test-Path -LiteralPath (Payload $ids['changed'])) -and (Test-Path -LiteralPath (Payload $ids['keeperchanged']))) 'Changed payload and keeper prevent permanent removal'
    Assert (Test-Path -LiteralPath (Join-Path $directoryPayload 'keep.txt')) 'Directory payload never recursively removed'
    Assert (Test-Path -LiteralPath (Payload $ids['interrupted'])) 'Interrupted record is not retried automatically'
    $history=@(Get-CleanupHistory -Root $root -Quarantine $q)
    Assert (@($history | Where-Object State -eq 'Permanently removed').Count -eq 2 -and @($history | Where-Object State -eq 'Restored').Count -eq 1 -and @($history | Where-Object State -eq 'Removal interrupted / inspect').Count -eq 1) 'Permanent, restored and interrupted history states distinct'
    Assert ((Test-Path -LiteralPath (Join-Path (Join-Path $q $ids['good']) 'manifest.json')) -and (Test-Path -LiteralPath (Join-Path (Join-Path $q $ids['good']) 'removed.json'))) 'Manifest and removal receipt retained'
    Refuses { Restore-CleanupFile @cfg -Quarantine $q -Id $ids['good'] -Approved } 'Permanently removed item cannot be restored'
    $again=@(Invoke-QuarantineReclamation @cfg -Quarantine $q -Ids @($ids['good']) -Approved)
    Assert ($again[0].Status -eq 'Skipped') 'Repeat reclamation is refused'
    Write-Host "$script:count reclamation assertions PASS."
    if ((Split-Path -Parent $fixture) -ne $PSScriptRoot -or (Split-Path -Leaf $fixture) -notmatch '^\.fixture-[0-9a-f]{32}$') { throw 'Fixture cleanup guard failed' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
} catch { Write-Warning "Fixture retained: $fixture"; throw }
