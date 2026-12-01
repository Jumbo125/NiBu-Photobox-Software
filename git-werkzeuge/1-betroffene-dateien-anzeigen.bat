@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0.."

echo.
echo Dateien, die zwischen lokalem Stand und origin/V4 abweichen:
git diff --name-status HEAD origin/V4
echo.
pause

popd
endlocal
exit /b
