<#
.SYNOPSIS
    Erstellt ein vollstaendiges, sauberes NiBu-Installations-ZIP.

.DESCRIPTION
    Die Paketliste steht zentral in release-package.json. Das Skript fragt
    interaktiv die Versionsnummer ab, erzeugt daraus den ZIP-Namen sowie eine
    SHA256-Datei und prueft vor dem Packen alle Pflichtbestandteile.

    Beispiele:
      .\build_full_install_zip.ps1
      .\build_full_install_zip.ps1 -Version '2_09'
      .\build_full_install_zip.ps1 -Version '2_09' -DryRun
#>

param(
    [string]$Version,
    [string]$OutDir = "$env:USERPROFILE\Desktop",
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$BaseDir    = Split-Path -Parent $ScriptDir
$ConfigPath = Join-Path $ScriptDir 'release-package.json'

function Get-RelativePath {
    param([string]$FullPath, [string]$RootPath)
    return $FullPath.Substring($RootPath.Length).TrimStart('\')
}

function Test-IsBelowPath {
    param([string]$Path, [string]$ParentPath)
    $parent = $ParentPath.TrimEnd('\')
    return ($Path -eq $parent -or $Path.StartsWith("$parent\", [System.StringComparison]::OrdinalIgnoreCase))
}

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw "Paketdefinition fehlt: $ConfigPath"
}

$Package = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
foreach ($property in @('packageName', 'excludeDirs', 'excludeFiles', 'excludeFilePatterns', 'requiredSourcePaths', 'requiredPackagePaths', 'generatedFiles')) {
    if ($null -eq $Package.$property) {
        throw "release-package.json: Eigenschaft '$property' fehlt."
    }
}

Write-Host '=== NiBu Photobooth - Full Install ZIP Builder ===' -ForegroundColor Cyan
Write-Host "Quellordner: $BaseDir"
Write-Host "Paketliste:  $ConfigPath"
Write-Host ''

if (-not $Version) {
    $Version = Read-Host 'Versionsnummer eingeben (z. B. 2_09)'
}
if ([string]::IsNullOrWhiteSpace($Version)) {
    throw 'Keine Versionsnummer angegeben.'
}
if ($Version -notmatch '^[0-9A-Za-z][0-9A-Za-z._-]*$') {
    throw "Ungueltige Versionsnummer '$Version'. Erlaubt sind Buchstaben, Ziffern, Punkt, Unterstrich und Bindestrich."
}

if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = "$env:USERPROFILE\Desktop"
}

$DateStr = Get-Date -Format 'dd_MM_yyyy'
$ZipName = '{0}_v{1}_{2}.zip' -f $Package.packageName, $Version, $DateStr
$ZipPath = Join-Path $OutDir $ZipName

Write-Host 'Baue CameraBridgeCli...' -ForegroundColor Yellow
$CliProjectDir = Join-Path $BaseDir 'DEV\CameraBridgeCli'
$CliPublishDir = Join-Path $CliProjectDir 'bin\Release\net8.0\win-x64\publish'
& dotnet publish $CliProjectDir -c Release -r win-x64 --self-contained false -o $CliPublishDir
if ($LASTEXITCODE -ne 0) {
    throw 'dotnet publish fuer CameraBridgeCli ist fehlgeschlagen.'
}
$CliTargetDir = Join-Path $BaseDir 'booth\tools\camerabridge\Cli'
if (-not (Test-Path -LiteralPath $CliTargetDir)) {
    New-Item -ItemType Directory -Path $CliTargetDir -Force | Out-Null
}
Copy-Item -LiteralPath (Join-Path $CliPublishDir 'CameraBridgeCli.exe') -Destination $CliTargetDir -Force

# Vor dem Kopieren pruefen, ob alle fuer eine Neuinstallation benoetigten
# Originaldateien vorhanden sind. So entsteht nie unbemerkt ein halbfertiges ZIP.
$MissingSourcePaths = @(
    $Package.requiredSourcePaths | Where-Object {
        -not (Test-Path -LiteralPath (Join-Path $BaseDir $_))
    }
)
if ($MissingSourcePaths.Count -gt 0) {
    throw ("Release kann nicht gebaut werden. Fehlende Pflichtdatei(en):`n - " + ($MissingSourcePaths -join "`n - "))
}

$PortReplacements = @{
    '__CADDY_PORT__'  = [string]$Package.defaultPorts.caddy
    '__PHP_PORT__'    = [string]$Package.defaultPorts.php
    '__BRIDGE_PORT__' = [string]$Package.defaultPorts.bridge
    '__PY_PORT__'     = [string]$Package.defaultPorts.python
}

$ExcludeDirsFull  = @($Package.excludeDirs | ForEach-Object { (Join-Path $BaseDir $_).TrimEnd('\') })
$ExcludeFilesFull = @($Package.excludeFiles | ForEach-Object { Join-Path $BaseDir $_ })

function Add-PackagedFiles {
    param([string]$DirectoryPath)

    try {
        $items = Get-ChildItem -LiteralPath $DirectoryPath -Force -ErrorAction Stop
    }
    catch {
        [void]$script:UnreadableDirectories.Add("$DirectoryPath ($($_.Exception.Message))")
        return
    }

    foreach ($item in $items) {
        if ($item.PSIsContainer) {
            $directoryIsExcluded = $false
            foreach ($excludedDir in $ExcludeDirsFull) {
                if (Test-IsBelowPath -Path $item.FullName -ParentPath $excludedDir) {
                    $directoryIsExcluded = $true
                    break
                }
            }
            if ($directoryIsExcluded) {
                $script:SkippedCount++
                continue
            }
            Add-PackagedFiles -DirectoryPath $item.FullName
            continue
        }

        if ($ExcludeFilesFull -contains $item.FullName) {
            $script:SkippedCount++
            continue
        }
        $matchesPattern = $false
        foreach ($pattern in $Package.excludeFilePatterns) {
            if ($item.Name -like $pattern) {
                $matchesPattern = $true
                break
            }
        }
        if ($matchesPattern) {
            $script:SkippedCount++
            continue
        }
        [void]$SelectedFiles.Add($item)
    }
}

Write-Host 'Sammle Dateien...' -ForegroundColor Yellow
$SelectedFiles = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
$UnreadableDirectories = [System.Collections.Generic.List[string]]::new()
$SkippedCount = 0
Add-PackagedFiles -DirectoryPath $BaseDir

if ($UnreadableDirectories.Count -gt 0) {
    throw ("Release wird nicht unvollstaendig erstellt. Keine Leseberechtigung fuer:`n - " + ($UnreadableDirectories -join "`n - "))
}

$SelectedSizeMb = [Math]::Round((($SelectedFiles | Measure-Object -Property Length -Sum).Sum / 1MB), 1)
Write-Host ("  {0} Dateien ({1} MB) werden eingepackt, {2} uebersprungen." -f $SelectedFiles.Count, $SelectedSizeMb, $SkippedCount) -ForegroundColor Green
Write-Host "  Ausgabedatei: $ZipPath"

if ($DryRun) {
    Write-Host ''
    Write-Host '=== DRY RUN: Es wurde kein ZIP erstellt. ===' -ForegroundColor Cyan
    Write-Host 'Pflichtdateien und Paketliste sind in Ordnung.'
    return
}

if (-not (Test-Path -LiteralPath $OutDir)) {
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}

$StagingDir = Join-Path ([System.IO.Path]::GetTempPath()) ("nibu_build_staging_{0}" -f [System.Guid]::NewGuid())
New-Item -ItemType Directory -Path $StagingDir -Force | Out-Null

try {
    Write-Host 'Kopiere nach Staging-Ordner...' -ForegroundColor Yellow
    foreach ($item in $SelectedFiles) {
        $relativePath = Get-RelativePath -FullPath $item.FullName -RootPath $BaseDir
        $destination = Join-Path $StagingDir $relativePath
        $destinationDir = Split-Path -Parent $destination
        if (-not (Test-Path -LiteralPath $destinationDir)) {
            New-Item -ItemType Directory -Path $destinationDir -Force | Out-Null
        }
        Copy-Item -LiteralPath $item.FullName -Destination $destination -Force
    }

    # Aus den portablen Templates werden die drei Dateien erzeugt, die die
    # Vollinstallation beim ersten Start erwartet. Die Werte stehen ebenfalls
    # zentral in release-package.json und koennen dort geaendert werden.
    foreach ($generatedFile in $Package.generatedFiles) {
        $sourcePath = Join-Path $BaseDir $generatedFile.source
        $destinationPath = Join-Path $StagingDir $generatedFile.destination
        $content = Get-Content -LiteralPath $sourcePath -Raw
        foreach ($token in $PortReplacements.Keys) {
            $content = $content.Replace($token, $PortReplacements[$token])
        }
        foreach ($replacement in $generatedFile.replacements.PSObject.Properties) {
            $content = $content.Replace($replacement.Name, [string]$replacement.Value)
        }
        $destinationDir = Split-Path -Parent $destinationPath
        if (-not (Test-Path -LiteralPath $destinationDir)) {
            New-Item -ItemType Directory -Path $destinationDir -Force | Out-Null
        }
        [System.IO.File]::WriteAllText($destinationPath, $content, [System.Text.UTF8Encoding]::new($false))
    }

    $MissingPackagePaths = @(
        $Package.requiredPackagePaths | Where-Object {
            -not (Test-Path -LiteralPath (Join-Path $StagingDir $_))
        }
    )
    if ($MissingPackagePaths.Count -gt 0) {
        throw ("Interne Paketpruefung fehlgeschlagen. Fehlende Datei(en):`n - " + ($MissingPackagePaths -join "`n - "))
    }

    $manifestLines = @(
        'NiBu Photobooth - Release Manifest'
        "Version: $Version"
        "Erstellt: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss K')"
        "ZIP-Datei: $ZipName"
        ''
        'Die Paketregeln stehen im Quellprojekt in launcher\release-package.json.'
        'Lokale Konfigurationen, Events, Fotos, Logs, Dumps und Debug-Dateien wurden bewusst nicht uebernommen.'
    )
    [System.IO.File]::WriteAllLines((Join-Path $StagingDir 'RELEASE_MANIFEST.txt'), $manifestLines, [System.Text.UTF8Encoding]::new($false))

    if (Test-Path -LiteralPath $ZipPath) {
        Remove-Item -LiteralPath $ZipPath -Force
    }

    Write-Host "Erzeuge ZIP: $ZipPath" -ForegroundColor Yellow
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory(
        $StagingDir,
        $ZipPath,
        [System.IO.Compression.CompressionLevel]::Optimal,
        $false
    )

    Write-Host 'Berechne SHA256...' -ForegroundColor Yellow
    $hash = Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256
    $shaPath = "$ZipPath.sha256.txt"
    "{0}  {1}" -f $hash.Hash, $ZipName | Out-File -LiteralPath $shaPath -Encoding ascii -NoNewline
    $sizeMb = [Math]::Round((Get-Item -LiteralPath $ZipPath).Length / 1MB, 1)

    Write-Host ''
    Write-Host '=== FERTIG ===' -ForegroundColor Cyan
    Write-Host "ZIP:     $ZipPath ($sizeMb MB)"
    Write-Host "SHA256:  $shaPath"
    Write-Host "Hash:    $($hash.Hash)"
}
finally {
    if (Test-Path -LiteralPath $StagingDir) {
        Remove-Item -LiteralPath $StagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
