@echo off
setlocal
python "%~dp0driver76.py" run %*
if errorlevel 1 (
    echo Launch failed. Check the error message above.
    pause
    exit /b 1
)
