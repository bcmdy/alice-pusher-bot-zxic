@echo off
setlocal enabledelayedexpansion
title Alice Pusher Bot Installer

rem ============================================================
rem  Alice Pusher Bot installer / upgrader / uninstaller
rem  Requires: adb in PATH; device with ADB debugging and root
rem  Files (same folder as this script):
rem    alice-pusher-bot.run            preferred, contains everything
rem  or all three of:
rem    alice-pusher-bot
rem    libbearssl.so.0
rem    sms-ptrace
rem ============================================================

set "SCRIPT_DIR=%~dp0"
set "RUN_FILE=%SCRIPT_DIR%alice-pusher-bot.run"
set "BIN_FILE=%SCRIPT_DIR%alice-pusher-bot"
set "LIB_FILE=%SCRIPT_DIR%libbearssl.so.0"
set "HELPER_FILE=%SCRIPT_DIR%sms-ptrace"

set "DEV_DIR=/mnt/userdata/alice_pusher"
set "DEV_RUN=%DEV_DIR%/alice-pusher-bot.run"
set "DEV_BIN=%DEV_DIR%/alice-pusher-bot"
set "DEV_LIB=%DEV_DIR%/libbearssl.so.0"
set "DEV_HELPER=%DEV_DIR%/sms-ptrace"
set "DEV_LOG=/tmp/alice_pusher_install.log"
set "DEV_PORT=51402"

:MENU
cls
echo ================================================================
echo                 Alice Pusher Bot Installer
echo ================================================================
echo.
echo   [0] Check environment
echo   [1] Install / Upgrade
echo   [2] Show status
echo   [3] Stop service
echo   [4] Uninstall
echo   [5] Show logs
echo   [6] Exit
echo.
echo   Install target: %DEV_DIR%
echo.
set /p "choice=Select (0-6): "

if "!choice!"=="0" goto CHECK
if "!choice!"=="1" goto INSTALL
if "!choice!"=="2" goto STATUS
if "!choice!"=="3" goto STOP
if "!choice!"=="4" goto UNINSTALL
if "!choice!"=="5" goto LOGS
if "!choice!"=="6" goto END
echo.
echo Invalid choice, try again.
timeout /t 2 >nul
goto MENU


rem ============================================================
:CHECK
cls
echo ================================================================
echo                      Environment Check
echo ================================================================
echo.

echo [1/6] Checking adb ...
where adb >nul 2>&1
if errorlevel 1 (
    echo   FAILED: adb not found. Install platform-tools and add to PATH.
    goto CHECK_END
)
echo   OK

echo [2/6] Checking device connection ...
set "SERIAL="
for /f "skip=1 tokens=1,2" %%a in ('adb devices 2^>nul') do (
    if "%%b"=="device" set "SERIAL=%%a"
)
if not defined SERIAL (
    echo   FAILED: no device in "device" state.
    echo           Check USB cable and debugging switch.
    echo           Try: adb kill-server  then retry.
    goto CHECK_END
)
echo   OK, device: !SERIAL!

echo [3/6] Checking local files ...
set "MODE="
if exist "%RUN_FILE%" set "MODE=run"
if defined MODE (
    for %%f in ("%RUN_FILE%") do echo   alice-pusher-bot.run : %%~zxf bytes
    echo   Will install using the self-extracting package.
) else (
    set "MISSING="
    if not exist "!BIN_FILE!"    set "MISSING=!MISSING! alice-pusher-bot"
    if not exist "!LIB_FILE!"    set "MISSING=!MISSING! libbearssl.so.0"
    if not exist "!HELPER_FILE!" set "MISSING=!MISSING! sms-ptrace"
    if defined MISSING (
        echo   FAILED: no .run package and missing:!MISSING!
        echo           Use extract_files.bat to unpack the .run first.
        goto CHECK_END
    )
    for %%f in ("!BIN_FILE!") do echo   alice-pusher-bot : %%~zxf bytes
    for %%f in ("!LIB_FILE!") do echo   libbearssl.so.0 : %%~zxf bytes
    for %%f in ("!HELPER_FILE!") do echo   sms-ptrace      : %%~zxf bytes
    echo   Will install using bare binary mode.
)

