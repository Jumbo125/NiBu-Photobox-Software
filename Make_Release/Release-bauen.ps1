<# Startpunkt fuer das Erstellen eines Installations-ZIPs. #>
param(
    [string]$Version,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$builder = Join-Path $PSScriptRoot 'build_full_install_zip.ps1'
& $builder -Version $Version -DryRun:$DryRun
