@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion
title Alice Pusher Bot 安装工具

rem ============================================================
rem  Alice Pusher Bot 安装 / 升级 / 卸载工具
rem  需要：adb 在 PATH 中；设备已开启 ADB 调试且默认 root
rem  依赖：同目录放 alice-pusher-bot.run 即可（推荐）
rem        或放 alice-pusher-bot、libbearssl.so.0、sms-ptrace 三个文件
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

:MENU
cls
echo ================================================================
echo              Alice Pusher Bot 安装工具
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
:CHECK
cls
echo ================================================================
echo                        环境检查
echo ================================================================
echo.

echo [1/6] 检查 adb ...
where adb >nul 2>&1
if errorlevel 1 (
    echo   失败：找不到 adb，请安装 platform-tools 并加入 PATH。
    goto CHECK_END
)
echo   通过

echo [2/6] 检查设备连接 ...
set "SERIAL="
for /f "skip=1 tokens=1,2" %%a in ('adb devices 2^>nul') do (
    if "%%b"=="device" set "SERIAL=%%a"
)
if not defined SERIAL (
    echo   失败：没有处于 device 状态的设备。
    echo         检查 USB 线与调试开关，可试 adb kill-server 后重试。
    goto CHECK_END
)
echo   通过，设备：!SERIAL!

echo [3/6] 检查本机文件 ...
set "MODE="
if exist "%RUN_FILE%" set "MODE=run"
if defined MODE (
    for %%f in ("%RUN_FILE%") do echo   alice-pusher-bot.run : %%~zxf 字节
    echo   将使用自解压包方式安装。
) else (
    set "MISSING="
    if not exist "!BIN_FILE!"    set "MISSING=!MISSING! alice-pusher-bot"
    if not exist "!LIB_FILE!"    set "MISSING=!MISSING! libbearssl.so.0"
    if not exist "!HELPER_FILE!" set "MISSING=!MISSING! sms-ptrace"
    if defined MISSING (
        echo   失败：既没有 .run，同目录也缺少：!MISSING!
        goto CHECK_END
    )
    for %%f in ("!BIN_FILE!") do echo   alice-pusher-bot : %%~zxf 字节
    for %%f in ("!LIB_FILE!") do echo   libbearssl.so.0 : %%~zxf 字节
    for %%f in ("!HELPER_FILE!") do echo   sms-ptrace      : %%~zxf 字节
)

echo [4/6] 检查 root 权限 ...
adb shell "id" 2>nul | findstr /i "uid=0" >nul
if errorlevel 1 (
    echo   警告：未显示 uid=0，写入 /mnt/userdata 可能失败。
) else (
    echo   通过
)

echo [5/6] 检查设备架构 ...
adb shell "uname -m" 2>nul | findstr /i "armv" >nul
if errorlevel 1 (
    echo   警告：uname -m 不是 armv*，请确认连接的是目标设备。
) else (
    echo   通过
)

echo [6/6] 检查目标目录与空间 ...
adb shell "test -d %DEV_DIR% && echo 已存在 || echo 不存在" 2>nul
adb shell "df -k /mnt/userdata 2>/dev/null | tail -n 1" 2>nul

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
echo                      安装 / 升级
echo ================================================================
echo.

set "MODE="
if exist "%RUN_FILE%" set "MODE=run"

if defined MODE goto INSTALL_RUN
goto INSTALL_BARE


rem ---------- 方式一：.run ----------
:INSTALL_RUN
echo 使用自解压包安装。
echo 该方式会一并装好程序、libbearssl.so.0 与 sms-ptrace，
echo 且程序生成的开机自启动能正确处理库路径。
echo.

echo 步骤 1/6：检查设备 ...
adb get-state >nul 2>&1
if errorlevel 1 (
    echo   失败：ADB 未连接。
    goto INSTALL_END
)
echo   通过

echo 步骤 2/6：停止正在运行的实例 ...
adb shell "killall alice-pusher-bot 2>/dev/null; killall sms-ptrace 2>/dev/null; true" >nul 2>&1
echo   完成

