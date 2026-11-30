@echo off
rem Der Builder muss die portable Python-Umgebung vollstaendig lesen koennen.
rem Deshalb wird einmalig eine PowerShell mit Administratorrechten geoeffnet.
powershell.exe -NoLogo -NoProfile -Command "Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @('-NoLogo','-NoProfile','-NoExit','-ExecutionPolicy','Bypass','-File','%~dp0Release-bauen.ps1')"
