# SPDX-License-Identifier: AGPL-3.0-or-later
# Backup and restore for the V4 upgrade without PHP.
#
# Examples:
#   .\backup_upgrade_v4_without_php.ps1
#   .\backup_upgrade_v4_without_php.ps1 -Mode Backup
#   .\backup_upgrade_v4_without_php.ps1 -Mode Backup -IncludeUserData
#   .\backup_upgrade_v4_without_php.ps1 -Mode Restore -BackupPath "..\photo-software-v4-backup-20261129-120000"

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('Backup', 'Restore')]
    [string]$Mode,

    [string]$BackupPath,

    # Templates, aktive Vorlage, Events, Uploads und Fotos zusätzlich sichern/wiederherstellen.
    [switch]$IncludeUserData
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ProjectRoot = [System.IO.Path]::GetFullPath($PSScriptRoot)
$ProjectRoot = $ProjectRoot.TrimEnd('\', '/')

function Read-YesNo {
    param([Parameter(Mandatory = $true)][string]$Prompt)

    while ($true) {
        $answer = (Read-Host "$Prompt (j/n)").Trim().ToLowerInvariant()
        switch ($answer) {
            'j' { return $true }
            'ja' { return $true }
            'y' { return $true }
            'yes' { return $true }
            'n' { return $false }
            'nein' { return $false }
            'no' { return $false }
            default { Write-Host 'Bitte nur j für Ja oder n für Nein eingeben.' -ForegroundColor Yellow }
        }
    }
}

function Complete-InteractiveSuccess {
    if (-not $InteractiveMode) {
        return
    }

    Write-Host ''
    Write-Host 'Erfolgreich abgeschlossen. Zum Schließen eine beliebige Taste drücken ...' -ForegroundColor Green
    try {
        [void][System.Console]::ReadKey($true)
    } catch {
        [void](Read-Host 'Erfolgreich abgeschlossen. Zum Schließen Enter drücken')
    }
}

function Read-QuotedPath {
    param([Parameter(Mandatory = $true)][string]$Prompt)

    while ($true) {
        $answer = (Read-Host "$Prompt (Pfad immer in Anführungszeichen eingeben)").Trim()
        if ($answer -match '^"(.+)"$') {
            return $Matches[1]
        }
        Write-Host 'Bitte den vollständigen Pfad in Anführungszeichen eingeben, z. B. "..\photo-software-v4-backup".' -ForegroundColor Yellow
    }
}

function Read-QuotedFolderName {
    param([Parameter(Mandatory = $true)][string]$Prompt)

    while ($true) {
        $name = Read-QuotedPath -Prompt $Prompt
        if ($name -notmatch '[\\/]' -and $name -notin @('.', '..')) {
            return $name
        }
        Write-Host 'Bitte nur einen Ordnernamen ohne Schrägstrich eingeben.' -ForegroundColor Yellow
    }
}

function Select-FixedBackupForRestore {
    $fixedRoot = Join-Path $ProjectRoot 'configBackup'
    if (-not (Test-Path -LiteralPath $fixedRoot -PathType Container)) {
        throw "Der feste Backup-Ordner fehlt: $fixedRoot"
    }

    $candidates = @(
        Get-ChildItem -LiteralPath $fixedRoot -Directory | Where-Object {
            Test-Path -LiteralPath (Join-Path $_.FullName 'backup_manifest.json') -PathType Leaf
        } | Sort-Object Name -Descending
    )
    if ($candidates.Count -eq 0) {
        throw "Kein gültiges Backup unter $fixedRoot gefunden."
    }
    if ($candidates.Count -eq 1) {
        return $candidates[0].FullName
    }

    Write-Host 'Verfügbare Backups in .\configBackup:'
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        Write-Host ("  [{0}] {1}" -f $i, $candidates[$i].Name)
    }
    while ($true) {
        $selection = (Read-Host 'Nummer des wiederherzustellenden Backups').Trim()
        $number = -1
        if ([int]::TryParse($selection, [ref]$number) -and $number -ge 0 -and $number -lt $candidates.Count) {
            return $candidates[$number].FullName
        }
        Write-Host 'Bitte eine der angezeigten Nummern eingeben.' -ForegroundColor Yellow
    }
}

