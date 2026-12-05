@echo off
setlocal EnableExtensions EnableDelayedExpansion

set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"
set "FLAG_NOPAUSE="
for %%A in (%*) do if /I "%%~A"=="/nopause" set "FLAG_NOPAUSE=1"
for %%I in ("%SCRIPT_DIR%\..") do set "BASEDIR=%%~fI"

echo === INSTALL ===
echo.

rem Vorpruefung: Der C#-Launcher erzeugt diese Konfigurationen vor dem Install.
set "CADDY_JSON=%SCRIPT_DIR%\caddy_port.json"
set "SERVERCFG=%SCRIPT_DIR%\defaultConfig\server_config.json"
set "APICFG=%SCRIPT_DIR%\defaultConfig\ApiServer_settings.json"
set "MISSING_PREP=0"

call :checkPreparedFile "caddy_port.json"
call :checkPreparedFile "defaultConfig\server_config.json"
call :checkPreparedFile "defaultConfig\ApiServer_settings.json"
if "%MISSING_PREP%"=="1" (
  echo [ERR] Vorbereitete Konfiguration fehlt. Bitte die Installation ueber Launcher.exe starten.
  if not defined FLAG_NOPAUSE pause
  exit /b 2
)

for /f "usebackq tokens=1* delims==" %%A in (`powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command ^
  "$ErrorActionPreference='Stop';" ^
  "$c = Get-Content -Raw '%CADDY_JSON%' | ConvertFrom-Json;" ^
  "$s = Get-Content -Raw '%SERVERCFG%' | ConvertFrom-Json;" ^
  "$a = Get-Content -Raw '%APICFG%' | ConvertFrom-Json;" ^
  "$caddy = [int]$c.CADDY_PORT; $bridge = [int]$a.Bridge.Port; $py = [int]$s.Python_ServerPort; $watchdog = [int]$s.WatchdogPort;" ^
  "if ([string]::IsNullOrWhiteSpace([string]$s.AuthKey)) { throw 'AuthKey fehlt in server_config.json' };" ^
  "Write-Output ('CADDY_PORT=' + $caddy); Write-Output ('BRIDGE_PORT=' + $bridge); Write-Output ('PY_PORT=' + $py); Write-Output ('WATCHDOG_PORT=' + $watchdog);"`) do set "%%A=%%B"
if errorlevel 1 (
  echo [ERR] Python-, Watchdog- oder Port-Konfiguration ist ungueltig.
  if not defined FLAG_NOPAUSE pause
  exit /b 3
)

echo [INFO] Ports: Caddy=%CADDY_PORT% Bridge=%BRIDGE_PORT% Python=%PY_PORT% Watchdog=%WATCHDOG_PORT%

powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\copy_original_config.ps1" -BaseDir "%BASEDIR%" -LauncherDir "%SCRIPT_DIR%"
if errorlevel 1 (
  echo [ERR] copy_original_config fehlgeschlagen.
  if not defined FLAG_NOPAUSE pause
  exit /b 5
)

call "%SCRIPT_DIR%\unblock.bat" /nopause
if errorlevel 1 echo [WARN] unblock.bat fehlgeschlagen ^(ExitCode=%ERRORLEVEL%^). Install wird fortgesetzt.

call "%SCRIPT_DIR%\firewall_install.bat" /nopause
if errorlevel 1 (
  echo [ERR] firewall_install fehlgeschlagen ^(ExitCode=%ERRORLEVEL%^).
  if not defined FLAG_NOPAUSE pause
  exit /b 8
)

call "%SCRIPT_DIR%\task_install.bat" /nopause
if errorlevel 1 (
  echo [ERR] task_install fehlgeschlagen ^(ExitCode=%ERRORLEVEL%^).
  if not defined FLAG_NOPAUSE pause
  exit /b 9
)

call "%SCRIPT_DIR%\create_open_app_shortcut.bat" /nopause
if errorlevel 1 (echo [WARN] Shortcut-Erstellung fehlgeschlagen.) else (echo [OK] Desktop-Verknuepfung erstellt.)

set "EDGE_PS1=%SCRIPT_DIR%\disable_edge_msg.ps1"
if exist "%EDGE_PS1%" powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%EDGE_PS1%"

echo === INSTALL fertig ===
if not defined FLAG_NOPAUSE pause
exit /b 0

:checkPreparedFile
if not exist "%SCRIPT_DIR%\%~1" (
  echo [MISSING] %~1
  set "MISSING_PREP=1"
)
exit /b 0
