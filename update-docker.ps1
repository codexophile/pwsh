<#
.SYNOPSIS
    Updates Docker Desktop on Windows without hitting the CLI plugin hard-link failure.

.DESCRIPTION
    Quits Docker Desktop and WSL, moves the plugins in ~\.docker\cli-plugins out of
    the way (retrying while they are briefly locked), runs the full installer through
    winget, then restarts Docker Desktop. Stale "*.old" files from earlier runs are
    removed first.

.PARAMETER SkipStart
    Do not relaunch Docker Desktop after the update.

.EXAMPLE
    .\Update-Docker.ps1

.EXAMPLE
    .\Update-Docker.ps1 -SkipStart

.NOTES
    Requires winget. Close VS Code and terminals that run docker commands first.
#>
[CmdletBinding()]
param(
    [switch]$SkipStart
)

$ErrorActionPreference = 'Continue'
$pluginDir  = Join-Path $env:USERPROFILE '.docker\cli-plugins'
$dockerExe  = Join-Path $env:LOCALAPPDATA 'Programs\DockerDesktop\Docker Desktop.exe'

<#
.SYNOPSIS
    Renames a file with retries, returning whether it succeeded.
.PARAMETER Path
    Full path of the file to rename.
.PARAMETER NewName
    The new file name (not a path).
.PARAMETER Attempts
    Maximum number of tries, 2 seconds apart.
.OUTPUTS
    System.Boolean - $true if the rename succeeded.
#>
function Rename-WithRetry {
    param([string]$Path, [string]$NewName, [int]$Attempts = 15)
    for ($i = 0; $i -lt $Attempts; $i++) {
        try { Rename-Item -LiteralPath $Path -NewName $NewName -ErrorAction Stop; return $true }
        catch { Start-Sleep -Seconds 2 }
    }
    return $false
}

Write-Host 'Stopping Docker Desktop and WSL...'
Get-Process 'Docker Desktop', 'com.docker.*', 'docker-*' -ErrorAction SilentlyContinue |
    Stop-Process -Force -ErrorAction SilentlyContinue
wsl --shutdown
Start-Sleep -Seconds 3

if (Test-Path $pluginDir) {
    Get-ChildItem $pluginDir -Filter '*.old*' -File | Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem $pluginDir -File | ForEach-Object {
        $ok = Rename-WithRetry -Path $_.FullName -NewName ($_.Name + '.old')
        '{0}: {1}' -f $_.Name, $(if ($ok) { 'moved aside' } else { 'STILL LOCKED' })
    }
}

Write-Host 'Running installer...'
winget upgrade -e --id Docker.DockerDesktop --silent --accept-package-agreements --accept-source-agreements

if (-not $SkipStart -and (Test-Path $dockerExe)) {
    Start-Process $dockerExe
}