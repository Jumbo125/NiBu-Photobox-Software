@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0.."

echo.
echo Remote-Informationen werden aktualisiert ...
git fetch --prune
echo.
echo Branch- und Aenderungsstatus:
git status --short --branch
echo.
pause

popd
endlocal
exit /b