echo [4/6] Checking root permission ...
adb shell "id" 2>nul | findstr /i "uid=0" >nul
if errorlevel 1 (
    echo   WARNING: uid=0 not reported. Writing to /mnt/userdata may fail.
) else (
    echo   OK
)

echo [5/6] Checking device architecture ...
adb shell "uname -m" 2>nul | findstr /i "armv" >nul
if errorlevel 1 (
    echo   WARNING: uname -m is not armv*. Verify you connected the right device.
) else (
    echo   OK
)

echo [6/6] Checking target folder ...
adb shell "test -d %DEV_DIR% && echo   exists || echo   absent" 2>nul
adb shell "df -k /mnt/userdata 2>/dev/null | tail -n 1" 2>nul

echo.
echo Check finished.
:CHECK_END
echo.
pause
goto MENU


rem ============================================================
:INSTALL
cls
echo ================================================================
echo                      Install / Upgrade
echo ================================================================
echo.

set "MODE="
if exist "%RUN_FILE%" set "MODE=run"

if defined MODE goto INSTALL_RUN
goto INSTALL_BARE


rem ---------- Mode 1: self-extracting .run ----------
:INSTALL_RUN
echo Mode: self-extracting package.
echo This installs the binary, libbearssl.so.0 and sms-ptrace together,
echo and the generated autostart handles the library path correctly.
echo.

echo Step 1/6: Checking device ...
adb get-state >nul 2>&1
if errorlevel 1 (
    echo   FAILED: ADB not connected.
    goto INSTALL_END
)
echo   OK

echo Step 2/6: Stopping running instances ...
adb shell "killall alice-pusher-bot 2>/dev/null; killall sms-ptrace 2>/dev/null; true" >nul 2>&1
echo   Done

echo Step 3/6: Creating folder and uploading ...
adb shell "mkdir -p %DEV_DIR%" >nul 2>&1
adb push "%RUN_FILE%" "%DEV_RUN%" >nul
if errorlevel 1 (
    echo   FAILED: could not upload alice-pusher-bot.run
    goto INSTALL_END
)
adb shell "chmod 755 %DEV_RUN%" >nul 2>&1
for %%f in ("%RUN_FILE%") do echo   Uploaded %%~zxf bytes

echo Step 4/6: Cleaning legacy files ...
adb shell "rm -f /sbin/strace" >nul 2>&1
adb shell "sed -i '/\/sbin\/strace/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "sed -i '/\/sbin\/alice-pusher-bot/d' /etc/rc 2>/dev/null; true" >nul 2>&1
echo   Done

echo Step 5/6: First run to install autostart ...
adb shell "cd %DEV_DIR% && nohup /bin/sh %DEV_RUN% >%DEV_LOG% 2>&1 &" >nul 2>&1
echo   Started, waiting for init ...
timeout /t 8 >nul

echo Step 6/6: Install output ...
adb shell "tail -n 30 %DEV_LOG% 2>/dev/null" 2>nul
goto INSTALL_DONE


rem ---------- Mode 2: bare binary ----------
:INSTALL_BARE
echo Mode: bare binary.
echo Requires these three files in the same folder:
if not exist "!BIN_FILE!" (
    echo   [MISSING] alice-pusher-bot
    goto INSTALL_END
)
if not exist "!LIB_FILE!" (
    echo   [MISSING] libbearssl.so.0
    echo             Required dependency, the program will not start without it.
    goto INSTALL_END
)
if not exist "!HELPER_FILE!" (
    echo   [MISSING] sms-ptrace
    echo             Fetches SMS. Without it the service runs but receives nothing.
    goto INSTALL_END
)
echo.
echo NOTE: in bare mode the autostart generated by the program does not set
echo       LD_LIBRARY_PATH, so after a reboot libbearssl.so.0 may not be
echo       found. This script writes an extra fallback autostart line.
echo.
set /p "go=Continue? (y/N): "
if /i not "!go!"=="y" goto INSTALL_END

