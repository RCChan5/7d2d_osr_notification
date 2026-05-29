@echo off
REM Launches the OSR number watcher overlay.
REM A small green box appears: DRAG it over the number, drag the bottom-right
REM corner to resize it, then click "LOCK + START" (or press Enter). The box
REM then becomes click-through and starts dinging. Your position is remembered
REM for next time (saved in osr-region.txt).

powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0osr-notifier.ps1" ^
  -Threshold 400 ^
  -StepUp 400 ^
  -IntervalMs 600

REM --- Examples ---------------------------------------------------------------
REM See the OCR text in the console while tuning:
REM   ... -File "%~dp0osr-notifier.ps1" -ShowOcr
REM Start at an exact position/size (otherwise it uses the remembered spot):
REM   ... -File "%~dp0osr-notifier.ps1" -RegionX 1450 -RegionY 820 -RegionWidth 200 -RegionHeight 100
pause
