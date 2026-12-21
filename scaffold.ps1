# scaffold.ps1 - add GLB model(s) to the gallery. Windows PowerShell 5.1. Pure ASCII.
#
# Usage:
#   1. Copy one or more .glb files into THIS folder (the project root).
#   2. Run:  .\scaffold.ps1
#      or:  .\scaffold.ps1 -NoPrompt     (skip name/tag prompts)
#
# What it does:
#   - moves each .glb from the project root into models\<model-id>\
#   - refreshes models.json (keeps existing names, rotations and tags;
#     new models get the default rotation [-90, 0, 120])
#   - prompts for a display name and hashtags on:
#       * every model that was just added (display name + tags)
#       * every model that does not have a "tags" field yet
#     the list of existing gallery names is shown first; duplicate names
#     AND duplicate folder slugs are rejected and re-prompted
#   - if a name is entered, the model's folder AND its .glb file are
#     renamed to the slugified name (spaces -> '-', lowercase). Blank
#     input keeps the auto-generated name/folder.
#   - renders models\<model-id>\thumb.jpg for every model that needs one
#     (first loaded view, default rotation) using headless Chrome/Edge
#
# What it does NOT do: it never writes index.html, css\, js\, package.json,
# README.md or any other site file, so your fixes are never overwritten.
# Safe to run any number of times.
param(
    [switch]$NoPrompt
)

$ErrorActionPreference = 'Stop'
[Environment]::CurrentDirectory = $PWD.Path

$DEFAULT_ROTATION = @(-90, 0, 120)

function Write-Utf8NoBom {
    param([string]$Path, [string]$Content)
    $fullPath = Join-Path $PWD.Path $Path
    $dir = [System.IO.Path]::GetDirectoryName($fullPath)
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($fullPath, $Content, [System.Text.UTF8Encoding]::new($false))
}

function Normalize-Tag {
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    $t = $Raw.Trim().TrimStart('#').ToLowerInvariant()
    $t = $t -replace '\s+', '-'
    $t = $t -replace '[^a-z0-9_-]', ''
    if ([string]::IsNullOrWhiteSpace($t)) { return $null }
    return $t
}

# Slug used for folder names and .glb file names:
#   "Golden Cat" -> "golden-cat"
#   "  my  Model!! " -> "my-model"
function ConvertTo-Slug {
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    $s = $Raw.Trim().ToLowerInvariant()
    $s = $s -replace '[^a-z0-9]+', '-'
    $s = $s.Trim('-')
    if ([string]::IsNullOrWhiteSpace($s)) { return $null }
    return $s
}

if (-not (Test-Path -LiteralPath "index.html")) {
    Write-Host "ERROR: index.html not found in $(Get-Location)."
    Write-Host "Run this script from the project root (the folder that contains index.html)."
    exit 1
}

New-Item -ItemType Directory -Path "models" -Force | Out-Null

# ---- 1. Move .glb files from the project root into models\<id>\ ---------
$rootGlbs = @(Get-ChildItem -Path . -Filter *.glb -File -ErrorAction SilentlyContinue)
$moved = 0
$newModelIds = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($glb in $rootGlbs) {
    $basename = $glb.BaseName
    $modelId  = ConvertTo-Slug $basename
    if (-not $modelId) { $modelId = 'model' }

    $targetDir = Join-Path "models" $modelId
    $existing  = @()
    if (Test-Path -LiteralPath $targetDir) {
        $existing = @(Get-ChildItem -Path $targetDir -Filter *.glb -File -ErrorAction SilentlyContinue)
    }
    if ($existing.Count -gt 0) {
        Write-Host "SKIPPED $($glb.Name): models\$modelId already contains $($existing[0].Name)."
        Write-Host "        Rename your file, or run .\remove-model.ps1 $modelId first."
        continue
    }

    New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
    Move-Item -LiteralPath $glb.FullName -Destination (Join-Path $targetDir $glb.Name)
    Write-Host "Moved $($glb.Name)  ->  models\$modelId\$($glb.Name)"
    [void]$newModelIds.Add($modelId)
    $moved++
}

