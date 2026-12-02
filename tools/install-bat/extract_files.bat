@echo off
setlocal enabledelayedexpansion
title Extract files from .run

rem ============================================================
rem  Extract alice-pusher-bot, libbearssl.so.0 and sms-ptrace
rem  from alice-pusher-bot.run into this script's folder.
rem
rem  Usage:  extract_files.bat [path-to-run]
rem  Default: alice-pusher-bot.run next to this script.
rem ============================================================

set "SCRIPT_DIR=%~dp0"
set "RUN_FILE=%~1"

if not defined RUN_FILE set "RUN_FILE=%SCRIPT_DIR%alice-pusher-bot.run"

echo ================================================================
echo                 Extract files from .run
echo ================================================================
echo.

if not exist "%RUN_FILE%" (
    echo ERROR: file not found: %RUN_FILE%
    echo.
    echo Put alice-pusher-bot.run next to this script, or drag the
    echo .run file onto this script.
    goto END
)
echo Source: %RUN_FILE%
for %%f in ("%RUN_FILE%") do echo Size  : %%~zf bytes
echo.

where powershell >nul 2>&1
if errorlevel 1 (
    echo ERROR: PowerShell is required to unpack the payload.
    goto END
)

echo Unpacking ...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ErrorActionPreference='Stop';" ^
  "$run='%RUN_FILE%';" ^
  "$out='%SCRIPT_DIR%';" ^
  "$bytes=[System.IO.File]::ReadAllBytes($run);" ^
  "$zipStart=-1;" ^
  "for($i=0;$i -lt $bytes.Length-4;$i++){ if($bytes[$i] -eq 0x50 -and $bytes[$i+1] -eq 0x4B -and $bytes[$i+2] -eq 0x03 -and $bytes[$i+3] -eq 0x04){ $zipStart=$i; break } }" ^
  "if($zipStart -lt 0){ throw 'no zip payload found in .run' }" ^
  "$tmp=Join-Path $env:TEMP ('apb_'+[guid]::NewGuid().ToString('N')+'.zip');" ^
  "$payload=New-Object byte[] ($bytes.Length-$zipStart);" ^
  "[Array]::Copy($bytes,$zipStart,$payload,0,$payload.Length);" ^
  "[System.IO.File]::WriteAllBytes($tmp,$payload);" ^
  "Add-Type -AssemblyName System.IO.Compression.FileSystem;" ^
  "$arc=[System.IO.Compression.ZipFile]::OpenRead($tmp);" ^
  "foreach($e in $arc.Entries){ $dest=Join-Path $out $e.Name; [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e,$dest,$true); Write-Host ('  extracted: '+$e.Name+' ('+$e.Length+' bytes)') };" ^
  "$arc.Dispose(); Remove-Item $tmp -Force"

if errorlevel 1 (
    echo.
    echo Unpack failed.
    goto END
)

echo.
echo Results:
set "OK=1"
for %%n in (alice-pusher-bot libbearssl.so.0 sms-ptrace) do (
    if exist "%SCRIPT_DIR%%%n" (
        for %%f in ("%SCRIPT_DIR%%%n") do echo   [OK]      %%n  %%~zf bytes
    ) else (
        echo   [MISSING] %%n
        set "OK=0"
    )
)

echo.
if "!OK!"=="1" (
    echo All three files are ready. You can run install.bat now.
) else (
    echo Some files are missing, the .run may be incomplete.
)

:END
echo.
pause
endlocal
exit /b 0
