param([string]$Version = 'dryrun', [switch]$DryRun)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot 'Build-LinuxRelease.ps1') -Architecture amd64 -Version $Version -DryRun:$DryRun