function Read-InteractiveBackupPath {
    param([Parameter(Mandatory = $true)][ValidateSet('Backup', 'Restore')][string]$Operation)

    Write-Host ''
    Write-Host 'Speicherort wählen:'
    Write-Host '  0 = fester Ordner .\configBackup'
    Write-Host '  1 = Ordner mit Name neben dem Projektordner'
    Write-Host '  2 = relativer Pfad zum Projektordner'
    Write-Host '  3 = absoluter Pfad'
    do {
        $choice = (Read-Host 'Auswahl').Trim()
        if ($choice -notin @('0', '1', '2', '3')) {
            Write-Host 'Bitte 0, 1, 2 oder 3 eingeben.' -ForegroundColor Yellow
        }
    } while ($choice -notin @('0', '1', '2', '3'))

    switch ($choice) {
        '0' {
            if ($Operation -eq 'Restore') {
                return Select-FixedBackupForRestore
            }
            $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            return Join-Path (Join-Path $ProjectRoot 'configBackup') ("photo-software-v4-backup-$timestamp")
        }
        '1' {
            $name = Read-QuotedFolderName -Prompt 'Name des Backup-Ordners neben dem Projektordner'
            return Join-Path (Split-Path -Parent $ProjectRoot) $name
        }
        '2' {
            while ($true) {
                $relative = Read-QuotedPath -Prompt 'Relativer Pfad zum Projektordner'
                if (-not [System.IO.Path]::IsPathRooted($relative)) {
                    return [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot $relative))
                }
                Write-Host 'Bitte einen relativen Pfad ohne Laufwerksbuchstaben eingeben.' -ForegroundColor Yellow
            }
        }
        '3' {
            while ($true) {
                $absolute = Read-QuotedPath -Prompt 'Absoluter Pfad'
                if ([System.IO.Path]::IsPathRooted($absolute)) {
                    return [System.IO.Path]::GetFullPath($absolute)
                }
                Write-Host 'Bitte einen absoluten Pfad mit Laufwerksbuchstaben eingeben.' -ForegroundColor Yellow
            }
        }
    }
}

$InteractiveMode = [string]::IsNullOrWhiteSpace($Mode)
if ($InteractiveMode) {
    Write-Host ''
    Write-Host '=== Photo-Software: V4-Upgrade-Backup ===' -ForegroundColor Cyan
    do {
        $choice = (Read-Host 'Aktion wählen: 0 = Backup erstellen, 1 = Einstellungen wiederherstellen').Trim()
        switch ($choice) {
            '0' { $Mode = 'Backup' }
            '1' { $Mode = 'Restore' }
            default { Write-Host 'Bitte 0 oder 1 eingeben.' -ForegroundColor Yellow }
        }
    } while ($choice -notin @('0', '1'))

    $BackupPath = Read-InteractiveBackupPath -Operation $Mode
    $IncludeUserData = Read-YesNo -Prompt 'Templates, aktive Vorlage, Events, Uploads und Fotos einbeziehen'

    Write-Host ''
    Write-Host "Aktion: $(if ($Mode -eq 'Backup') { 'Backup erstellen' } else { 'Wiederherstellen' })"
    Write-Host "Pfad: $BackupPath"
    Write-Host "Nutzdaten einbeziehen: $([bool]$IncludeUserData)"
    if (-not (Read-YesNo -Prompt 'Wollen Sie diese Aktion jetzt ausführen')) {
        Write-Host 'Abgebrochen. Es wurden keine Dateien geändert.' -ForegroundColor Yellow
        exit 0
    }
}

if ([string]::IsNullOrWhiteSpace($BackupPath)) {
    if ($Mode -eq 'Restore') {
        throw 'Für -Mode Restore ist -BackupPath verpflichtend.'
    }

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $parentDir = Split-Path -Parent $ProjectRoot
    $BackupPath = Join-Path $parentDir ("photo-software-v4-backup-$timestamp")
}

