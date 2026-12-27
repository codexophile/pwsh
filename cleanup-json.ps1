<#
.SYNOPSIS
    Removes the specified keys from every JSON file in a folder.

.DESCRIPTION
    Reads each *.json file in FolderPath (optionally including subfolders),
    removes the given keys, and rewrites the file as UTF-8 without a BOM, but
    only if at least one key was actually removed. Prints a descriptive
    message for every stage and a summary at the end. Supports -WhatIf and
    -Confirm for dry runs.

.PARAMETER FolderPath
    Folder containing the JSON files.

.PARAMETER KeyNamesToRemove
    One or more key names to delete (case-insensitive).

.PARAMETER Recursive
    Also remove matching keys from nested objects and arrays at any depth.
    Not needed for top-level keys such as yt-dlp's "formats".

.PARAMETER IncludeSubfolders
    Also process JSON files in subfolders.

.PARAMETER CreateBackups
    Save a .bak copy next to each file before modifying it.

.EXAMPLE
    .\cleanup-json.ps1 -FolderPath .\archive -KeyNamesToRemove 'formats','automatic_captions' -IncludeSubfolders -WhatIf

.EXAMPLE
    .\cleanup-json.ps1 .\archive 'formats' -IncludeSubfolders -CreateBackups
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory, Position = 0)]
  [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
  [string] $FolderPath,

  [Parameter(Mandatory, Position = 1)]
  [string[]] $KeyNamesToRemove,

  [switch] $Recursive,
  [switch] $IncludeSubfolders,
  [switch] $CreateBackups
)

<#
.SYNOPSIS
    Removes the specified keys from a parsed JSON value (object or array), in place.

.PARAMETER JsonValue
    The parsed JSON value (PSCustomObject, array, or scalar) to modify.

.PARAMETER KeyNamesToRemove
    Property names to delete. Matching is case-insensitive.

.PARAMETER RemovalTally
    Hashtable updated with how many times each key name was removed.

.PARAMETER Recursive
    If set, keys are also removed from nested objects and arrays.
#>
function Remove-JsonKeysFromValue {
  [CmdletBinding()]
  param(
    [AllowNull()]
    $JsonValue,

    [Parameter(Mandatory)]
    [string[]] $KeyNamesToRemove,

    [Parameter(Mandatory)]
    [hashtable] $RemovalTally,

    [switch] $Recursive
  )

  if ($JsonValue -is [System.Management.Automation.PSCustomObject]) {
    # Snapshot names first so the collection isn't modified while enumerating.
    $propertyNames = @($JsonValue.PSObject.Properties.Name)

    foreach ($propertyName in $propertyNames) {
      if ($KeyNamesToRemove -contains $propertyName) {
        $JsonValue.PSObject.Properties.Remove($propertyName)
        $RemovalTally[$propertyName] = 1 + [int]$RemovalTally[$propertyName]
      }
      elseif ($Recursive) {
        Remove-JsonKeysFromValue `
          -JsonValue $JsonValue.$propertyName `
          -KeyNamesToRemove $KeyNamesToRemove `
          -RemovalTally $RemovalTally `
          -Recursive
      }
    }
  }
  elseif ($Recursive -and $JsonValue -is [System.Collections.IEnumerable] -and $JsonValue -isnot [string]) {
    foreach ($arrayElement in $JsonValue) {
      Remove-JsonKeysFromValue `
        -JsonValue $arrayElement `
        -KeyNamesToRemove $KeyNamesToRemove `
        -RemovalTally $RemovalTally `
        -Recursive
    }
  }
}

# ---------------------------------------------------------------- main ----

$resolvedFolderPath = (Resolve-Path -LiteralPath $FolderPath).ProviderPath
$utf8WithoutBom = New-Object System.Text.UTF8Encoding($false)
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$isDryRun = [bool]$WhatIfPreference

Write-Host ''
Write-Host '=== JSON key cleanup ===' -ForegroundColor Cyan
Write-Host "Folder          : $resolvedFolderPath"
Write-Host "Keys to remove  : $($KeyNamesToRemove -join ', ')"
Write-Host "Subfolders      : $(if ($IncludeSubfolders) { 'included' } else { 'not included' })"
Write-Host "Nested removal  : $(if ($Recursive) { 'on (any depth)' } else { 'off (top-level keys only)' })"
Write-Host "Backups (.bak)  : $(if ($CreateBackups) { 'on' } else { 'off' })"
Write-Host "Mode            : $(if ($isDryRun) { 'DRY RUN (-WhatIf), no files will be changed' } else { 'LIVE' })"
Write-Host ''
Write-Host 'Searching for .json files...' -ForegroundColor Cyan

