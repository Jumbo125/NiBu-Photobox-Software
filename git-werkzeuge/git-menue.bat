@echo off
setlocal
chcp 65001 >nul

rem Git-Befehle immer im Projektordner ausfuehren, auch beim Doppelklick.
pushd "%~dp0.."

:menu
cls
echo ========================================
echo             Git-Projektmenue
echo ========================================
echo.
echo Aktueller Branch:
git branch --show-current
echo.
echo  0. Remote-Informationen aktualisieren (git fetch origin)
echo  1. Lokalen Stand mit dem passenden Remote-Branch vergleichen
echo  2. Aenderungen vom Remote holen (git pull)
echo.
set "auswahl="
set /p "auswahl=Bitte Ziffer eingeben (0-2, X = Ende): "

if /i "%auswahl%"=="0" call "%~dp00-aenderungen-abgleichen.bat"
if /i "%auswahl%"=="1" call "%~dp01-betroffene-dateien-anzeigen.bat"
if /i "%auswahl%"=="2" call "%~dp02-pull.bat"
if /i "%auswahl%"=="x" goto ende

if not "%auswahl%"=="0" if not "%auswahl%"=="1" if not "%auswahl%"=="2" if /i not "%auswahl%"=="x" (
    echo.
    echo Ungueltige Eingabe.
    pause
)
goto menu

:ende
popd
endlocal
