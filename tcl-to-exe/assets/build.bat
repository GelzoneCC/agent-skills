@echo off
rem Builds dist\%APP%.exe from src\ with freewrapTCLSH.
rem Override the freewrap location with:  set FREEWRAP=<path to freewrapTCLSH.exe>
setlocal
cd /d "%~dp0"
set APP=MyTool
if "%FREEWRAP%"=="" set FREEWRAP=C:\TCL\Tcl2EXE\win64\freewrapTCLSH.exe
if not exist "%FREEWRAP%" (
    echo freewrap not found: %FREEWRAP%
    exit /b 1
)
if exist dist rmdir /s /q dist
mkdir dist
rem Every .tcl of our own must be pure ASCII: source reads files in the system code page.
rem Lists the offenders and stops; vendor\ (third-party packages) is not checked.
powershell -NoProfile -Command "$bad = @(Get-ChildItem -Path src -Recurse -Filter *.tcl | Where-Object { $_.FullName -notmatch '\\vendor\\' -and [IO.File]::ReadAllText($_.FullName, [Text.Encoding]::GetEncoding(28591)) -match '[^\x00-\x7F]' }); $bad | ForEach-Object { 'non-ASCII characters in ' + $_.FullName }; exit $bad.Count"
if errorlevel 1 exit /b 1

pushd src
rem Optional, for vendored packages: list every file under vendor\ and add  -f "%LIST%"  below.
rem set LIST=%TEMP%\%APP%_wrap_list.txt
rem dir /s /b /a-d vendor > "%LIST%"

rem The first file is the entry script. List every file the program sources, opens or loads.
"%FREEWRAP%" main.tcl core.tcl -o ..\dist\%APP%.exe
set RC=%ERRORLEVEL%
popd

if exist dist\%APP%.zip del /q dist\%APP%.zip
if not %RC%==0 (
    echo freewrap failed with exit code %RC%
    exit /b %RC%
)
if not exist dist\%APP%.exe (
    echo dist\%APP%.exe was not created
    exit /b 1
)
echo Built dist\%APP%.exe