$BackupPath = [System.IO.Path]::GetFullPath($BackupPath).TrimEnd('\', '/')
$rootPrefix = $ProjectRoot + [System.IO.Path]::DirectorySeparatorChar
$fixedBackupRoot = [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot 'configBackup')).TrimEnd('\', '/')
$fixedBackupPrefix = $fixedBackupRoot + [System.IO.Path]::DirectorySeparatorChar
$isInsideProject = $BackupPath -eq $ProjectRoot -or $BackupPath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
$isInsideFixedBackupRoot = $BackupPath -eq $fixedBackupRoot -or $BackupPath.StartsWith($fixedBackupPrefix, [System.StringComparison]::OrdinalIgnoreCase)
if ($Mode -eq 'Backup' -and $isInsideProject -and -not $isInsideFixedBackupRoot) {
    throw 'Der Backup-Ordner darf nicht innerhalb des Projektordners liegen, da dieser beim Upgrade gelöscht wird.'
}

function Get-RelativePath {
    param([Parameter(Mandatory = $true)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path)
    if (-not $full.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Pfad liegt nicht im Projektordner: $Path"
    }
    return $full.Substring($rootPrefix.Length)
}

function Copy-RelativeFile {
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)][string]$DestinationRoot,
        [Parameter(Mandatory = $true)][string]$RelativePath
    )

    if ([System.IO.Path]::IsPathRooted($RelativePath) -or $RelativePath.Split([char]'\') -contains '..' -or $RelativePath.Split([char]'/') -contains '..') {
        throw "Ungültiger relativer Backup-Pfad: $RelativePath"
    }

    $source = Join-Path $SourceRoot $RelativePath
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
        Write-Warning "Nicht vorhanden, übersprungen: $RelativePath"
        return $false
    }

    $destination = Join-Path $DestinationRoot $RelativePath
    $destinationDir = Split-Path -Parent $destination
    if ($PSCmdlet.ShouldProcess($destination, "Kopiere $RelativePath")) {
        New-Item -ItemType Directory -Path $destinationDir -Force | Out-Null
        Copy-Item -LiteralPath $source -Destination $destination -Force
    }
    return $true
}

function Get-ConfigRelativePaths {
    param([Parameter(Mandatory = $true)][string]$Root)

    $paths = [System.Collections.Generic.List[string]]::new()
    $configDir = Join-Path $Root 'booth\config\config'
    if (Test-Path -LiteralPath $configDir -PathType Container) {
        Get-ChildItem -LiteralPath $configDir -Recurse -File -Filter '*.json' | ForEach-Object {
            $paths.Add((Get-RelativePath -Path $_.FullName))
        }
    }

    @(
        'booth\tools\python_portable\server_config.json',
        'booth\tools\python_portable\credit.json',
        'booth\tools\camerabridge\APIServer\ApiServer_settings.json',
        'booth\tools\camerabridge\Worker\appsettings.json',
        'booth\tools\camerabridge\Worker\camera-map.json',
        'launcher\caddy_port.json',
        'launcher\launcher_config.ini',
        'launcher\watchdog_pause.json',
        'browser\init.json'
    ) | ForEach-Object { $paths.Add($_) }

    return @($paths | Sort-Object -Unique)
}

$userDataDirs = @(
    'booth\templates',
    'booth\activeTemplate',
    'booth\EVENTS',
    'booth\uploads',
    'booth\photos'
)

