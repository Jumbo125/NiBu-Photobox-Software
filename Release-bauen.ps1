<# Startpunkt fuer das Erstellen eines Installations-ZIPs. #>
param(
    [string]$Version,
    [string]$OutDir,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$builder = Join-Path $PSScriptRoot 'launcher\build_full_install_zip.ps1'
& $builder -Version $Version -OutDir $OutDir -DryRun:$DryRun
