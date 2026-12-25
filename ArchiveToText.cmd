@echo off
setlocal EnableExtensions

rem Prevent CMD from resolving executables from the current working directory before PATH
set "NoDefaultCurrentDirectoryInExePath=1"

set "SCRIPT_DIR=%~dp0"
set "PS_SCRIPT=%SCRIPT_DIR%ArchiveToText.ps1"

if not exist "%PS_SCRIPT%" (
    echo ERROR: ArchiveToText.ps1 was not found in "%SCRIPT_DIR%". 1>&2
    exit /b 1
)

rem Resolve pwsh.exe strictly from PATH (never from the current working directory)
set "PWSH_EXE="
for %%I in (pwsh.exe) do set "PWSH_EXE=%%~$PATH:I"
if defined PWSH_EXE goto run_pwsh

rem Fall back to Windows PowerShell 5.1 from System32, then PATH
set "WINPS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%WINPS_EXE%" goto run_winps

set "WINPS_EXE="
for %%I in (powershell.exe) do set "WINPS_EXE=%%~$PATH:I"
if defined WINPS_EXE goto run_winps

echo ERROR: Neither PowerShell 7 (pwsh.exe) nor Windows PowerShell 5.1 (powershell.exe) was found. 1>&2
exit /b 1

:run_pwsh
"%PWSH_EXE%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
exit /b %ERRORLEVEL%

:run_winps
"%WINPS_EXE%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
exit /b %ERRORLEVEL%