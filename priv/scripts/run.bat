@echo off
REM Launch Equuleus as a desktop app with the branded window/taskbar icon.
REM Window chrome uses priv\icon.png via Desktop.Window and WX_APP_ICON.
setlocal
cd /d "%~dp0\..\.."

if not defined WX_APP_ICON set "WX_APP_ICON=%CD%\priv\icon.png"
if not defined WX_APP_TITLE set "WX_APP_TITLE=Equuleus"

if exist "%CD%\.env" (
  for /f "usebackq eol=# tokens=1,* delims==" %%A in ("%CD%\.env") do (
    if not "%%A"=="" if not "%%B"=="" set "%%A=%%B"
  )
)

mix phx.server
