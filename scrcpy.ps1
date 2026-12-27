<#
.SYNOPSIS
    Records an Android device with scrcpy over wireless debugging.

.DESCRIPTION
    Waits until a wireless debugging device is available (auto-connecting to devices
    advertised over mDNS), asks which one to use if there are several, then records.
    If the connection drops, it waits for the device and records a new part.

    While waiting: P = pair a new device, C = connect by IP:port, Q = quit.

.PARAMETER OutputDirectory
    Folder where recordings are saved. Created if missing.

.PARAMETER PreferredDevice
    Model name, ADB serial or hardware serial to pick automatically when it is connected.

.PARAMETER RecordFormat
    Container format. 'mkv' survives crashes and forced closes far better than 'mp4'.

.PARAMETER AllowUsb
    Also accept USB-connected devices.

.PARAMETER NoAutoResume
    Stop after a disconnect instead of waiting and recording a new part.

.PARAMETER AdditionalScrcpyArguments
    Extra arguments passed to scrcpy, e.g. '--stay-awake','--turn-screen-off'.

.EXAMPLE
    .\Start-WirelessScrcpyRecording.ps1

.EXAMPLE
    .\Start-WirelessScrcpyRecording.ps1 -RecordFormat mkv -PreferredDevice 'Pixel_8' -AdditionalScrcpyArguments '--turn-screen-off','--stay-awake'
#>
[CmdletBinding()]
param(
    [string]$OutputDirectory = 'Y:\#scrcpy',
    [string]$PreferredDevice,
    [ValidateSet('mp4', 'mkv')]
    [string]$RecordFormat = 'mp4',
    [switch]$AllowUsb,
    [switch]$NoAutoResume,
    [string[]]$AdditionalScrcpyArguments = @()
)

$ErrorActionPreference = 'Stop'

<#
.SYNOPSIS
    Runs adb and returns its output (stdout and stderr) as strings.
.PARAMETER AdbArguments
    Arguments passed to adb.
.OUTPUTS
    System.String[]
#>
function Invoke-Adb {
    param([Parameter(Mandatory)][string[]]$AdbArguments)

    # Windows PowerShell 5.1 turns redirected stderr into terminating errors under 'Stop'.
    $ErrorActionPreference = 'Continue'
    & $script:adbExecutablePath @AdbArguments 2>&1 | ForEach-Object { "$_" }
}

<#
.SYNOPSIS
    Connects to any paired wireless debugging devices advertised over mDNS.
.PARAMETER ConnectedSerials
    Serials already connected, which are skipped.
#>
function Connect-AdvertisedDevice {
    param([string[]]$ConnectedSerials = @())

    foreach ($serviceLine in (Invoke-Adb 'mdns', 'services')) {
        if ($serviceLine -match '_adb-tls-connect\._tcp\.?\s+(?<endpoint>\d{1,3}(\.\d{1,3}){3}:\d+)') {
            $endpoint = $Matches.endpoint
            if ($ConnectedSerials -notcontains $endpoint) {
                Invoke-Adb 'connect', $endpoint | Out-Null
            }
        }
    }
}

<#
.SYNOPSIS
    Lists usable devices, with one entry per physical device.
.DESCRIPTION
    The same phone can appear twice (IP:port and mDNS name). Entries are merged by
    hardware serial, preferring the IP:port connection. Unauthorized and offline
    entries are returned too, so the caller can report them.
.OUTPUTS
    PSCustomObject with Serial, State, IsWireless, Model and HardwareSerial.