echo 步骤 3/6：创建目录并上传 ...
adb shell "mkdir -p %DEV_DIR%" >nul 2>&1
adb push "%RUN_FILE%" "%DEV_RUN%" >nul
if errorlevel 1 (
    echo   失败：上传 alice-pusher-bot.run 失败。
    goto INSTALL_END
)
adb shell "chmod 755 %DEV_RUN%" >nul 2>&1
for %%f in ("%RUN_FILE%") do echo   已上传 %%~zxf 字节

echo 步骤 4/6：清理旧版遗留 ...
adb shell "rm -f /sbin/strace" >nul 2>&1
adb shell "sed -i '/\/sbin\/strace/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "sed -i '/\/sbin\/alice-pusher-bot/d' /etc/rc 2>/dev/null; true" >nul 2>&1
echo   完成

echo 步骤 5/6：首次运行，完成持久化与自启动安装 ...
adb shell "cd %DEV_DIR% && nohup /bin/sh %DEV_RUN% >%DEV_LOG% 2>&1 &" >nul 2>&1
echo   已启动，等待初始化 ...
timeout /t 8 >nul

echo 步骤 6/6：查看输出 ...
adb shell "tail -n 30 %DEV_LOG% 2>/dev/null" 2>nul
goto INSTALL_DONE


rem ---------- 方式二：裸程序 ----------
:INSTALL_BARE
echo 使用裸程序方式安装。
echo 需要同目录的三个文件：
if not exist "!BIN_FILE!" (
    echo   [缺失] alice-pusher-bot
    goto INSTALL_END
)
if not exist "!LIB_FILE!" (
    echo   [缺失] libbearssl.so.0
    echo          必需依赖，缺失时程序无法启动。
    goto INSTALL_END
)
if not exist "!HELPER_FILE!" (
    echo   [缺失] sms-ptrace
    echo          负责抓取短信，缺失时能启动但收不到短信。
    goto INSTALL_END
)
echo.
echo 注意：裸程序方式下程序自身生成的自启动不带 LD_LIBRARY_PATH，
echo       重启后可能找不到 libbearssl.so.0 而启动失败。
echo       本脚本会额外写入一行带库路径的保底启动项。
echo.
set /p "go=确认继续？(y/N): "
if /i not "!go!"=="y" goto INSTALL_END

echo.
echo 步骤 1/7：检查设备 ...
adb get-state >nul 2>&1
if errorlevel 1 (
    echo   失败：ADB 未连接。
    goto INSTALL_END
)
echo   通过

echo 步骤 2/7：停止正在运行的实例 ...
adb shell "killall alice-pusher-bot 2>/dev/null; killall sms-ptrace 2>/dev/null; true" >nul 2>&1
echo   完成

echo 步骤 3/7：创建目录 ...
adb shell "mkdir -p %DEV_DIR%" >nul 2>&1
adb shell "test -d %DEV_DIR%" >nul 2>&1
if errorlevel 1 (
    echo   失败：无法创建 %DEV_DIR%
    echo         请确认设备已 root 且 /mnt/userdata 可写。
    goto INSTALL_END
)
echo   完成

echo 步骤 4/7：上传文件 ...
adb push "!BIN_FILE!" "%DEV_BIN%" >nul
if errorlevel 1 (
    echo   失败：上传主程序失败。
    goto INSTALL_END
)
adb push "!LIB_FILE!" "%DEV_LIB%" >nul
if errorlevel 1 (
    echo   失败：上传 libbearssl.so.0 失败。
    goto INSTALL_END
)
adb push "!HELPER_FILE!" "%DEV_HELPER%" >nul
if errorlevel 1 (
    echo   失败：上传 sms-ptrace 失败。
    goto INSTALL_END
)
echo   完成

echo 步骤 5/7：设置权限 ...
adb shell "chmod 755 %DEV_BIN% %DEV_LIB% %DEV_HELPER%" >nul 2>&1
adb shell "ls -l %DEV_DIR%" 2>nul
echo   完成

