@echo off
setlocal EnableExtensions EnableDelayedExpansion

set "JSON_FILE=%~dp0caddy_port.json"
set "NEW_CADDY="
set "NOPAUSE="

:parse
if "%~1"=="" goto parsed
if /I "%~1"=="/caddy"   (set "NEW_CADDY=%~2" & shift & shift & goto parse)
if /I "%~1"=="/nopause" (set "NOPAUSE=1" & shift & goto parse)
if not defined NEW_CADDY set "NEW_CADDY=%~1"
shift
goto parse

:parsed
if not defined NEW_CADDY goto usage
call :ValidatePort "%NEW_CADDY%" || goto badport

>"%JSON_FILE%" echo {
>>"%JSON_FILE%" echo   "CADDY_PORT": %NEW_CADDY%
>>"%JSON_FILE%" echo }

echo [OK] caddy_port.json neu geschrieben:
type "%JSON_FILE%"
echo(
echo [INFO] Bridge, Python und Rescue-Server werden aus ihren eigenen Konfigurationen gelesen.
if defined NOPAUSE exit /b 0
pause
exit /b 0

:usage
echo Usage:
echo   %~nx0 /caddy 8050 [/nopause]
echo   %~nx0 8050 [/nopause]
exit /b 1

:badport
echo [ERR] Ungueltiger Caddy-Port: "%NEW_CADDY%"
exit /b 1

:ValidatePort
setlocal
set "P=%~1"
for /f "delims=0123456789" %%X in ("%P%") do exit /b 1
set /a N=%P% 2>nul || exit /b 1
if %N% LSS 1 exit /b 1
if %N% GTR 65535 exit /b 1
exit /b 0
