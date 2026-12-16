#requires -Version 5.1
[CmdletBinding()]
param([switch]$SelfTest)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$exe=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$dashboard=Join-Path $PSScriptRoot 'Dashboard.ps1'
$arguments='-NoProfile -STA -File "'+$dashboard+'" -EnableCleanup'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf) -or -not (Test-Path -LiteralPath $dashboard -PathType Leaf)) { throw 'PowerShell or dashboard not found' }
$shell=New-Object -ComObject WScript.Shell
function Install-PurgethLink([string]$Directory) {
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { throw 'Shortcut destination is unavailable' }
    $path=Join-Path $Directory 'Purgeth It.lnk'
    if (Test-Path -LiteralPath $path) {
        $item=Get-Item -LiteralPath $path -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected existing shortcut path' }
        $existing=$shell.CreateShortcut($path)
        if ($existing.TargetPath -ne $exe -or $existing.Arguments -cne $arguments -or $existing.WorkingDirectory -ne $PSScriptRoot) { throw 'Existing Purgeth It shortcut differs; not overwritten' }
        return $path
    }
    $link=$shell.CreateShortcut($path)
    $link.TargetPath=$exe; $link.Arguments=$arguments; $link.WorkingDirectory=$PSScriptRoot
    $link.Description='Purgeth It - cleanup recommendations'; $link.WindowStyle=7
    $link.Save()
    $actual=$shell.CreateShortcut($path)
    if ($actual.TargetPath -ne $exe -or $actual.Arguments -cne $arguments -or $actual.WorkingDirectory -ne $PSScriptRoot) { throw 'Shortcut verification failed' }
    return $path
}
if ($SelfTest) {
    $fixture=Join-Path $PSScriptRoot ('tests\.fixture-'+[guid]::NewGuid().ToString('N'))
    $null=New-Item -ItemType Directory -Path $fixture
    try {
        $path=Install-PurgethLink $fixture
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Test shortcut missing' }
        Write-Host 'PASS: Shortcut targets normal cleanup dashboard, not history or preview'
        $before=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $null=Install-PurgethLink $fixture
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $before) { throw 'Existing matching shortcut modified' }
        Write-Host 'PASS: Shortcut installation is idempotent'
        $other=$shell.CreateShortcut($path); $other.Arguments='-NoProfile'; $other.Save()
        $before=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $refused=$false; try { $null=Install-PurgethLink $fixture } catch { $refused=$true }
        if (-not $refused -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $before) { throw 'Foreign shortcut not preserved' }
        Write-Host 'PASS: Unexpected existing shortcut is not overwritten'
        Remove-Item -LiteralPath $path; [IO.Directory]::Delete($fixture,$false)
        Write-Host '3 shortcut assertions PASS.'
    } catch { Write-Warning "Fixture retained: $fixture"; throw }
} else {
    $desktop=[Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory)
    if (-not $desktop) { throw 'Desktop path unavailable' }
    $path=Install-PurgethLink $desktop
    Write-Host "Shortcut ready: $path"
}