if ($rootGlbs.Count -eq 0) {
    Write-Host "No .glb files in the project root. Refreshing models.json from models\ only."
}

# ---- 2. Refresh models.json --------------------------------------------
$nodeOk       = $null -ne (Get-Command node -ErrorAction SilentlyContinue)
$manifestTool = Test-Path -LiteralPath "scripts\build-manifest.mjs"

if ($nodeOk -and $manifestTool) {
    Write-Host "Running node scripts/build-manifest.mjs ..."
    node scripts/build-manifest.mjs
} else {
    Write-Host "node or scripts\build-manifest.mjs not found - generating models.json by hand."
    $stamp = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

    $prev = @{}
    if (Test-Path -LiteralPath "models.json") {
        try {
            $old = Get-Content "models.json" -Raw | ConvertFrom-Json
            foreach ($m in @($old.models)) {
                if ($m -and $m.id) { $prev[$m.id] = $m }
            }
        } catch {}
    }

    $entries = @()
    foreach ($d in @(Get-ChildItem "models" -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $glbFile = @(Get-ChildItem $d.FullName -Filter *.glb -File -ErrorAction SilentlyContinue) |
                   Select-Object -First 1
        if (-not $glbFile) { continue }

        $p   = $prev[$d.Name]
        $rot = $DEFAULT_ROTATION
        if ($p -and $p.rotation) { $rot = @($p.rotation | ForEach-Object { [int]$_ }) }
        $nm  = (Get-Culture).TextInfo.ToTitleCase(($d.Name -replace '[-_]+', ' '))
        if ($p -and $p.name) { $nm = [string]$p.name }

        $entry = [pscustomobject]@{
            id       = $d.Name
            name     = $nm
            url      = "models/" + [uri]::EscapeDataString($d.Name) + "/" + [uri]::EscapeDataString($glbFile.Name)
            rotation = $rot
        }
        # Preserve tags across runs (fix: original fallback lost them).
        if ($p -and ($null -ne $p.tags)) {
            $entry | Add-Member -NotePropertyName tags -NotePropertyValue @($p.tags) -Force
        }
        $entries += $entry
    }

    if ($entries.Count -eq 0) {
        $json = "{`n  `"generatedAt`": `"$stamp`",`n  `"models`": []`n}`n"
    } else {
        $manifest = [pscustomobject]@{ generatedAt = $stamp; models = $entries }
        $json = ($manifest | ConvertTo-Json -Depth 10) + "`n"
    }
    Write-Utf8NoBom "models.json" $json
    Write-Host "Wrote models.json with $($entries.Count) model(s)."
}

# ---- 3. Prompt for display name and/or tags ----------------------------
# Reads models.json, asks for a display name on every model that is new or
# untagged (showing the existing names first, and re-asking on duplicates),
# and asks for hashtags on every model without a "tags" field. When a name
# is entered, the model's folder and .glb file are renamed to the slugified
# name (spaces -> '-', lowercase).
if (Test-Path -LiteralPath "models.json") {
    try {
        $raw  = Get-Content "models.json" -Raw
        $data = $raw | ConvertFrom-Json

        # lowercased display name -> owning model id
        $existingNames = @{}
        # lowercased id/slug     -> owning model id (set for collision checks)
        $existingIds = @{}
        foreach ($m in @($data.models)) {
            if ($null -eq $m) { continue }
            if ($m.name) { $existingNames[([string]$m.name).ToLowerInvariant()] = [string]$m.id }
            if ($m.id)   { $existingIds[([string]$m.id).ToLowerInvariant()]     = [string]$m.id }
        }

        # Models that need a prompt: new this run, or missing tags.
        $modelsToPrompt = @()
        foreach ($m in @($data.models)) {
            if ($null -eq $m) { continue }
            $isNew    = $newModelIds.Contains([string]$m.id)
            $untagged = ($null -eq $m.tags)
            if ($isNew -or $untagged) {
                $modelsToPrompt += [pscustomobject]@{
                    Model      = $m
                    PromptTags = $untagged
                }
            }
        }

        if ($modelsToPrompt.Count -gt 0) {
            if ($NoPrompt) {
                Write-Host ""
                Write-Host "Skipping prompts (-NoPrompt): $($modelsToPrompt.Count) model(s) need attention."
                Write-Host "  - new models keep their auto-generated names"
                Write-Host "  - models without tags stay untagged"
            } else {
                # Show existing names first, so the user can pick something unique.
                Write-Host ""
                Write-Host "Models already in the gallery:"
                $sorted = @($data.models | Where-Object { $_ -and $_.name } |
                            Sort-Object { ([string]$_.name).ToLowerInvariant() })
                if ($sorted.Count -eq 0) {
                    Write-Host "  (none yet)"
                } else {
                    foreach ($m in $sorted) {
                        $marker = if ($newModelIds.Contains([string]$m.id)) { " [NEW]" } else { "" }
                        Write-Host ("  - {0}  [{1}]{2}" -f $m.name, $m.id, $marker)
                    }
                }

                Write-Host ""
                Write-Host "Prompting for $($modelsToPrompt.Count) model(s)."
                Write-Host "  - Name: a display name for the gallery (must be unique)."
                Write-Host "    Leave blank to keep the current auto-generated name."
                Write-Host "    The folder and .glb file will be renamed to match (spaces -> '-')."
                Write-Host "  - Tags: hashtags separated by commas, e.g.: sculpture, artifact, stone"
                Write-Host "    The '#' is optional. Spaces inside a tag become hyphens."
                Write-Host "    Leave blank to mark the model as intentionally untagged."

                foreach ($item in $modelsToPrompt) {
                    $m = $item.Model
                    Write-Host ""
                    Write-Host ("  {0}   [{1}]" -f $m.name, $m.id)

                    # --- name prompt (with duplicate re-prompt) ---
                    $chosenName = [string]$m.name
                    $chosenSlug = $null   # $null = no rename
                    while ($true) {
                        $inputName = Read-Host "    Name (blank = keep '$($m.name)')"
                        if ([string]::IsNullOrWhiteSpace($inputName)) {
                            $chosenName = [string]$m.name
                            $chosenSlug = $null
                            break
                        }
                        $candidate = $inputName.Trim()
                        $candLower = $candidate.ToLowerInvariant()

                        # Duplicate display name (case-insensitive) belonging to a different model?
                        if ($existingNames.ContainsKey($candLower) -and
                            $existingNames[$candLower] -ne [string]$m.id) {
                            Write-Host ("    -> '{0}' is already used by model '{1}'. Try again." -f $candidate, $existingNames[$candLower])
                            continue
                        }

                        # Slug usable + not used by a different model?
                        $slug = ConvertTo-Slug $candidate
                        if (-not $slug) {
                            Write-Host ("    -> '{0}' has no usable characters for a folder name. Try again." -f $candidate)
                            continue
                        }
                        if ($existingIds.ContainsKey($slug) -and $existingIds[$slug] -ne [string]$m.id) {
                            Write-Host ("    -> folder '{0}' is already used by model '{1}'. Try again." -f $slug, $existingIds[$slug])
                            continue
                        }

                        $chosenName = $candidate
                        $chosenSlug = $slug
                        break
                    }

                    # --- apply rename / name change ---
                    $oldId   = [string]$m.id
                    $oldName = [string]$m.name
                    $slugDifferent = ($chosenSlug -and $chosenSlug -ne $oldId)

                    if ($slugDifferent) {
                        # Rename folder + .glb file, then update the manifest entry.
                        $oldDir = Join-Path "models" $oldId
                        $newDir = Join-Path "models" $chosenSlug
                        if (-not (Test-Path -LiteralPath $oldDir)) {
                            Write-Host ("    warning: folder '{0}' not found; skipping rename." -f $oldDir)
                        } elseif (Test-Path -LiteralPath $newDir) {
                            Write-Host ("    warning: folder '{0}' already exists; skipping rename." -f $newDir)
                        } else {
                            try {
                                Rename-Item -LiteralPath $oldDir -NewName $chosenSlug

                                $glbs = @(Get-ChildItem -Path $newDir -Filter *.glb -File -ErrorAction SilentlyContinue)
                                foreach ($g in $glbs) {
                                    $newFileName = "$chosenSlug.glb"
                                    if ($g.Name -ne $newFileName) {
                                        $targetPath = Join-Path $newDir $newFileName
                                        if (Test-Path -LiteralPath $targetPath) {
                                            Write-Host ("    warning: '{0}' already exists; skipping file rename for '{1}'." -f $targetPath, $g.Name)
                                        } else {
                                            Rename-Item -LiteralPath $g.FullName -NewName $newFileName
                                        }
                                    }
                                }

                                # Update model entry + maps.
                                $oldNameLower = $oldName.ToLowerInvariant()
                                if ($existingNames.ContainsKey($oldNameLower) -and $existingNames[$oldNameLower] -eq $oldId) {
                                    [void]$existingNames.Remove($oldNameLower)
                                }
                                [void]$existingIds.Remove($oldId.ToLowerInvariant())

                                $m.id   = $chosenSlug
                                $m.name = $chosenName
                                $m.url  = "models/" + [uri]::EscapeDataString($chosenSlug) + "/" + [uri]::EscapeDataString("$chosenSlug.glb")

                                $existingNames[$chosenName.ToLowerInvariant()] = $chosenSlug
                                $existingIds[$chosenSlug] = $chosenSlug

                                Write-Host ("    -> folder '{0}' -> '{1}', file -> '{1}.glb', name: '{2}'" -f $oldId, $chosenSlug, $chosenName)
                            } catch {
                                Write-Host ("    warning: rename failed: {0}" -f $_)
                            }
                        }
                    } elseif ($chosenName -ne $oldName) {
                        # Slug same as current id: just update the display name.
                        $oldNameLower = $oldName.ToLowerInvariant()
                        if ($existingNames.ContainsKey($oldNameLower) -and $existingNames[$oldNameLower] -eq $oldId) {
                            [void]$existingNames.Remove($oldNameLower)
                        }
                        $m.name = $chosenName
                        $existingNames[$chosenName.ToLowerInvariant()] = $oldId
                        Write-Host ("    -> name: '{0}' -> '{1}'" -f $oldName, $chosenName)
                    }

                    # --- tag prompt (only if the model has no tags yet) ---
                    if ($item.PromptTags) {
                        $raw2 = Read-Host "    #"
                        $tags = @()
                        if (-not [string]::IsNullOrWhiteSpace($raw2)) {
                            $tags = @(
                                $raw2 -split ',' |
                                ForEach-Object { Normalize-Tag $_ } |
                                Where-Object { $_ } |
                                Select-Object -Unique
                            )
                        }
                        $m | Add-Member -NotePropertyName tags -NotePropertyValue $tags -Force
                        if ($tags.Count -gt 0) {
                            Write-Host ("    -> tags: " + ($tags -join ', '))
                        } else {
                            Write-Host "    -> tags: (none)"
                        }
                    }
                }

                $out = ($data | ConvertTo-Json -Depth 10) + "`n"
                Write-Utf8NoBom "models.json" $out
                Write-Host ""
                Write-Host "Updated models.json."
            }
        }
    } catch {
        Write-Host "warning: could not process prompts in models.json: $_"
    }
}

# ---- 4. Render thumbnails: models\<id>\thumb.jpg -----------------------
$thumbTool = Test-Path -LiteralPath "scripts\make-thumbnails.mjs"
if ($nodeOk -and $thumbTool) {
    Write-Host ""
    Write-Host "Rendering thumbnails (headless Chrome/Edge) ..."
    node scripts/make-thumbnails.mjs
    if ($LASTEXITCODE -ne 0) {
        Write-Host "warning: thumbnail rendering reported problems."
        Write-Host "         Models without thumb.jpg show 'No preview' in the gallery."
    }
} else {
    Write-Host "Skipping thumbnails: node or scripts\make-thumbnails.mjs not found."
}

Write-Host ""
Write-Host "Done. Moved $moved file(s)."
Write-Host "Preview:  npm run serve   ->  http://localhost:3000"
Write-Host "Publish:  commit and push (git add -A; git commit -m 'add model'; git push)"
