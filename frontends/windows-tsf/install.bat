@echo off
rem Installs zword for the current user. Run from an elevated prompt in the
rem folder that holds zword_tsf.dll, zword-server.exe and zword.dict.
rem A 32-bit build (zword_tsf32.dll) is registered too if present, so 32-bit
rem applications get the input method as well.
setlocal
set "DEST=%ProgramFiles%\zword"
mkdir "%DEST%" 2>nul
copy /y "%~dp0zword_tsf.dll" "%DEST%\" >nul || goto :fail
copy /y "%~dp0zword-server.exe" "%DEST%\" >nul || goto :fail
copy /y "%~dp0zword.dict" "%DEST%\" >nul || goto :fail
if exist "%~dp0zword_tsf32.dll" copy /y "%~dp0zword_tsf32.dll" "%DEST%\" >nul

regsvr32 /s "%DEST%\zword_tsf.dll" || goto :fail
if exist "%DEST%\zword_tsf32.dll" "%SystemRoot%\SysWOW64\regsvr32.exe" /s "%DEST%\zword_tsf32.dll"

rem Start the engine at sign-in: Store apps cannot start it themselves.
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v zword-server /t REG_SZ /d "\"%DEST%\zword-server.exe\"" /f >nul
start "" "%DEST%\zword-server.exe"
echo zword installed. Add "Zword 拼音" under Settings ^> Time ^& language ^> Language ^> Chinese (Simplified) ^> Keyboards.
exit /b 0
:fail
echo Installation failed. Run this script as administrator.
exit /b 1
