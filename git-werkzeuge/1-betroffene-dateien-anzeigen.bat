@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0.."

echo.
echo Betroffene Dateien (lokale Aenderungen):
git status --short
echo.
pause

popd
endlocal
exit /b
