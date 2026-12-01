@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0.."

echo.
echo Aktueller Branch:
git branch --show-current
echo.
git pull
echo.
pause

popd
endlocal
exit /b
