@echo off
setlocal EnableExtensions EnableDelayedExpansion

set "SCRIPT_DIR=%~dp0"
set "BASE_DIR=%SCRIPT_DIR%.."
set "PS1=%SCRIPT_DIR%start.ps1"

if /I "%~1"=="/debug" (
  call "%SCRIPT_DIR%start_debug.bat"
  exit /b %errorlevel%
)

set "PS_EXTRA="
:loop
if "%~1"=="" goto run
set "A=%~1"
if /I "%A%"=="-BaseDir" (set "BASE_DIR=%~2" & shift & shift & goto loop)
if /I "%A%"=="/basedir" (set "BASE_DIR=%~2" & shift & shift & goto loop)
if /I "%A%"=="/nopause" (set "PS_EXTRA=!PS_EXTRA! -NoPause" & shift & goto loop)
if /I "%A%"=="-nopause" (set "PS_EXTRA=!PS_EXTRA! -NoPause" & shift & goto loop)
if /I "%A%"=="/web"     (set "PS_EXTRA=!PS_EXTRA! -Web" & shift & goto loop)
if /I "%A%"=="-web"     (set "PS_EXTRA=!PS_EXTRA! -Web" & shift & goto loop)
if /I "%A%"=="/clean"   (set "PS_EXTRA=!PS_EXTRA! -Clean" & shift & goto loop)
if /I "%A%"=="-clean"   (set "PS_EXTRA=!PS_EXTRA! -Clean" & shift & goto loop)
if /I "%A%"=="/kiosk"   (set "PS_EXTRA=!PS_EXTRA! -Kiosk" & shift & goto loop)
if /I "%A%"=="-kiosk"   (set "PS_EXTRA=!PS_EXTRA! -Kiosk" & shift & goto loop)
if /I "%A%"=="/debug"   (set "PS_EXTRA=!PS_EXTRA! -DebugConsole" & shift & goto loop)
if /I "%A%"=="-debug"   (set "PS_EXTRA=!PS_EXTRA! -DebugConsole" & shift & goto loop)
set "PS_EXTRA=!PS_EXTRA! %~1"
shift
goto loop

:run
powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%PS1%" -BaseDir "%BASE_DIR%" %PS_EXTRA%
exit /b %errorlevel%
