@echo off
setlocal enabledelayedexpansion
title Alice Pusher Bot 安装工具

rem ============================================================
rem  Alice Pusher Bot 安装 / 升级 / 卸载工具
rem
rem  设计说明：
rem  设备端 busybox 普遍缺少 unzip，无法直接运行 .run 自解压包。
rem  因此本脚本在本地（Windows）先把 .run 解开，再把解出的文件
rem  逐个推送到设备，不依赖设备端的解包能力。
rem
rem  依赖（与本脚本同目录）：
rem    alice-pusher-bot.run    必需，脚本会自行解包
rem  或预先解好的三个文件：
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
set "DEV_BIN=%DEV_DIR%/alice-pusher-bot"
set "DEV_LIB=%DEV_DIR%/libbearssl.so.0"
set "DEV_HELPER=%DEV_DIR%/sms-ptrace"
set "DEV_LOG=/tmp/alice_pusher_install.log"
set "DEV_PORT=51402"

:MENU
cls
echo ================================================================
echo                  Alice Pusher Bot 安装工具
echo ================================================================
echo.
echo   [0] 检查环境
echo   [1] 安装 / 升级
echo   [2] 查看运行状态
echo   [3] 停止服务
echo   [4] 卸载
echo   [5] 查看日志
echo   [6] 退出
echo.
echo   安装目标：/mnt/userdata/alice_pusher
echo.
set /p "choice=请选择 (0-6): "

if "!choice!"=="0" goto CHECK
if "!choice!"=="1" goto INSTALL
if "!choice!"=="2" goto STATUS
if "!choice!"=="3" goto STOP
if "!choice!"=="4" goto UNINSTALL
if "!choice!"=="5" goto LOGS
if "!choice!"=="6" goto END
echo.
echo 无效的选择，请重新输入。
timeout /t 2 >nul
goto MENU


rem ============================================================
rem  本地解包：从 .run 中提取三个文件到脚本目录
rem ============================================================
:EXTRACT_LOCAL
echo 正在本地解包 .run ...
if not exist "%RUN_FILE%" (
    echo   失败：找不到 %RUN_FILE%
    exit /b 1
)
where powershell >nul 2>&1
if errorlevel 1 (
    echo   失败：需要 PowerShell 才能解包。
    exit /b 1
)

powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ErrorActionPreference='Stop';" ^
  "$run='%RUN_FILE%'; $out='%SCRIPT_DIR%';" ^
  "$bytes=[System.IO.File]::ReadAllBytes($run);" ^
  "$zipStart=-1;" ^
  "for($i=0;$i -lt $bytes.Length-4;$i++){ if($bytes[$i] -eq 0x50 -and $bytes[$i+1] -eq 0x4B -and $bytes[$i+2] -eq 0x03 -and $bytes[$i+3] -eq 0x04){ $zipStart=$i; break } }" ^
  "if($zipStart -lt 0){ throw '在 .run 中未找到 zip 载荷' }" ^
  "$tmp=Join-Path $env:TEMP ('apb_'+[guid]::NewGuid().ToString('N')+'.zip');" ^
  "$payload=New-Object byte[] ($bytes.Length-$zipStart);" ^
  "[Array]::Copy($bytes,$zipStart,$payload,0,$payload.Length);" ^
  "[System.IO.File]::WriteAllBytes($tmp,$payload);" ^
  "Add-Type -AssemblyName System.IO.Compression.FileSystem;" ^
  "$arc=[System.IO.Compression.ZipFile]::OpenRead($tmp);" ^
  "foreach($e in $arc.Entries){ $n=$e.Name; if($n -eq 'alice-pusher-bot' -or $n -eq 'libbearssl.so.0' -or $n -eq 'sms-ptrace'){ [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e,(Join-Path $out $n),$true); Write-Host ('  提取: '+$n+' ('+$e.Length+' 字节)') } };" ^
  "$arc.Dispose(); Remove-Item $tmp -Force"

if errorlevel 1 (
    echo   解包失败。
    exit /b 1
)

