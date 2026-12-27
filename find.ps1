[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Query,
  [string]$EsPath = 'C:\mega\program-files\Everything\es.exe',
  [string[]]$Where
)

$EsPath = 'C:\mega\program-files\Everything\es.exe'
if (-not (Test-Path -Path $EsPath -PathType Leaf)) {
  Write-Error "Everything Search (es.exe) not found at path:`n$EsPath"
  return $null
}

Write-Verbose 'Searching for'
Write-Verbose $Query
Write-Verbose 'in WinGet packages using Everything Search...'

$EsQuery1 = "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\"
$EsParams = @('-p', $EsQuery1, $Query)
$EsResult = & $EsPath $EsParams
$Output = ($EsResult -split '\r?\n')[0]

if ([string]::IsNullOrWhiteSpace($Output)) {
  Write-Host $Query
  Write-Host 'not found in WinGet packages.'
  return $null
}

Write-Verbose $Query
Write-Verbose 'found in WinGet packages'
return $Output

function Find-FfmpegGeneral {
  $Cmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
  if ($Cmd -and $Cmd.Source) {
    Write-Verbose "ffmpeg found in PATH: $($Cmd.Source)"
    return $Cmd.Source
  }

  Write-Verbose 'ffmpeg not found in PATH.'

  # No specific variety requested (or it already failed) — try each known variety
  foreach ($PackageVariety in @('Gyan', 'yt-dlp')) {
    $Result = Find-FfmpegInWinGet -PackageVariety $PackageVariety
    if ($Result) {
      return $Result
    }
  }

  return $null
}

$FfmpegPath = $null

if ($Variety -eq 'general') {
  $FfmpegPath = Find-FfmpegGeneral
}
else {
  $FfmpegPath = Find-FfmpegInWinGet -PackageVariety $Variety
  if (-not $FfmpegPath) {
    Write-Verbose "Specific variety '$Variety' not found. Falling back to general search..."
    $FfmpegPath = Find-FfmpegGeneral
  }
}

if (-not $FfmpegPath) {
  Write-Error "$Executable.exe could not be located."
}

return $FfmpegPath