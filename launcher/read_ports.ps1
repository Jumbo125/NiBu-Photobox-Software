param(
  [string]$BaseDir = '',
  [string]$LauncherDir = '',
  [switch]$Debug
)

$ErrorActionPreference = 'Stop'

function Write-DebugWarning([string]$Message) {
  if ($Debug) { Write-Warning $Message }
}

function Get-ValidPort($Value, [int]$Fallback) {
  $parsed = 0
  if ($null -ne $Value -and [int]::TryParse(([string]$Value).Trim(), [ref]$parsed) -and $parsed -ge 1 -and $parsed -le 65535) {
    return $parsed
  }
  return $Fallback
}

function Read-Json([string]$Path, [string]$Label) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  try { return Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json }
  catch { Write-DebugWarning "$Label konnte nicht gelesen werden: $($_.Exception.Message)"; return $null }
}

if ([string]::IsNullOrWhiteSpace($LauncherDir)) { $LauncherDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$LauncherDir = ([System.IO.Path]::GetFullPath($LauncherDir) -replace '[\\/ ]+$', '')
if ([string]::IsNullOrWhiteSpace($BaseDir)) { $BaseDir = Split-Path -Parent $LauncherDir }
$BaseDir = ([System.IO.Path]::GetFullPath($BaseDir) -replace '[\\/ ]+$', '')

$Caddy = 8050
$Bridge = 8052
$Python = 8053
$Watchdog = 8054

$caddyConfig = Read-Json (Join-Path $LauncherDir 'caddy_port.json') 'caddy_port.json'
if ($caddyConfig) { $Caddy = Get-ValidPort $caddyConfig.CADDY_PORT $Caddy }

$api = Read-Json (Join-Path $BaseDir 'booth\tools\camerabridge\APIServer\ApiServer_settings.json') 'ApiServer_settings.json'
if ($api) {
  $bridgeValue = if ($api.Bridge) { $api.Bridge.Port } else { $api.Port }
  $Bridge = Get-ValidPort $bridgeValue $Bridge
}

$server = Read-Json (Join-Path $BaseDir 'booth\tools\python_portable\server_config.json') 'server_config.json'
if ($server) {
  $Python = Get-ValidPort $server.Python_ServerPort $Python
  $Watchdog = Get-ValidPort $server.WatchdogPort $Watchdog
  if (-not $api) { $Bridge = Get-ValidPort $server.port $Bridge }
}

"CADDY_PORT=$Caddy"
"BRIDGE_PORT=$Bridge"
"PY_PORT=$Python"
"WATCHDOG_PORT=$Watchdog"