echo.
echo Step 1/7: Checking device ...
adb get-state >nul 2>&1
if errorlevel 1 (
    echo   FAILED: ADB not connected.
    goto INSTALL_END
)
echo   OK

echo Step 2/7: Stopping running instances ...
adb shell "killall alice-pusher-bot 2>/dev/null; killall sms-ptrace 2>/dev/null; true" >nul 2>&1
echo   Done

echo Step 3/7: Creating folder ...
adb shell "mkdir -p %DEV_DIR%" >nul 2>&1
adb shell "test -d %DEV_DIR%" >nul 2>&1
if errorlevel 1 (
    echo   FAILED: cannot create %DEV_DIR%
    echo           Make sure the device is rooted and /mnt/userdata is writable.
    goto INSTALL_END
)
echo   Done

echo Step 4/7: Uploading files ...
adb push "!BIN_FILE!" "%DEV_BIN%" >nul
if errorlevel 1 (
    echo   FAILED: upload of main binary failed.
    goto INSTALL_END
)
adb push "!LIB_FILE!" "%DEV_LIB%" >nul
if errorlevel 1 (
    echo   FAILED: upload of libbearssl.so.0 failed.
    goto INSTALL_END
)
adb push "!HELPER_FILE!" "%DEV_HELPER%" >nul
if errorlevel 1 (
    echo   FAILED: upload of sms-ptrace failed.
    goto INSTALL_END
)
echo   Done

echo Step 5/7: Setting permissions ...
adb shell "chmod 755 %DEV_BIN% %DEV_LIB% %DEV_HELPER%" >nul 2>&1
adb shell "ls -l %DEV_DIR%" 2>nul
echo   Done

echo Step 6/7: Cleaning legacy and writing fallback autostart ...
adb shell "rm -f /sbin/strace" >nul 2>&1
adb shell "sed -i '/\/sbin\/strace/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "sed -i '/\/sbin\/alice-pusher-bot/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "sed -i '/alice_pusher_libpath/d' /etc/rc 2>/dev/null; true" >nul 2>&1

set "RC_FRAG=%TEMP%\alice_pusher_rc_frag.txt"
> "%RC_FRAG%" echo # alice_pusher_libpath
>> "%RC_FRAG%" echo cd %DEV_DIR% ^&^& LD_LIBRARY_PATH=%DEV_DIR% ALICE_PUSHER_TRACE_HELPER=%DEV_HELPER% %DEV_BIN% -w --start-service -L %DEV_PORT% ^>^> /tmp/alice_pusher_autostart.out 2^>^&1 ^&
adb push "%RC_FRAG%" /tmp/alice_pusher_rc_frag.txt >nul 2>&1
if errorlevel 1 (
    echo   WARNING: could not push autostart fragment, skipped.
) else (
    adb shell "cat /tmp/alice_pusher_rc_frag.txt >> /etc/rc; rm -f /tmp/alice_pusher_rc_frag.txt" >nul 2>&1
    echo   Fallback autostart written
)
del "%RC_FRAG%" >nul 2>&1
echo   Done

echo Step 7/7: First run to install autostart ...
adb shell "cd %DEV_DIR% && LD_LIBRARY_PATH=%DEV_DIR% ALICE_PUSHER_TRACE_HELPER=%DEV_HELPER% nohup %DEV_BIN% >%DEV_LOG% 2>&1 &" >nul 2>&1
echo   Started, waiting for init ...
timeout /t 8 >nul
echo.
echo Install output:
adb shell "tail -n 30 %DEV_LOG% 2>/dev/null" 2>nul
goto INSTALL_DONE