set "OK=1"
if not exist "%BIN_FILE%"    set "OK=0"
if not exist "%LIB_FILE%"    set "OK=0"
if not exist "%HELPER_FILE%" set "OK=0"
if "!OK!"=="0" (
    echo   失败：解包后缺少文件。
    exit /b 1
)
echo   解包完成。
exit /b 0


rem ============================================================
:CHECK
cls
echo ================================================================
echo                        环境检查
echo ================================================================
echo.

echo [1/7] 检查 adb ...
where adb >nul 2>&1
if errorlevel 1 (
    echo   失败：找不到 adb，请安装 platform-tools 并加入 PATH。
    goto CHECK_END
)
echo   通过

echo [2/7] 检查设备连接 ...
set "SERIAL="
for /f "skip=1 tokens=1,2" %%a in ('adb devices 2^>nul') do (
    if "%%b"=="device" set "SERIAL=%%a"
)
if not defined SERIAL (
    echo   失败：没有处于 device 状态的设备。
    goto CHECK_END
)
echo   通过，设备：!SERIAL!

echo [3/7] 检查本地文件 ...
if exist "%RUN_FILE%" (
    for %%f in ("%RUN_FILE%") do echo   alice-pusher-bot.run : %%~zf 字节
    echo   安装时会先在本地解包，再推送到设备。
) else (
    set "MISSING="
    if not exist "!BIN_FILE!"    set "MISSING=!MISSING! alice-pusher-bot"
    if not exist "!LIB_FILE!"    set "MISSING=!MISSING! libbearssl.so.0"
    if not exist "!HELPER_FILE!" set "MISSING=!MISSING! sms-ptrace"
    if defined MISSING (
        echo   失败：没有 .run，且缺少：!MISSING!
        goto CHECK_END
    )
    echo   本地已有三个文件，将直接推送。
)

echo [4/7] 检查 root 权限 ...
adb shell "id" 2>nul | findstr /i "uid=0" >nul
if errorlevel 1 (
    echo   警告：未显示 uid=0，写入 /mnt/userdata 可能失败。
) else (
    echo   通过
)

echo [5/7] 检查设备架构 ...
adb shell "uname -m" 2>nul | findstr /i "armv" >nul
if errorlevel 1 (
    echo   警告：uname -m 不是 armv*，请确认连接的是目标设备。
) else (
    echo   通过
)

echo [6/7] 检查目标目录 ...
adb shell "if [ -d %DEV_DIR% ]; then echo   已存在; else echo   不存在; fi" 2>nul

echo [7/7] 检查可用空间 ...
adb shell "df -k /mnt/userdata 2>/dev/null" 2>nul

echo.
echo 检查结束。
:CHECK_END
echo.
pause
goto MENU


rem ============================================================
:INSTALL
cls
echo ================================================================
echo                       安装 / 升级
echo ================================================================
echo.

echo 步骤 1/9：检查设备 ...
adb get-state >nul 2>&1
if errorlevel 1 (
    echo   失败：ADB 未连接。
    goto INSTALL_END
)
echo   通过

echo 步骤 2/9：准备本地文件 ...
set "LOCAL_OK=1"
if not exist "%BIN_FILE%"    set "LOCAL_OK=0"
if not exist "%LIB_FILE%"    set "LOCAL_OK=0"
if not exist "%HELPER_FILE%" set "LOCAL_OK=0"
if "!LOCAL_OK!"=="1" (
    echo   本地三个文件已就绪，跳过解包。
    goto INSTALL_READY
)
if not exist "%RUN_FILE%" (
    echo   失败：既没有 .run，也没有解好的三个文件。
    goto INSTALL_END
)
call :EXTRACT_LOCAL
if errorlevel 1 goto INSTALL_END

:INSTALL_READY
for %%f in ("%BIN_FILE%") do echo   alice-pusher-bot : %%~zf 字节
for %%f in ("%LIB_FILE%") do echo   libbearssl.so.0 : %%~zf 字节
for %%f in ("%HELPER_FILE%") do echo   sms-ptrace      : %%~zf 字节

echo 步骤 3/9：确认目标进程存在 ...
adb shell "ls -l /sbin/zte_mifi /sbin/zte_ufi 2>/dev/null" 2>nul
echo   （若两者都不存在，短信采集将无法工作，可在 WebUI 里改目标路径）

