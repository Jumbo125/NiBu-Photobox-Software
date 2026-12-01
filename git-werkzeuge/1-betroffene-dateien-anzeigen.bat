@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0.."

for /f "delims=" %%i in ('git rev-parse --abbrev-ref --symbolic-full-name "@{upstream}" 2^>nul') do set "upstream=%%i"

echo.
if not defined upstream (
    echo Fuer den aktuellen Branch ist kein Remote-Tracking-Branch eingerichtet.
    echo.
    pause
    popd
    endlocal
    exit /b 1
)

echo Dateien, die zwischen lokalem Stand und %upstream% abweichen:
git diff --name-status HEAD %upstream%
echo.
pause

popd
endlocal
exit /b
