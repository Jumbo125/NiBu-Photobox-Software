<#
.SYNOPSIS
    Imports a Photobox settings ZIP without requiring the web server.

.DESCRIPTION
    This is intended for first-time restores and disaster recovery.  It uses
    the same allow-list and size limits as /api/settings_import, but works
    directly on the installation directory.

    If an installation has already created its service configuration, the
    service files are deliberately left unchanged by default: paths, ports
    and authentication keys are usually specific to this computer.  Missing
    service files are always restored so that a completely new installation
    can be bootstrapped from a settings backup.  Use -RestoreServiceSettings
    only when those existing files should also be restored from the backup.

.EXAMPLE
    .\import_settings.ps1 -Archive C:\Backup\photobooth-settings.zip

.EXAMPLE
    .\import_settings.ps1 -Archive C:\Backup\photobooth-settings.zip -RestoreServiceSettings
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Archive,

    # Normally this is the booth installation directory beside this script.
    [string]$BaseDir = (Join-Path $PSScriptRoot 'booth'),

    [switch]$RestoreServiceSettings
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$temporaryFiles = New-Object System.Collections.Generic.List[string]
$committed = New-Object System.Collections.Generic.List[object]

$AllowedFiles = @(
    'config/config/config.json',
    'config/config/active_event_config.json',
    'config/config/camera_config.json',
    'config/config/render_config.json',
    'config/config/pythonServerStart_config.json',
    'config/config/print_config.json',
    'tools/python_portable/server_config.json',
    'tools/camerabridge/APIServer/ApiServer_settings.json',
    'tools/camerabridge/Worker/appsettings.json'
)
$ServiceFiles = @(
    'tools/python_portable/server_config.json',
    'tools/camerabridge/APIServer/ApiServer_settings.json',
    'tools/camerabridge/Worker/appsettings.json'
)

$MaxArchiveBytes = 5MB
$MaxSingleFileBytes = 2MB
$MaxTotalBytes = 10MB

function ConvertTo-PlainObject {
    param([AllowNull()]$Value)

    if ($null -eq $Value) {
        return $null
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $result = @{}
        foreach ($property in $Value.PSObject.Properties) {
            $result[$property.Name] = ConvertTo-PlainObject $property.Value
        }
        return $result
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $result = @{}
        foreach ($key in $Value.Keys) {
            $result[[string]$key] = ConvertTo-PlainObject $Value[$key]
        }
        return $result
    }
    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
        return @($Value | ForEach-Object { ConvertTo-PlainObject $_ })
    }
    return $Value
}

function Test-JsonContainer {
    param([AllowNull()]$Value)

    return ($Value -is [System.Collections.IDictionary]) -or
        ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string]))
}

function Merge-ImportedSettings {
    param(
        [AllowNull()]$Current,
        [AllowNull()]$Imported
    )

    if ($Current -is [System.Collections.IDictionary] -and $Imported -is [System.Collections.IDictionary]) {
        $merged = @{}
        foreach ($key in $Current.Keys) {
            $merged[[string]$key] = $Current[$key]
        }
        foreach ($key in $Imported.Keys) {
            $keyName = [string]$key
            if ($merged.ContainsKey($keyName)) {
                $merged[$keyName] = Merge-ImportedSettings $merged[$keyName] $Imported[$key]
            }
            else {
                $merged[$keyName] = $Imported[$key]
            }
        }
        return $merged
    }
    return $Imported
}

function Read-JsonFileForMerge {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return @{}
    }
    try {
        $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        return ConvertTo-PlainObject ($raw | ConvertFrom-Json)
    }
    catch {
        # The validated imported file replaces a malformed local JSON file.
        return @{}
    }
}

function Get-SafeTargetPath {
    param(
        [string]$Root,
        [string]$RelativePath
    )

    $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    $target = [System.IO.Path]::GetFullPath((Join-Path $rootFull ($RelativePath -replace '/', '\\')))
    $prefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar
    if (-not $target.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Ungültiger Zielpfad im Import: $RelativePath"
    }
    return $target
}