echo 步骤 4/9：停止正在运行的实例 ...
adb shell "for p in /proc/[0-9]*; do c=$(tr '\0' ' ' < \"$p/cmdline\" 2>/dev/null); case \"$c\" in *alice-pusher-bot*|*sms-ptrace*) kill \"${p#/proc/}\" 2>/dev/null ;; esac; done; true" >nul 2>&1
echo   完成

echo 步骤 5/9：创建目录 ...
adb shell "mkdir -p %DEV_DIR%" >nul 2>&1
adb shell "test -d %DEV_DIR%" >nul 2>&1
if errorlevel 1 (
    echo   失败：无法创建 %DEV_DIR%，请确认设备已 root 且 /mnt/userdata 可写。
    goto INSTALL_END
)
echo   完成

echo 步骤 6/9：推送文件 ...
adb push "%BIN_FILE%" "%DEV_BIN%" >nul
if errorlevel 1 (
    echo   失败：推送主程序失败。
    goto INSTALL_END
)
echo   主程序已推送
adb push "%LIB_FILE%" "%DEV_LIB%" >nul
if errorlevel 1 (
    echo   失败：推送 libbearssl.so.0 失败。
    goto INSTALL_END
)
echo   libbearssl.so.0 已推送
adb push "%HELPER_FILE%" "%DEV_HELPER%" >nul
if errorlevel 1 (
    echo   失败：推送 sms-ptrace 失败。
    goto INSTALL_END
)
echo   sms-ptrace 已推送

echo 步骤 7/9：设置权限 ...
adb shell "chmod 755 %DEV_BIN% %DEV_LIB% %DEV_HELPER%" >nul 2>&1
adb shell "ls -l %DEV_DIR%" 2>nul
echo   完成

echo 步骤 8/9：清理旧版遗留 ...
adb shell "rm -f /sbin/strace /sbin/alice-pusher-bot" >nul 2>&1
adb shell "sed -i '/\/sbin\/strace/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "sed -i '/\/sbin\/alice-pusher-bot/d' /etc/rc 2>/dev/null; true" >nul 2>&1
echo   完成

echo 步骤 9/9：启动并安装自启动 ...
echo   程序会自行写入 /mnt/userdata/alice_pusher/global.sh 并挂到 NV。
adb shell "cd %DEV_DIR% && LD_LIBRARY_PATH=%DEV_DIR% ALICE_PUSHER_TRACE_HELPER=%DEV_HELPER% nohup %DEV_BIN% >%DEV_LOG% 2>&1 &" >nul 2>&1
echo   已启动，等待初始化 ...
timeout /t 10 >nul

echo.
echo 安装输出：
adb shell "cat %DEV_LOG% 2>/dev/null" 2>nul
echo.
echo 当前进程：
adb shell "for p in /proc/[0-9]*; do c=$(tr '\0' ' ' < \"$p/cmdline\" 2>/dev/null); case \"$c\" in *alice*) echo \"${p#/proc/} $c\" ;; esac; done" 2>nul
echo.
echo 自启动脚本：
adb shell "cat %DEV_DIR%/global.sh 2>/dev/null" 2>nul

echo.
echo ================================================================
echo   安装完成
echo ================================================================
echo   程序目录：/mnt/userdata/alice_pusher
echo   配置文件：/mnt/userdata/etc_rw/alice_pusher.conf
echo   运行日志：/tmp/alice_pusher.log
echo   默认端口：%DEV_PORT%
echo.
echo   浏览器访问  http://设备IP:%DEV_PORT%  配置推送任务。
echo.
:INSTALL_END
echo.
pause
goto MENU