$jsonFiles = @(Get-ChildItem -LiteralPath $resolvedFolderPath -Filter *.json -File -Recurse:$IncludeSubfolders)

if ($jsonFiles.Count -eq 0) {
  Write-Host 'No .json files found. Nothing to do.' -ForegroundColor Yellow
  return
}

Write-Host "Found $($jsonFiles.Count) file(s). Processing..." -ForegroundColor Cyan
Write-Host ''

$totalRemovalTally = @{}
$filesModifiedCount = 0
$filesUnchangedCount = 0
$filesFailedCount = 0
$totalBytesSaved = [long]0
$currentFileIndex = 0

foreach ($jsonFile in $jsonFiles) {
  $currentFileIndex++
  $relativePath = $jsonFile.FullName.Substring($resolvedFolderPath.Length).TrimStart('\')
  $progressLabel = "[$currentFileIndex/$($jsonFiles.Count)]"

  try {
    $rawJsonText = [System.IO.File]::ReadAllText($jsonFile.FullName)
    $parsedJson = $rawJsonText | ConvertFrom-Json

    $fileRemovalTally = @{}
    Remove-JsonKeysFromValue `
      -JsonValue $parsedJson `
      -KeyNamesToRemove $KeyNamesToRemove `
      -RemovalTally $fileRemovalTally `
      -Recursive:$Recursive

    if ($fileRemovalTally.Count -eq 0) {
      $filesUnchangedCount++
      Write-Host "$progressLabel No matching keys, left untouched: $relativePath" -ForegroundColor DarkGray
      continue
    }

    $removedKeysDescription = ($fileRemovalTally.GetEnumerator() |
        Sort-Object Name |
          ForEach-Object { "$($_.Name) x$($_.Value)" }) -join ', '

    if ($PSCmdlet.ShouldProcess($jsonFile.FullName, "Remove keys: $removedKeysDescription")) {
      if ($CreateBackups) {
        Copy-Item -LiteralPath $jsonFile.FullName -Destination "$($jsonFile.FullName).bak"
      }

      # -InputObject keeps a root-level array intact; -Depth avoids silent truncation.
      $updatedJsonText = ConvertTo-Json -InputObject $parsedJson -Depth 100
      [System.IO.File]::WriteAllText($jsonFile.FullName, $updatedJsonText, $utf8WithoutBom)

      $bytesSaved = $jsonFile.Length - (Get-Item -LiteralPath $jsonFile.FullName).Length
      $totalBytesSaved += $bytesSaved
      Write-Host ("$progressLabel Cleaned ({0}), saved {1:N1} KB: $relativePath" -f $removedKeysDescription, ($bytesSaved / 1KB)) -ForegroundColor Green
    }
    else {
      Write-Host "$progressLabel Would remove ($removedKeysDescription): $relativePath" -ForegroundColor Yellow
    }

    $filesModifiedCount++
    foreach ($removedKeyName in $fileRemovalTally.Keys) {
      $totalRemovalTally[$removedKeyName] = $fileRemovalTally[$removedKeyName] + [int]$totalRemovalTally[$removedKeyName]
    }
  }
  catch {
    $filesFailedCount++
    Write-Host "$progressLabel FAILED, skipped: $relativePath" -ForegroundColor Red
    Write-Host "    Reason: $($_.Exception.Message)" -ForegroundColor Red
  }
}

$stopwatch.Stop()

Write-Host ''
Write-Host '=== Summary ===' -ForegroundColor Cyan
Write-Host "Files scanned   : $($jsonFiles.Count)"
Write-Host "$(if ($isDryRun) { 'Would modify    ' } else { 'Modified        ' }): $filesModifiedCount"
Write-Host "Unchanged       : $filesUnchangedCount"
Write-Host "Failed          : $filesFailedCount" -ForegroundColor $(if ($filesFailedCount -gt 0) { 'Red' } else { 'Gray' })
if (-not $isDryRun) {
  Write-Host ('Space saved     : {0:N2} MB' -f ($totalBytesSaved / 1MB))
}
if ($totalRemovalTally.Count -gt 0) {
  Write-Host 'Keys removed    :'
  $totalRemovalTally.GetEnumerator() | Sort-Object Name | ForEach-Object {
    Write-Host "    $($_.Name): $($_.Value)"
  }
}
Write-Host ('Elapsed         : {0:N1} s' -f $stopwatch.Elapsed.TotalSeconds)
Write-Host ''