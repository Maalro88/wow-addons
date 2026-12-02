@echo off
rem Hamtar senaste DropLog + FightLog och lagger dem i World of Warcraft: Forever.
rem Dubbelklicka pa den har filen nar det finns en ny version.
title Uppdatera WoW-addons
set "PS1=%TEMP%\uppdatera-wow-addons.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { Invoke-WebRequest -UseBasicParsing 'https://raw.githubusercontent.com/Maalro88/wow-addons/main/uppdatera.ps1' -OutFile '%PS1%' } catch { exit 1 }"
if errorlevel 1 (
  echo Kunde inte hamta uppdateringen. Ar datorn ansluten till internet?
  pause
  exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%"
pause
