@echo off
cd /d "%~dp0"
py -3 -I "%~dp0carpuride_media_gui.py" 2>nul || python -I "%~dp0carpuride_media_gui.py"
pause