echo 步骤 6/7：清理旧版并写入保底启动项 ...
adb shell "rm -f /sbin/strace" >nul 2>&1
adb shell "sed -i '/\/sbin\/strace/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "sed -i '/\/sbin\/alice-pusher-bot/d' /etc/rc 2>/dev/null; true" >nul 2>&1
adb shell "sed -i '/alice_pusher_libpath/d' /etc/rc 2>/dev/null; true" >nul 2>&1

set "RC_FRAG=%TEMP%\alice_pusher_rc_frag.txt"
> "%RC_FRAG%" echo # alice_pusher_libpath
>> "%RC_FRAG%" echo cd %DEV_DIR% ^&^& LD_LIBRARY_PATH=%DEV_DIR% ALICE_PUSHER_TRACE_HELPER=%DEV_HELPER% %DEV_BIN% -w --start-service -L 51402 ^>^> /tmp/alice_pusher_autostart.out 2^>^&1 ^&
adb push "%RC_FRAG%" /tmp/alice_pusher_rc_frag.txt >nul 2>&1
if errorlevel 1 (
    echo   警告：推送启动片段失败，已跳过保底启动项。
) else (
    adb shell "cat /tmp/alice_pusher_rc_frag.txt >> /etc/rc; rm -f /tmp/alice_pusher_rc_frag.txt" >nul 2>&1
    echo   已写入保底启动项
)
del "%RC_FRAG%" >nul 2>&1
echo   完成

echo 步骤 7/7：首次运行，完成持久化与自启动安装 ...
adb shell "cd %DEV_DIR% && LD_LIBRARY_PATH=%DEV_DIR% ALICE_PUSHER_TRACE_HELPER=%DEV_HELPER% nohup %DEV_BIN% >%DEV_LOG% 2>&1 &" >nul 2>&1
echo   已启动，等待初始化 ...
timeout /t 8 >nul
echo.
echo 安装输出：
adb shell "tail -n 30 %DEV_LOG% 2>/dev/null" 2>nul
goto INSTALL_DONE


:INSTALL_DONE
echo.
echo ================================================================
echo   安装完成
echo ================================================================
echo   程序目录 : /mnt/userdata/alice_pusher
echo   配置文件 : /mnt/userdata/etc_rw/alice_pusher.conf
echo   运行日志 : /tmp/alice_pusher.log
echo   默认端口 : 51402
echo.
echo   浏览器访问  http://设备IP:51402  配置推送任务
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
adb shell "ps 2>/dev/null | grep alice | grep -v grep" 2>nul
echo.
echo --- 程序目录 ---
adb shell "ls -l %DEV_DIR% 2>/dev/null" 2>nul
echo.
echo --- 自启动脚本 ---
adb shell "cat %DEV_DIR%/global.sh 2>/dev/null | head -n 20" 2>nul
echo.
echo --- /etc/rc 相关行 ---
adb shell "grep -n alice /etc/rc 2>/dev/null" 2>nul
echo.
echo --- 监听端口 ---
adb shell "netstat -lntp 2>/dev/null | grep alice" 2>nul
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
adb shell "killall alice-pusher-bot 2>/dev/null; killall sms-ptrace 2>/dev/null; true" >nul 2>&1
timeout /t 2 >nul
echo 已发送停止信号，当前进程：
adb shell "ps 2>/dev/null | grep alice | grep -v grep" 2>nul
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
adb shell "killall alice-pusher-bot 2>/dev/null; killall sms-ptrace 2>/dev/null; true" >nul 2>&1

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
echo 卸载完成。检查结果：
adb shell "ls %DEV_DIR% 2>/dev/null || echo   程序目录已删除" 2>nul
adb shell "grep -n alice /etc/rc 2>/dev/null || echo   /etc/rc 无相关条目" 2>nul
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
echo --- /tmp/alice_pusher.log 最后 50 行 ---
adb shell "tail -n 50 /tmp/alice_pusher.log 2>/dev/null || echo 日志不存在" 2>nul
echo.
echo --- 安装输出最后 20 行 ---
adb shell "tail -n 20 /tmp/alice_pusher_install.log 2>/dev/null || echo 无" 2>nul
echo.
pause
goto MENU


rem ============================================================
:END
endlocal
exit /b 0