try {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $baseFull = [System.IO.Path]::GetFullPath($BaseDir)
    $archiveFull = [System.IO.Path]::GetFullPath($Archive)
    if (-not (Test-Path -LiteralPath $baseFull -PathType Container)) {
        throw "Basisverzeichnis existiert nicht: $baseFull"
    }
    if (-not (Test-Path -LiteralPath $archiveFull -PathType Leaf)) {
        throw "Settings-Archiv wurde nicht gefunden: $archiveFull"
    }
    $archiveInfo = Get-Item -LiteralPath $archiveFull
    if ($archiveInfo.Length -le 0 -or $archiveInfo.Length -gt $MaxArchiveBytes) {
        throw "Das ZIP-Archiv muss zwischen 1 Byte und 5 MB groß sein."
    }

    $allowedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $AllowedFiles | ForEach-Object { [void]$allowedSet.Add($_) }
    $serviceSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $ServiceFiles | ForEach-Object { [void]$serviceSet.Add($_) }
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $prepared = New-Object System.Collections.Generic.List[object]
    $totalSize = [int64]0

    $zip = [System.IO.Compression.ZipFile]::OpenRead($archiveFull)
    try {
        foreach ($entry in $zip.Entries) {
            $relative = $entry.FullName.Replace('\', '/')
            if (-not $allowedSet.Contains($relative)) {
                continue
            }
            if (-not $seen.Add($relative)) {
                throw "Das ZIP-Archiv enthält '$relative' mehrfach."
            }
            if ($entry.Length -lt 0 -or $entry.Length -gt $MaxSingleFileBytes) {
                throw "Die Konfigurationsdatei '$relative' ist größer als 2 MB."
            }
            $totalSize += $entry.Length
            if ($totalSize -gt $MaxTotalBytes) {
                throw 'Das ZIP-Archiv enthält zu viele Konfigurationsdaten.'
            }

            $stream = $entry.Open()
            $memory = New-Object System.IO.MemoryStream
            try {
                $stream.CopyTo($memory)
                if ($memory.Length -gt $MaxSingleFileBytes) {
                    throw "Die Konfigurationsdatei '$relative' ist größer als 2 MB."
                }
                $utf8 = New-Object System.Text.UTF8Encoding($false, $true)
                $jsonText = $utf8.GetString($memory.ToArray()).TrimStart([char]0xFEFF)
                try {
                    $imported = ConvertTo-PlainObject ($jsonText | ConvertFrom-Json)
                }
                catch {
                    throw "Die Konfigurationsdatei '$relative' enthält ungültiges JSON."
                }
            }
            finally {
                $stream.Dispose()
                $memory.Dispose()
            }

            if (-not (Test-JsonContainer $imported)) {
                throw "Die Konfigurationsdatei '$relative' muss ein JSON-Objekt oder -Array enthalten."
            }

            $target = Get-SafeTargetPath -Root $baseFull -RelativePath $relative
            $isExistingServiceFile = $serviceSet.Contains($relative) -and (Test-Path -LiteralPath $target -PathType Leaf)
            if ($isExistingServiceFile -and -not $RestoreServiceSettings) {
                Write-Host "[SKIP] $relative (lokale Dienstkonfiguration bleibt erhalten)" -ForegroundColor Yellow
                continue
            }

            $merged = Merge-ImportedSettings (Read-JsonFileForMerge $target) $imported
            $outputText = ($merged | ConvertTo-Json -Depth 100) + [Environment]::NewLine
            $targetDir = Split-Path -Parent $target
            [System.IO.Directory]::CreateDirectory($targetDir) | Out-Null
            $temporary = Join-Path $targetDir ('.settings_import_' + [guid]::NewGuid().ToString('N') + '.tmp')
            [System.IO.File]::WriteAllText($temporary, $outputText, (New-Object System.Text.UTF8Encoding($false)))
            $temporaryFiles.Add($temporary)
            $prepared.Add([PSCustomObject]@{ Relative = $relative; Target = $target; Temporary = $temporary })
        }
    }
    finally {
        $zip.Dispose()
    }

    if ($prepared.Count -eq 0) {
        throw 'Das ZIP-Archiv enthält keine importierbaren Einstellungen.'
    }

    if (-not $PSCmdlet.ShouldProcess($baseFull, "Import von $($prepared.Count) Einstellungsdatei(en)")) {
        return
    }

    $backupSuffix = '.settings_import_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.bak'
    foreach ($file in $prepared) {
        $backup = $null
        if (Test-Path -LiteralPath $file.Target -PathType Leaf) {
            $backup = $file.Target + $backupSuffix
            [System.IO.File]::Move($file.Target, $backup)
        }
        try {
            [System.IO.File]::Move($file.Temporary, $file.Target)
        }
        catch {
            if ($backup -and (Test-Path -LiteralPath $backup -PathType Leaf)) {
                [System.IO.File]::Move($backup, $file.Target)
            }
            throw "'$($file.Relative)' konnte nicht aktiviert werden: $($_.Exception.Message)"
        }
        [void]$temporaryFiles.Remove($file.Temporary)
        $committed.Add([PSCustomObject]@{ Relative = $file.Relative; Target = $file.Target; Backup = $backup })
    }

    Write-Host ''
    Write-Host "[OK] $($committed.Count) Einstellungsdatei(en) importiert." -ForegroundColor Green
    foreach ($file in $committed) {
        Write-Host "  - $($file.Relative)"
    }
    if (-not $RestoreServiceSettings) {
        Write-Host 'Hinweis: Bereits vorhandene Dienstkonfigurationen wurden nicht überschrieben.' -ForegroundColor Yellow
        Write-Host 'Für eine vollständige Wiederherstellung erneut mit -RestoreServiceSettings ausführen.' -ForegroundColor Yellow
    }
    Write-Host 'Vorherige Dateien wurden neben den jeweiligen Dateien als *.settings_import_*.bak gesichert.'
}
catch {
    for ($index = $committed.Count - 1; $index -ge 0; $index--) {
        $file = $committed[$index]
        if (Test-Path -LiteralPath $file.Target -PathType Leaf) {
            Remove-Item -LiteralPath $file.Target -Force
        }
        if ($file.Backup -and (Test-Path -LiteralPath $file.Backup -PathType Leaf)) {
            [System.IO.File]::Move($file.Backup, $file.Target)
        }
    }
    Write-Error "Settings-Import fehlgeschlagen: $($_.Exception.Message)"
    exit 1
}
finally {
    foreach ($temporary in @($temporaryFiles)) {
        if (Test-Path -LiteralPath $temporary -PathType Leaf) {
            Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
        }
    }
}
