<#
.SYNOPSIS
  Builds index.json for the mod manager from a balatro-mod-index checkout.

.DESCRIPTION
  Reads every mods/<id>/ folder (meta.json, description.md, thumbnail.jpg) and
  writes one index.json the app downloads instead of the old BMI API server.

  Output shape:
    { "count": N, "mods": [ { "id", "meta", "description", "thumbnail_url"?, "updated_at"? } ] }

  "meta" is the mod's meta.json, normalized to strict JSON. "thumbnail_url" is relative to the
  repo root and only present when the mod has a thumbnail.jpg.

  Works in Windows PowerShell 5.1 and PowerShell 7 (GitHub Actions: shell: pwsh).

.EXAMPLE
  ./build-index.ps1 -RepoRoot . -Output index.json
#>
param(
    [string]$RepoRoot = ".",
    [string]$Output = "index.json"
)

$ErrorActionPreference = "Stop"

function ConvertTo-JsonString([string]$Value) {
    if ($null -eq $Value) { return "null" }
    return (ConvertTo-Json -InputObject $Value -Compress)
}

$repo = (Resolve-Path $RepoRoot).Path
$modsDir = Join-Path $repo "mods"
if (-not (Test-Path $modsDir -PathType Container)) {
    throw "No mods/ folder found under $repo"
}

$haveGit = $null -ne (Get-Command git -ErrorAction SilentlyContinue)
$entries = New-Object System.Collections.Generic.List[string]
$skipped = 0

foreach ($dir in (Get-ChildItem $modsDir -Directory | Sort-Object Name)) {
    $id = $dir.Name
    $metaPath = Join-Path $dir.FullName "meta.json"
    if (-not (Test-Path $metaPath)) {
        Write-Warning "Skipping ${id}: no meta.json"
        $skipped++
        continue
    }

    $metaRaw = [IO.File]::ReadAllText($metaPath).Trim()
    try {
        $meta = $metaRaw | ConvertFrom-Json
    } catch {
        Write-Warning "Skipping ${id}: meta.json is not valid JSON ($($_.Exception.Message))"
        $skipped++
        continue
    }
    if ($meta -isnot [pscustomobject]) {
        Write-Warning "Skipping ${id}: meta.json is not a JSON object"
        $skipped++
        continue
    }

    $descPath = Join-Path $dir.FullName "description.md"
    $description = if (Test-Path $descPath) { [IO.File]::ReadAllText($descPath) } else { "" }

    # Prefer meta.json's last-updated; fall back to the last git commit touching the folder.
    $updatedAt = $null
    $lastUpdated = $meta.'last-updated'
    if ($lastUpdated -and [int64]$lastUpdated -gt 0) {
        $updatedAt = [int64]$lastUpdated
    } elseif ($haveGit) {
        $ts = (& git -C $repo log -1 --format=%ct -- "mods/$id" 2>$null)
        if ($ts -match '^\d+$') { $updatedAt = [int64]$ts }
    }

    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add('"id":' + (ConvertTo-JsonString $id))
    $parts.Add('"meta":' + ($meta | ConvertTo-Json -Depth 20 -Compress)) # re-serialize: pwsh 7 accepts trailing commas the app rejects
    $parts.Add('"description":' + (ConvertTo-JsonString $description))
    if (Test-Path (Join-Path $dir.FullName "thumbnail.jpg")) {
        $thumb = "mods/" + [Uri]::EscapeDataString($id) + "/thumbnail.jpg"
        $parts.Add('"thumbnail_url":' + (ConvertTo-JsonString $thumb))
    }
    if ($null -ne $updatedAt) {
        $parts.Add('"updated_at":' + $updatedAt)
    }
    $entries.Add('{' + ($parts -join ',') + '}')
}

$json = '{"count":' + $entries.Count + ',"mods":[' + "`n" + ($entries -join ",`n") + "`n]}`n"

# Validate before writing so a bad meta.json can never publish a broken index.
$null = $json | ConvertFrom-Json

$outPath = if ([IO.Path]::IsPathRooted($Output)) { $Output } else { Join-Path $repo $Output }
[IO.File]::WriteAllText($outPath, $json, (New-Object Text.UTF8Encoding $false))
Write-Host "Wrote $($entries.Count) mods to $outPath ($skipped skipped)"