if ($Mode -eq 'Backup') {
    if (Test-Path -LiteralPath $BackupPath) {
        throw "Der Backup-Ordner existiert bereits: $BackupPath"
    }

    if ($PSCmdlet.ShouldProcess($BackupPath, 'Erstelle Upgrade-Backup')) {
        New-Item -ItemType Directory -Path $BackupPath -Force | Out-Null
    }

    $copiedFiles = [System.Collections.Generic.List[string]]::new()
    foreach ($relativePath in Get-ConfigRelativePaths -Root $ProjectRoot) {
        if (Copy-RelativeFile -SourceRoot $ProjectRoot -DestinationRoot $BackupPath -RelativePath $relativePath) {
            $copiedFiles.Add($relativePath)
        }
    }

    $copiedUserData = [System.Collections.Generic.List[string]]::new()
    if ($IncludeUserData) {
        foreach ($relativeDir in $userDataDirs) {
            $source = Join-Path $ProjectRoot $relativeDir
            if (-not (Test-Path -LiteralPath $source -PathType Container)) {
                Write-Warning "Nutzdaten-Ordner nicht vorhanden, übersprungen: $relativeDir"
                continue
            }

            $destination = Join-Path $BackupPath $relativeDir
            if ($PSCmdlet.ShouldProcess($destination, "Sichere Nutzdaten $relativeDir")) {
                New-Item -ItemType Directory -Path $destination -Force | Out-Null
                Get-ChildItem -LiteralPath $source -Force | Copy-Item -Destination $destination -Recurse -Force
            }
            $copiedUserData.Add($relativeDir)
        }
    }

    $manifest = [ordered]@{
        format = 'photo-software-v4-without-php-backup'
        createdAt = (Get-Date).ToString('o')
        projectRoot = $ProjectRoot
        settingsFiles = @($copiedFiles)
        includesUserData = [bool]$IncludeUserData
        userDataDirectories = @($copiedUserData)
    }
    $manifestPath = Join-Path $BackupPath 'backup_manifest.json'
    if ($PSCmdlet.ShouldProcess($manifestPath, 'Schreibe Backup-Manifest')) {
        $manifest | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $manifestPath -Encoding utf8
    }

    Write-Host "Backup erstellt: $BackupPath"
    Write-Host ("Gesicherte Einstellungsdateien: {0}" -f $copiedFiles.Count)
    if ($IncludeUserData) {
        Write-Host ("Zusätzlich gesicherte Nutzdaten-Ordner: {0}" -f $copiedUserData.Count)
    } else {
        Write-Host 'Nutzdaten wurden nicht gesichert. Für Templates, Events, Uploads und Fotos den Backup-Lauf mit -IncludeUserData wiederholen.'
    }
    Complete-InteractiveSuccess
    exit 0
}

if (-not (Test-Path -LiteralPath $BackupPath -PathType Container)) {
    throw "Backup-Ordner nicht gefunden: $BackupPath"
}

$manifestPath = Join-Path $BackupPath 'backup_manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw "Kein gültiges Upgrade-Backup (backup_manifest.json fehlt): $BackupPath"
}

$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
if ($manifest.format -ne 'photo-software-v4-without-php-backup') {
    throw "Unbekanntes Backup-Format: $($manifest.format)"
}

$restoredFiles = [System.Collections.Generic.List[string]]::new()
foreach ($relativePath in @($manifest.settingsFiles)) {
    if (Copy-RelativeFile -SourceRoot $BackupPath -DestinationRoot $ProjectRoot -RelativePath $relativePath) {
        $restoredFiles.Add($relativePath)
    }
}

if ($IncludeUserData) {
    if (-not $manifest.includesUserData) {
        throw 'Dieses Backup enthält keine Nutzdaten. Ohne -IncludeUserData wiederholen oder ein vollständiges Backup verwenden.'
    }

    foreach ($relativeDir in @($manifest.userDataDirectories)) {
        $source = Join-Path $BackupPath $relativeDir
        $destination = Join-Path $ProjectRoot $relativeDir
        if ($PSCmdlet.ShouldProcess($destination, "Stelle Nutzdaten $relativeDir wieder her")) {
            New-Item -ItemType Directory -Path $destination -Force | Out-Null
            Get-ChildItem -LiteralPath $source -Force | Copy-Item -Destination $destination -Recurse -Force
        }
    }
}

Write-Host "Einstellungen wiederhergestellt: $($restoredFiles.Count) Dateien."
if (-not $IncludeUserData) {
    Write-Host 'Nutzdaten wurden nicht wiederhergestellt. Bei Bedarf Restore mit -IncludeUserData ausführen.'
}
Write-Host 'Jetzt die manuellen Ergänzungen aus upgrade_V4_without_php.md prüfen.'
Complete-InteractiveSuccess