#>
function Get-AndroidDevice {
    $deviceList = foreach ($outputLine in (Invoke-Adb 'devices', '-l')) {
        # mDNS serials may contain spaces, so match up to the state keyword.
        if ($outputLine -notmatch '^(?<serial>.+?)\s+(?<state>device|offline|unauthorized|authorizing|connecting)\b(?<details>.*)$') { continue }

        $serial = $Matches.serial
        $state = $Matches.state
        $model = if ($Matches.details -match 'model:(\S+)') { $Matches[1] } else { 'Unknown' }
        $isIpEndpoint = $serial -match '^\d{1,3}(\.\d{1,3}){3}:\d+$'
        $isWireless = $isIpEndpoint -or $serial -match '_adb-tls-connect\._tcp'

        $hardwareSerial = $serial
        if ($state -eq 'device') {
            $reportedSerial = "$(Invoke-Adb '-s', $serial, 'shell', 'getprop', 'ro.serialno')".Trim()
            if ($reportedSerial -and $reportedSerial -notmatch '\s') { $hardwareSerial = $reportedSerial }
        }

        [pscustomobject]@{
            Serial         = $serial
            State          = $state
            IsWireless     = $isWireless
            IsIpEndpoint   = $isIpEndpoint
            Model          = $model
            HardwareSerial = $hardwareSerial
        }
    }

    $deviceList |
        Group-Object HardwareSerial |
        ForEach-Object { $_.Group | Sort-Object IsIpEndpoint -Descending | Select-Object -First 1 }
}

<#
.SYNOPSIS
    Handles the P, C and Q hotkeys while waiting for a device.
#>
function Read-WaitingHotkey {
    if ([Console]::IsInputRedirected -or -not [Console]::KeyAvailable) { return }

    switch ([Console]::ReadKey($true).Key) {
        'P' {
            Write-Host "`nOn the phone: Developer options > Wireless debugging > Pair device with pairing code."
            $pairingEndpoint = Read-Host 'Pairing IP:port'
            $pairingCode = Read-Host 'Pairing code'
            if ($pairingEndpoint -and $pairingCode) {
                Invoke-Adb 'pair', $pairingEndpoint, $pairingCode | Write-Host
            }
        }
        'C' {
            $connectionEndpoint = Read-Host "`nIP:port (from the main Wireless debugging screen)"
            if ($connectionEndpoint) { Invoke-Adb 'connect', $connectionEndpoint | Write-Host }
        }
        'Q' { Write-Host "`nCancelled."; exit 0 }
    }
}

<#
.SYNOPSIS
    Asks the user to choose between several devices.
.PARAMETER Devices
    The candidate devices.
.OUTPUTS
    The chosen device, or nothing if the user wants to rescan.
#>
function Select-AndroidDevice {
    param([Parameter(Mandatory)][object[]]$Devices)

    Write-Host "`nSeveral devices found:" -ForegroundColor Cyan
    for ($deviceIndex = 0; $deviceIndex -lt $Devices.Count; $deviceIndex++) {
        Write-Host ('  [{0}] {1}  ({2})' -f ($deviceIndex + 1), $Devices[$deviceIndex].Model, $Devices[$deviceIndex].Serial)
    }

    while ($true) {
        $userChoice = Read-Host 'Device number (R = rescan)'
        if ($userChoice -eq 'r') { return }

        $chosenNumber = 0
        if ([int]::TryParse($userChoice, [ref]$chosenNumber) -and $chosenNumber -ge 1 -and $chosenNumber -le $Devices.Count) {
            return $Devices[$chosenNumber - 1]
        }
        Write-Host 'Invalid choice.' -ForegroundColor Yellow
    }
}

<#
.SYNOPSIS
    Blocks until a suitable device is connected and selected.
.PARAMETER Preference
    Model, ADB serial or hardware serial to select automatically.
.OUTPUTS
    The selected device object.
