@echo off
REM Launch Equuleus as a desktop app (loads .env if present). The window/taskbar
REM icon comes from priv\icon.png via Desktop.Window.
setlocal
cd /d "%~dp0\..\.."

if exist "%CD%\.env" (
  for /f "usebackq eol=# tokens=1,* delims==" %%A in ("%CD%\.env") do (
    if not "%%A"=="" if not "%%B"=="" set "%%A=%%B"
  )
)

mix phx.server
