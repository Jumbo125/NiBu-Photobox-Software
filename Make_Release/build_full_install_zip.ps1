<# Builds a clean, complete NiBu installation ZIP from release-package.json. #>
param(
    [string]$Version,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$BaseDir = Split-Path -Parent $ScriptDir
$ConfigPath = Join-Path $ScriptDir 'release-package.json'

function Get-RelativePath {
    param([string]$FullPath)
    return $FullPath.Substring($BaseDir.Length).TrimStart('\')
}

function Test-IsBelowPath {
    param([string]$Path, [string]$ParentPath)
    $parent = $ParentPath.TrimEnd('\')
    return $Path -eq $parent -or $Path.StartsWith("$parent\", [System.StringComparison]::OrdinalIgnoreCase)
}

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw "Paketdefinition fehlt: $ConfigPath"
}
# release-package.json is UTF-8 and contains directory names with umlauts
# (for example booth_alt_nicht_ändern).  Windows PowerShell 5.1 otherwise
# reads it as the active ANSI code page and would fail to exclude that folder.
$Package = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
foreach ($property in @('packageName', 'defaultPorts', 'excludeDirs', 'excludeFiles', 'excludeFilePatterns', 'forbiddenPackagePaths', 'packagePathMappings', 'includeFiles', 'requiredSourcePaths', 'requiredPackagePaths', 'generatedFiles')) {
    if ($null -eq $Package.$property) { throw "release-package.json: Eigenschaft '$property' fehlt." }
}

Write-Host '=== NiBu Photobooth - Full Install ZIP Builder ===' -ForegroundColor Cyan
Write-Host "Quellordner: $BaseDir"
Write-Host "Paketliste:  $ConfigPath"

if (-not $Version) { $Version = Read-Host 'Versionsnummer eingeben (z. B. 2_10)' }
if ([string]::IsNullOrWhiteSpace($Version)) { throw 'Keine Versionsnummer angegeben.' }
if ($Version -notmatch '^[0-9A-Za-z][0-9A-Za-z._-]*$') { throw "Ungueltige Versionsnummer '$Version'." }
$OutDir = Join-Path (Join-Path $ScriptDir 'Release') $Version

$DateStr = Get-Date -Format 'dd_MM_yyyy'
$ZipName = '{0}_v{1}_{2}.zip' -f $Package.packageName, $Version, $DateStr
$ZipPath = Join-Path $OutDir $ZipName

$missingSource = @($Package.requiredSourcePaths | Where-Object { -not (Test-Path -LiteralPath (Join-Path $BaseDir $_)) })
if ($missingSource.Count) {
    throw ("Release kann nicht gebaut werden. Fehlende Pflichtdatei(en):`n - " + ($missingSource -join "`n - "))
}

$PortReplacements = @{
    '__CADDY_PORT__' = [string]$Package.defaultPorts.caddy
    '__BRIDGE_PORT__' = [string]$Package.defaultPorts.bridge
    '__PY_PORT__' = [string]$Package.defaultPorts.python
    '__WATCHDOG_PORT__' = [string]$Package.defaultPorts.watchdog
}
$ExcludeDirsFull = @($Package.excludeDirs | ForEach-Object { (Join-Path $BaseDir $_).TrimEnd('\') })
$ExcludeFilesFull = @($Package.excludeFiles | ForEach-Object { Join-Path $BaseDir $_ })
$ForbiddenPackagePaths = @($Package.forbiddenPackagePaths | ForEach-Object { $_.Replace('/', '\').Trim('\') })
$PackagePathMappings = @($Package.packagePathMappings)
$IncludeFilesFull = @($Package.includeFiles | ForEach-Object { Join-Path $BaseDir $_ })
$SelectedFiles = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
$SelectedFilePaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$UnreadableDirectories = [System.Collections.Generic.List[string]]::new()
$SkippedCount = 0

function Test-IsForbiddenPackagePath {
    param([string]$RelativePath)
    $normalizedPath = $RelativePath.Replace('/', '\').Trim('\')
    foreach ($forbiddenPath in $ForbiddenPackagePaths) {
        if ($normalizedPath -eq $forbiddenPath -or $normalizedPath.StartsWith("$forbiddenPath\", [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Get-PackageRelativePath {
    param([string]$FullPath)
    $relativePath = Get-RelativePath -FullPath $FullPath
    foreach ($mapping in $PackagePathMappings) {
        if ([string]::IsNullOrWhiteSpace($mapping.source) -or [string]::IsNullOrWhiteSpace($mapping.destination)) {
            throw 'release-package.json: Jeder packagePathMappings-Eintrag benoetigt source und destination.'
        }
        $sourcePath = $mapping.source.Replace('/', '\').Trim('\')
        $destinationPath = $mapping.destination.Replace('/', '\').Trim('\')
        if ($relativePath -eq $sourcePath) { return $destinationPath }
        if ($relativePath.StartsWith("$sourcePath\", [System.StringComparison]::OrdinalIgnoreCase)) {
            return (Join-Path $destinationPath $relativePath.Substring($sourcePath.Length).TrimStart('\'))
        }
    }
    return $relativePath
}

function Add-PackagedFiles {
    param([string]$DirectoryPath)
    try { $items = Get-ChildItem -LiteralPath $DirectoryPath -Force -ErrorAction Stop }
    catch {
        [void]$script:UnreadableDirectories.Add("$DirectoryPath ($($_.Exception.Message))")
        return
    }
    foreach ($item in $items) {
        if ($item.PSIsContainer) {
            $excluded = $false
            foreach ($dir in $ExcludeDirsFull) {
                if (Test-IsBelowPath -Path $item.FullName -ParentPath $dir) { $excluded = $true; break }
            }
            if ($excluded) { $script:SkippedCount++; continue }
            Add-PackagedFiles -DirectoryPath $item.FullName
            continue
        }
        if ($ExcludeFilesFull -contains $item.FullName) { $script:SkippedCount++; continue }
        if (@($Package.excludeFilePatterns | Where-Object { $item.Name -like $_ }).Count) { $script:SkippedCount++; continue }
        if ($SelectedFilePaths.Add($item.FullName)) { [void]$SelectedFiles.Add($item) }
    }
}

Write-Host 'Sammle Dateien...' -ForegroundColor Yellow
Add-PackagedFiles -DirectoryPath $BaseDir
foreach ($includeFile in $IncludeFilesFull) {
    if (-not (Test-Path -LiteralPath $includeFile -PathType Leaf)) {
        throw "Explizit einzuschliessende Datei fehlt: $includeFile"
    }
    $item = Get-Item -LiteralPath $includeFile
    if ($SelectedFilePaths.Add($item.FullName)) { [void]$SelectedFiles.Add($item) }
}
if ($UnreadableDirectories.Count) {
    throw ("Release wird nicht unvollstaendig erstellt. Keine Leseberechtigung fuer:`n - " + ($UnreadableDirectories -join "`n - "))
}
$forbiddenSelectedFiles = [System.Collections.Generic.List[string]]::new()
foreach ($item in $SelectedFiles) {
    $relativePath = Get-RelativePath -FullPath $item.FullName
    $packageRelativePath = Get-PackageRelativePath -FullPath $item.FullName
    if ((Test-IsForbiddenPackagePath -RelativePath $relativePath) -or (Test-IsForbiddenPackagePath -RelativePath $packageRelativePath)) {
        [void]$forbiddenSelectedFiles.Add("$relativePath -> $packageRelativePath")
    }
}
if ($forbiddenSelectedFiles.Count) {
    throw ("Release enthaelt ausgeschlossene Linux-Datei(en): " + ($forbiddenSelectedFiles -join '; '))
}
$sizeMb = [Math]::Round((($SelectedFiles | Measure-Object -Property Length -Sum).Sum / 1MB), 1)
Write-Host ("  {0} Dateien ({1} MB) werden eingepackt, {2} uebersprungen." -f $SelectedFiles.Count, $sizeMb, $SkippedCount) -ForegroundColor Green
Write-Host "  Ausgabedatei: $ZipPath"
if ($DryRun) {
    Write-Host '=== DRY RUN: Es wurde kein ZIP erstellt. ===' -ForegroundColor Cyan
    return
}

if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
$StagingDir = Join-Path ([System.IO.Path]::GetTempPath()) ("nibu_build_staging_{0}" -f [System.Guid]::NewGuid())
New-Item -ItemType Directory -Path $StagingDir -Force | Out-Null

try {
    Write-Host 'Kopiere nach Staging-Ordner...' -ForegroundColor Yellow
    $packagedDestinationPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $SelectedFiles) {
        $packageRelativePath = Get-PackageRelativePath -FullPath $item.FullName
        if (-not $packagedDestinationPaths.Add($packageRelativePath)) {
            throw "Mehrere Quelldateien haben dasselbe Paket-Ziel: $packageRelativePath"
        }
        $destination = Join-Path $StagingDir $packageRelativePath
        $destinationDir = Split-Path -Parent $destination
        if (-not (Test-Path -LiteralPath $destinationDir)) { New-Item -ItemType Directory -Path $destinationDir -Force | Out-Null }
        Copy-Item -LiteralPath $item.FullName -Destination $destination -Force
    }

    foreach ($generatedFile in $Package.generatedFiles) {
        if (Test-IsForbiddenPackagePath -RelativePath $generatedFile.destination) {
            throw "Eine generierte Datei liegt in einem fuer Windows ausgeschlossenen Pfad: $($generatedFile.destination)"
        }
        $sourcePath = Join-Path $BaseDir $generatedFile.source
        $destinationPath = Join-Path $StagingDir $generatedFile.destination
        $content = Get-Content -LiteralPath $sourcePath -Raw
        foreach ($token in $PortReplacements.Keys) { $content = $content.Replace($token, $PortReplacements[$token]) }
        foreach ($replacement in $generatedFile.replacements.PSObject.Properties) { $content = $content.Replace($replacement.Name, [string]$replacement.Value) }
        $destinationDir = Split-Path -Parent $destinationPath
        if (-not (Test-Path -LiteralPath $destinationDir)) { New-Item -ItemType Directory -Path $destinationDir -Force | Out-Null }
        [System.IO.File]::WriteAllText($destinationPath, $content, [System.Text.UTF8Encoding]::new($false))
    }

    $missingPackage = @($Package.requiredPackagePaths | Where-Object { -not (Test-Path -LiteralPath (Join-Path $StagingDir $_)) })
    if ($missingPackage.Count) {
        throw ("Interne Paketpruefung fehlgeschlagen. Fehlende Datei(en):`n - " + ($missingPackage -join "`n - "))
    }

    $manifest = @(
        'NiBu Photobooth - Release Manifest'
        "Version: $Version"
        "Erstellt: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss K')"
        "ZIP-Datei: $ZipName"
        ''
        'Lokale Konfigurationen, Events, Fotos, Logs, Dumps und Debug-Dateien wurden bewusst nicht uebernommen.'
        'Die PHP-Laufzeit und die alten PHP-API-Dateien sind nicht Bestandteil dieses PHP-freien Releases.'
    )
    [System.IO.File]::WriteAllLines((Join-Path $StagingDir 'RELEASE_MANIFEST.txt'), $manifest, [System.Text.UTF8Encoding]::new($false))

    if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
    Write-Host "Erzeuge ZIP: $ZipPath" -ForegroundColor Yellow
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($StagingDir, $ZipPath, [System.IO.Compression.CompressionLevel]::Optimal, $false)

    $hash = Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256
    $shaPath = "$ZipPath.sha256.txt"
    "{0}  {1}" -f $hash.Hash, $ZipName | Out-File -LiteralPath $shaPath -Encoding ascii -NoNewline
    $zipSizeMb = [Math]::Round((Get-Item -LiteralPath $ZipPath).Length / 1MB, 1)
    Write-Host '=== FERTIG ===' -ForegroundColor Cyan
    Write-Host "ZIP:     $ZipPath ($zipSizeMb MB)"
    Write-Host "SHA256:  $shaPath"
    Write-Host "Hash:    $($hash.Hash)"
}
finally {
    if (Test-Path -LiteralPath $StagingDir) { Remove-Item -LiteralPath $StagingDir -Recurse -Force -ErrorAction SilentlyContinue }
}
