@echo off
rem Removes zword. Run from an elevated prompt. The user dictionary in
rem %APPDATA%\zword is kept.
setlocal
set "DEST=%ProgramFiles%\zword"
regsvr32 /s /u "%DEST%\zword_tsf.dll"
if exist "%DEST%\zword_tsf32.dll" "%SystemRoot%\SysWOW64\regsvr32.exe" /s /u "%DEST%\zword_tsf32.dll"
reg delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v zword-server /f >nul 2>&1
taskkill /im zword-server.exe /f >nul 2>&1
rmdir /s /q "%DEST%"
echo zword removed.