rem ============================================================
:STATUS
cls
echo ================================================================
echo                        运行状态
echo ================================================================
echo.
echo --- 进程 ---
adb shell "for p in /proc/[0-9]*; do c=$(tr '\0' ' ' < \"$p/cmdline\" 2>/dev/null); case \"$c\" in *alice*) echo \"${p#/proc/} $c\" ;; esac; done" 2>nul
echo.
echo --- 程序目录 ---
adb shell "ls -l %DEV_DIR% 2>/dev/null" 2>nul
echo.
echo --- 自启动脚本 ---
adb shell "cat %DEV_DIR%/global.sh 2>/dev/null" 2>nul
echo.
echo --- /etc/rc 相关行 ---
adb shell "grep -n alice /etc/rc 2>/dev/null" 2>nul
echo.
echo --- 运行日志 ---
adb shell "cat /tmp/alice_pusher.log 2>/dev/null" 2>nul
echo.
pause
goto MENU


rem ============================================================
:STOP
cls
echo ================================================================
echo                        停止服务
echo ================================================================
echo.
adb shell "for p in /proc/[0-9]*; do c=$(tr '\0' ' ' < \"$p/cmdline\" 2>/dev/null); case \"$c\" in *alice-pusher-bot*|*sms-ptrace*) kill \"${p#/proc/}\" 2>/dev/null ;; esac; done; true" >nul 2>&1
timeout /t 3 >nul
echo 已发送停止信号。当前进程：
adb shell "for p in /proc/[0-9]*; do c=$(tr '\0' ' ' < \"$p/cmdline\" 2>/dev/null); case \"$c\" in *alice*) echo \"${p#/proc/} $c\" ;; esac; done" 2>nul
echo.
pause
goto MENU


rem ============================================================
:UNINSTALL
cls
echo ================================================================
echo                          卸载
echo ================================================================
echo.
echo 将执行：
echo   1. 停止运行中的服务
echo   2. 删除 /mnt/userdata/alice_pusher
echo   3. 清理 /etc/rc 中的相关启动项
echo   4. 清理 /tmp 下的运行文件
echo.
echo 配置文件 alice_pusher.conf 默认保留。
echo.
set /p "confirm=确认卸载？(y/N): "
if /i not "!confirm!"=="y" (
    echo 已取消。
    pause
    goto MENU
)

echo.
echo 步骤 1/4：停止服务 ...
adb shell "for p in /proc/[0-9]*; do c=$(tr '\0' ' ' < \"$p/cmdline\" 2>/dev/null); case \"$c\" in *alice-pusher-bot*|*sms-ptrace*) kill \"${p#/proc/}\" 2>/dev/null ;; esac; done; true" >nul 2>&1

echo 步骤 2/4：删除程序目录 ...
adb shell "rm -rf %DEV_DIR%" >nul 2>&1

echo 步骤 3/4：清理启动项 ...
adb shell "sed -i '/alice_pusher/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "sed -i '/alice-pusher-bot/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "rm -f /mnt/userdata/alice_pusher_autostart.sh" >nul 2>&1
adb shell "rm -f /mnt/userdata/alice-pusher-bot /mnt/userdata/alice-pusher-bot.run" >nul 2>&1

echo 步骤 4/4：清理临时文件 ...
adb shell "rm -f /tmp/alice_pusher.log /tmp/alice_pusher.log.lock /tmp/alice_pusher_service.pid /tmp/zte_strace.pid /tmp/alice-pusher-bot /tmp/alice-pusher-bot.sms-ptrace" >nul 2>&1

echo.
echo 卸载完成。验证：
adb shell "ls %DEV_DIR% 2>/dev/null || echo   程序目录已删除" 2>nul
adb shell "grep -n alice /etc/rc 2>/dev/null || echo   /etc/rc 中已无相关条目" 2>nul
echo.
pause
goto MENU


rem ============================================================
:LOGS
cls
echo ================================================================
echo                          日志
echo ================================================================
echo.
echo --- /tmp/alice_pusher.log ---
adb shell "cat /tmp/alice_pusher.log 2>/dev/null || echo 日志不存在" 2>nul
echo.
echo --- /tmp/alice_pusher_install.log ---
adb shell "cat /tmp/alice_pusher_install.log 2>/dev/null || echo 无" 2>nul
echo.
echo --- /tmp/alice_pusher_autostart.out ---
adb shell "cat /tmp/alice_pusher_autostart.out 2>/dev/null || echo 无" 2>nul
echo.
pause
goto MENU


rem ============================================================
:END
endlocal
exit /b 0
