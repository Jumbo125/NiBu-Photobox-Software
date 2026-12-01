@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0.."

echo.
echo Remote-Informationen von origin werden aktualisiert ...
git fetch origin --prune
echo.
pause

popd
endlocal
exit /b
