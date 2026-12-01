@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0.."

echo.
echo Dateien, die zwischen lokalem Stand und origin/without_php_dev abweichen:
git diff --name-status HEAD origin/without_php_dev
echo.
pause

popd
endlocal
exit /b
