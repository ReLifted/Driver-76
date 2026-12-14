@echo off
setlocal
python "%~dp0driver76.py" run %*
if errorlevel 1 (
    echo No se pudo completar la ejecucion. Revisa el mensaje anterior.
    pause
    exit /b 1
)
