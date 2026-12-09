@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0.."

echo.
echo Dateien, die zwischen lokalem Stand und origin/main abweichen:
git diff --name-status HEAD origin/main
echo.
pause

popd
endlocal
exit /b
