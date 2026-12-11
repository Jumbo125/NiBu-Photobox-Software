@echo off
cd /d "%~dp0"
python_windows\python.exe -m pip install --target "python_windows\Lib\site-packages" -r requirements.txt