:INSTALL_DONE
echo.
echo ================================================================
echo   Install finished
echo ================================================================
echo   Program dir : /mnt/userdata/alice_pusher
echo   Config file : /mnt/userdata/etc_rw/alice_pusher.conf
echo   Runtime log : /tmp/alice_pusher.log
echo   Default port: %DEV_PORT%
echo.
echo   Open http://DEVICE-IP:%DEV_PORT% to configure push targets.
echo.
:INSTALL_END
echo.
pause
goto MENU


rem ============================================================
:STATUS
cls
echo ================================================================
echo                        Status
echo ================================================================
echo.
echo --- Processes ---
adb shell "ps 2>/dev/null | grep alice | grep -v grep" 2>nul
echo.
echo --- Program folder ---
adb shell "ls -l %DEV_DIR% 2>/dev/null" 2>nul
echo.
echo --- Autostart script ---
adb shell "cat %DEV_DIR%/global.sh 2>/dev/null | head -n 20" 2>nul
echo.
echo --- /etc/rc entries ---
adb shell "grep -n alice /etc/rc 2>/dev/null" 2>nul
echo.
echo --- Listening ports ---
adb shell "netstat -lntp 2>/dev/null | grep alice" 2>nul
echo.
pause
goto MENU


rem ============================================================
:STOP
cls
echo ================================================================
echo                      Stop Service
echo ================================================================
echo.
adb shell "killall alice-pusher-bot 2>/dev/null; killall sms-ptrace 2>/dev/null; true" >nul 2>&1
timeout /t 2 >nul
echo Stop signal sent. Remaining processes:
adb shell "ps 2>/dev/null | grep alice | grep -v grep" 2>nul
echo.
pause
goto MENU


rem ============================================================
:UNINSTALL
cls
echo ================================================================
echo                       Uninstall
echo ================================================================
echo.
echo This will:
echo   1. Stop the running service
echo   2. Delete /mnt/userdata/alice_pusher
echo   3. Remove autostart entries from /etc/rc
echo   4. Remove runtime files under /tmp
echo.
echo The config file alice_pusher.conf is KEPT by default.
echo.
set /p "confirm=Confirm uninstall? (y/N): "
if /i not "!confirm!"=="y" (
    echo Cancelled.
    pause
    goto MENU
)

echo.
echo Step 1/4: Stopping service ...
adb shell "killall alice-pusher-bot 2>/dev/null; killall sms-ptrace 2>/dev/null; true" >nul 2>&1

echo Step 2/4: Deleting program folder ...
adb shell "rm -rf %DEV_DIR%" >nul 2>&1

echo Step 3/4: Removing autostart entries ...
adb shell "sed -i '/alice_pusher/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "sed -i '/alice-pusher-bot/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "rm -f /mnt/userdata/alice_pusher_autostart.sh" >nul 2>&1
adb shell "rm -f /mnt/userdata/alice-pusher-bot /mnt/userdata/alice-pusher-bot.run" >nul 2>&1

echo Step 4/4: Removing runtime files ...
adb shell "rm -f /tmp/alice_pusher.log /tmp/alice_pusher.log.lock /tmp/alice_pusher_service.pid /tmp/zte_strace.pid /tmp/alice-pusher-bot /tmp/alice-pusher-bot.sms-ptrace" >nul 2>&1

echo.
echo Uninstall finished. Verification:
adb shell "ls %DEV_DIR% 2>/dev/null || echo   program folder removed" 2>nul
adb shell "grep -n alice /etc/rc 2>/dev/null || echo   no entries left in /etc/rc" 2>nul
echo.
pause
goto MENU


rem ============================================================
:LOGS
cls
echo ================================================================
echo                         Logs
echo ================================================================
echo.
echo --- /tmp/alice_pusher.log (last 50 lines) ---
adb shell "tail -n 50 /tmp/alice_pusher.log 2>/dev/null || echo no log file" 2>nul
echo.
echo --- install output (last 20 lines) ---
adb shell "tail -n 20 /tmp/alice_pusher_install.log 2>/dev/null || echo none" 2>nul
echo.
pause
goto MENU


rem ============================================================
:END
endlocal
exit /b 0
