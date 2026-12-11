<# Builds one architecture-specific NiBu Linux installation ZIP. #>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('amd64', 'arm64')]
    [string]$Architecture,
    [string]$Version = 'dryrun',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$BaseDir = Split-Path -Parent $ScriptDir
$ConfigPath = Join-Path $ScriptDir 'release-package-linux.json'
$Package = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json

function Get-RelativePath {
    param([string]$FullPath)
    $FullPath.Substring($BaseDir.Length).TrimStart('\')
}

function Test-IsBelowPath {
    param([string]$Path, [string]$ParentPath)
    $parent = $ParentPath.TrimEnd('\')
    $Path -eq $parent -or $Path.StartsWith("$parent\", [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-FlatLauncherScript {
@'
#!/bin/bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
if [[ ! -x $root/nibu-launcher ]]; then
    printf 'Launcher fehlt: %s/nibu-launcher\n' "$root" >&2
    exit 1
fi

export NIBU_LAUNCHER_ENTRY="$root/start_launcher.sh"
if [[ -f $root/lib/libQt6Core.so.6 ]]; then
    if [[ ${1:-} != --config && ! -d $root/plugins/platforms ]]; then
        printf 'Qt-Plattformplugins fehlen unter %s/plugins/platforms.\n' "$root" >&2
        exit 1
    fi
    export NIBU_ORIGINAL_LD_LIBRARY_PATH=${LD_LIBRARY_PATH-}
    export NIBU_ORIGINAL_QT_PLUGIN_PATH=${QT_PLUGIN_PATH-}
    export NIBU_QT_PLUGIN_DIR="$root/plugins"
    export LD_LIBRARY_PATH="$root/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export QT_PLUGIN_PATH="$NIBU_QT_PLUGIN_DIR"
fi

exec "$root/nibu-launcher" "$@"
'@
}

$architectureData = @{
    amd64 = @{
        LauncherRoot = 'launcher\linux-amd64'; LauncherBinary = 'nibu-launcher_amd'
        LauncherLibrary = 'amd'; Caddy = 'caddy_amd'; PythonRuntime = 'python_linux_amd64'
        BridgeRuntime = 'linux-x64'
    }
    arm64 = @{
        LauncherRoot = 'launcher\linux-arm64'; LauncherBinary = 'nibu-launcher_arm'
        LauncherLibrary = 'arm'; Caddy = 'caddy_arm'; PythonRuntime = 'python_linux_arm64'
        BridgeRuntime = 'linux-arm64'
    }
}
$Target = $architectureData[$Architecture]

foreach ($path in @($Package.requiredCommonSourcePaths) + @($Package.requiredArchitectureSourcePaths.$Architecture)) {
    if (-not (Test-Path -LiteralPath (Join-Path $BaseDir $path))) {
        throw "Release kann nicht gebaut werden. Fehlende Pflichtquelle: $path"
    }
}

$ExcludeDirsFull = @($Package.excludeDirs | ForEach-Object { (Join-Path $BaseDir $_).TrimEnd('\') })
$foreignPythonRuntime = if ($Architecture -eq 'amd64') { 'python_linux_arm64' } else { 'python_linux_amd64' }
$ExcludeDirsFull += (Join-Path $BaseDir "booth\tools\python_portable\$foreignPythonRuntime")
$ExcludeFilesFull = @($Package.excludeFiles | ForEach-Object { Join-Path $BaseDir $_ })
$SelectedFiles = [System.Collections.Generic.List[object]]::new()
$SelectedPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$SkippedCount = 0

function Add-SelectedFile {
    param([System.IO.FileInfo]$Source, [string]$PackagePath)
    $normalized = $PackagePath.Replace('/', '\').TrimStart('\')
    if (-not $SelectedPaths.Add($normalized)) { throw "Doppelter Paketpfad: $normalized" }
    [void]$SelectedFiles.Add([PSCustomObject]@{ Source = $Source; PackagePath = $normalized; Content = $null })
}

function Add-PackagedFiles {
    param([string]$DirectoryPath)
    foreach ($item in Get-ChildItem -LiteralPath $DirectoryPath -Force) {
        if ($item.PSIsContainer) {
            if (@($ExcludeDirsFull | Where-Object { Test-IsBelowPath -Path $item.FullName -ParentPath $_ }).Count) {
                $script:SkippedCount++
                continue
            }
            Add-PackagedFiles -DirectoryPath $item.FullName
            continue
        }
        if ($ExcludeFilesFull -contains $item.FullName -or @($Package.excludeFilePatterns | Where-Object { $item.Name -like $_ }).Count) {
            $script:SkippedCount++
            continue
        }
        Add-SelectedFile -Source $item -PackagePath (Get-RelativePath -FullPath $item.FullName)
    }
}

function Add-MappedDirectory {
    param([string]$SourceDirectory, [string]$PackageDirectory)
    Get-ChildItem -LiteralPath $SourceDirectory -File -Recurse -Force | ForEach-Object {
        $relative = $_.FullName.Substring($SourceDirectory.Length).TrimStart('\')
        Add-SelectedFile -Source $_ -PackagePath (Join-Path $PackageDirectory $relative)
    }
}

Write-Host "=== NiBu Linux $Architecture Release Builder ===" -ForegroundColor Cyan
Write-Host 'Sammle gemeinsame Linux-Dateien...' -ForegroundColor Yellow
Add-PackagedFiles -DirectoryPath $BaseDir

# Architekturspezifische Quellen werden bewusst in neutrale Laufzeitpfade kopiert.
Add-SelectedFile -Source (Get-Item -LiteralPath (Join-Path $BaseDir $Target.Caddy)) -PackagePath 'caddy'
Add-SelectedFile -Source (Get-Item -LiteralPath (Join-Path $BaseDir (Join-Path $Target.LauncherRoot $Target.LauncherBinary))) -PackagePath 'nibu-launcher'
Add-MappedDirectory -SourceDirectory (Join-Path $BaseDir (Join-Path $Target.LauncherRoot (Join-Path 'lib' $Target.LauncherLibrary))) -PackageDirectory 'lib'
Add-MappedDirectory -SourceDirectory (Join-Path $BaseDir (Join-Path $Target.LauncherRoot (Join-Path 'plugins' $Target.LauncherLibrary))) -PackageDirectory 'plugins'
foreach ($component in @('APIServer', 'Worker', 'Cli')) {
    Add-MappedDirectory -SourceDirectory (Join-Path $BaseDir "booth\tools\camerabridge_linux\$component\$($Target.BridgeRuntime)") -PackageDirectory "booth\tools\camerabridge\$component"
}
$flatLauncher = [PSCustomObject]@{ Source = $null; PackagePath = 'start_launcher.sh'; Content = Get-FlatLauncherScript }
if (-not $SelectedPaths.Add($flatLauncher.PackagePath)) { throw 'Doppelter Paketpfad: start_launcher.sh' }
[void]$SelectedFiles.Add($flatLauncher)

$packagePaths = @($SelectedFiles | ForEach-Object { $_.PackagePath })
foreach ($path in $Package.requiredPackagePaths) {
    if (-not @($packagePaths | Where-Object { $_ -eq $path -or $_.StartsWith("$path\", [System.StringComparison]::OrdinalIgnoreCase) }).Count) {
        throw "Pfad fehlt im Paket: $path"
    }
}

$forbidden = if ($Architecture -eq 'amd64') { @('python_linux_arm64', 'linux-arm64', 'nibu-launcher_arm', 'caddy_arm') } else { @('python_linux_amd64', 'linux-x64', 'nibu-launcher_amd', 'caddy_amd') }
foreach ($token in $forbidden) {
    if (@($packagePaths | Where-Object { $_ -like "*$token*" }).Count) { throw "Fremde Architektur im Paketpfad: $token" }
}
if (@($packagePaths | Where-Object { $_ -match '^(lib|plugins)\\(amd|arm)(\\|$)' }).Count) {
    throw 'Launcher-Paket enthält noch einen Architektur-Zwischenordner unter lib oder plugins.'
}
if (@($packagePaths | Where-Object { $_ -match '(?i)\.exe$|(?i)\.dll$|(?i)webview2' }).Count) {
    throw 'Windows-Datei im Linux-Paket ausgewählt.'
}

$sizeBytes = ($SelectedFiles | Where-Object { $null -ne $_.Source } | ForEach-Object { $_.Source.Length } | Measure-Object -Sum).Sum
$sizeMb = [Math]::Round(($sizeBytes / 1MB), 1)
Write-Host ("  {0} Dateien ({1} MB) werden eingepackt, {2} uebersprungen." -f $SelectedFiles.Count, $sizeMb, $SkippedCount) -ForegroundColor Green
Write-Host "  Architektur: $Architecture"
Write-Host "  Python: booth\\tools\\python_portable\\$($Target.PythonRuntime)"
Write-Host '  Launcher: nibu-launcher, lib/, plugins/ (ohne Architektur-Zwischenordner)'

if ($DryRun) {
    Write-Host '=== DRY RUN: Es wurde kein ZIP erstellt. ===' -ForegroundColor Cyan
    return
}

if ($Version -notmatch '^[0-9A-Za-z][0-9A-Za-z._-]*$') { throw "Ungueltige Versionsnummer '$Version'." }
$outDir = Join-Path $ScriptDir (Join-Path 'Release' $Architecture)
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$zipPath = Join-Path $outDir ('{0}_{1}_v{2}_{3}.zip' -f $Package.packageName, $Architecture, $Version, (Get-Date -Format 'dd_MM_yyyy'))
Add-Type -AssemblyName System.IO.Compression.FileSystem
$stream = [System.IO.File]::Open($zipPath, [System.IO.FileMode]::Create)
try {
    $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create, $false)
    try {
        foreach ($item in $SelectedFiles) {
            $entry = $archive.CreateEntry($item.PackagePath.Replace('\', '/'), [System.IO.Compression.CompressionLevel]::Optimal)
            $isExecutable = $item.PackagePath -match '\.sh$|^(start_launcher\.sh|nibu-launcher|caddy)$|camerabridge/(APIServer/Photobox\.Bridge\.ApiServer|Worker/CameraWorker|Cli/CameraBridgeCli)|python_linux_(amd64|arm64)/bin/'
            $entry.ExternalAttributes = if ($isExecutable) { 0x81ED0000 } else { 0x81A40000 }
            $entryStream = $entry.Open()
            try {
                if ($null -ne $item.Source) { $sourceStream = $item.Source.OpenRead(); try { $sourceStream.CopyTo($entryStream) } finally { $sourceStream.Dispose() } }
                else { $writer = [System.IO.StreamWriter]::new($entryStream, [System.Text.UTF8Encoding]::new($false)); try { $writer.Write($item.Content) } finally { $writer.Dispose() } }
            } finally { $entryStream.Dispose() }
        }
    } finally { $archive.Dispose() }
} finally { $stream.Dispose() }
Write-Host "ZIP erstellt: $zipPath" -ForegroundColor Green