#>
function Wait-AndroidDevice {
    param([string]$Preference)

    $previousStatus = $null
    while ($true) {
        $allDevices = @(Get-AndroidDevice)
        Connect-AdvertisedDevice -ConnectedSerials @($allDevices.Serial)
        $allDevices = @(Get-AndroidDevice)

        $usableDevices = @($allDevices | Where-Object { $_.State -eq 'device' -and ($AllowUsb -or $_.IsWireless) })

        if ($Preference) {
            $preferredMatch = $usableDevices |
                Where-Object { $Preference -in $_.Model, $_.Serial, $_.HardwareSerial } |
                Select-Object -First 1
            if ($preferredMatch) { return $preferredMatch }
        }

        if ($usableDevices.Count -eq 1) { return $usableDevices[0] }

        if ($usableDevices.Count -gt 1) {
            $selectedDevice = Select-AndroidDevice -Devices $usableDevices
            if ($selectedDevice) { return $selectedDevice }
            continue
        }

        $currentStatus = if ($allDevices.State -contains 'unauthorized') {
            'Device is unauthorized. Accept the debugging prompt on the phone.'
        } elseif ($allDevices.State -contains 'offline') {
            'Device is offline. Toggle Wireless debugging off and on.'
        } else {
            'No wireless device connected. Enable Wireless debugging (same Wi-Fi as this PC).'
        }

        if ($currentStatus -ne $previousStatus) {
            Write-Host "`n$currentStatus" -ForegroundColor Yellow
            Write-Host 'Waiting...  [P] pair  [C] connect manually  [Q] quit'
            $previousStatus = $currentStatus
        }

        # Poll the keyboard often so hotkeys feel responsive between scans.
        foreach ($pollNumber in 1..20) {
            Read-WaitingHotkey
            Start-Sleep -Milliseconds 100
        }
    }
}

# --- Main ---------------------------------------------------------------------

Push-Location -LiteralPath $PSScriptRoot
try {
    . (Join-Path $PSScriptRoot '#lib\functions.ps1')

    $scrcpyCommand = Get-Command scrcpy -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $scrcpyCommand) { throw 'scrcpy was not found on PATH.' }

    # Prefer the adb shipped with scrcpy: mismatched adb versions restart each other's server.
    $script:adbExecutablePath = Join-Path (Split-Path $scrcpyCommand.Source) 'adb.exe'
    if (-not (Test-Path -LiteralPath $script:adbExecutablePath)) {
        $adbCommand = Get-Command adb -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $adbCommand) { throw 'adb was not found next to scrcpy or on PATH.' }
        $script:adbExecutablePath = $adbCommand.Source
    }
    $env:ADB = $script:adbExecutablePath

    New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
    Invoke-Adb 'start-server' | Out-Null

    $devicePreference = $PreferredDevice
    do {
        $shouldResume = $false
        $device = Wait-AndroidDevice -Preference $devicePreference

        $fileName = "scrcpy $(Get-Date -Format 'yyyy-MM-dd HHmm').$RecordFormat"
        $destination = checkFile (Join-Path $OutputDirectory $fileName)

        Write-Host "`nDevice:      $($device.Model) ($($device.Serial))" -ForegroundColor Green
        Write-Host "Destination: $destination"
        Write-Host 'Close the scrcpy window to stop recording.'

        $scrcpyArguments = @(
            "--serial=$($device.Serial)"
            '--video-codec=h265'
            '--max-size=1920'
            '--max-fps=60'
            "--record=$destination"
        ) + $AdditionalScrcpyArguments

        & $scrcpyCommand.Source @scrcpyArguments
        $scrcpyExitCode = $LASTEXITCODE

        if (Test-Path -LiteralPath $destination) {
            $sizeInMegabytes = (Get-Item -LiteralPath $destination).Length / 1MB
            Write-Host ('Saved {0:N1} MB to {1}' -f $sizeInMegabytes, $destination)
        }

        # scrcpy exit codes: 0 = normal, 1 = failed to start, 2 = device disconnected.
        switch ($scrcpyExitCode) {
            0 { [console]::Beep(800, 150) }
            2 {
                [console]::Beep(200, 400)
                Write-Host 'Device disconnected.' -ForegroundColor Yellow
                if (-not $NoAutoResume) {
                    $shouldResume = $true
                    $devicePreference = $device.HardwareSerial
                    Start-Sleep -Seconds 2
                }
            }
            default {
                [console]::Beep(200, 400)
                Write-Host "scrcpy failed (exit code $scrcpyExitCode). See its messages above." -ForegroundColor Red
            }
        }
    } while ($shouldResume)

    exit $scrcpyExitCode
}
finally {
    Pop-Location
}