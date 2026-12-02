@echo off
setlocal enabledelayedexpansion
title Alice Pusher Bot 启动诊断

rem ============================================================
rem  逐条测试启动链路上的每个环节，定位程序起不来的原因。
rem  每一步都会把真实输出打印出来，不需要猜。
rem ============================================================

set "DEV_DIR=/mnt/userdata/alice_pusher"

echo ================================================================
echo                    Alice Pusher Bot 启动诊断
echo ================================================================
echo.

adb get-state >nul 2>&1
if errorlevel 1 (
    echo 错误：ADB 未连接。
    goto END
)

echo [1] 程序文件是否存在、是否可执行
adb shell "ls -l %DEV_DIR%/alice-pusher-bot"
echo.

echo [2] 直接在前台运行，看真实报错
echo     预期：正常时打印用法或启动信息后退出；报错则直接看到原因
echo     ---- 输出开始 ----
adb shell "cd %DEV_DIR% && LD_LIBRARY_PATH=%DEV_DIR% ./alice-pusher-bot --mode=send_once 2>&1"
echo     ---- 输出结束 ----
echo.

echo [3] 不带库路径运行，对比是否缺库
echo     ---- 输出开始 ----
adb shell "cd %DEV_DIR% && ./alice-pusher-bot --mode=send_once 2>&1"
echo     ---- 输出结束 ----
echo.

echo [4] 检查启动依赖的命令是否存在
for %%c in (nohup setsid sh cat tr kill) do (
    adb shell "command -v %%c >/dev/null 2>&1 && echo   %%c: OK || echo   %%c: MISSING"
)
echo.

echo [5] 检查 /tmp 是否可写
adb shell "touch /tmp/_apb_test 2>&1 && echo   /tmp 可写 && rm -f /tmp/_apb_test || echo   /tmp 不可写"
echo.

echo [6] 检查 /mnt/userdata 是否可写
adb shell "touch %DEV_DIR/_apb_test 2>&1 && echo   目录可写 && rm -f %DEV_DIR/_apb_test || echo   目录不可写"
echo.

echo [7] 检查动态库依赖
adb shell "for f in %DEV_DIR%/alice-pusher-bot %DEV_DIR%/libbearssl.so.0 %DEV_DIR%/sms-ptrace; do echo --- $f; strings $f 2>/dev/null | grep -E '^lib.*\.so' | sort -u; done"
echo.

echo [8] 对比系统里已有的库
adb shell "ls -l /lib/libbearssl.so.0 /usr/lib/libbearssl.so.0 2>/dev/null || echo   系统无 libbearssl"
adb shell "ls /lib | grep -E 'libc|libpthread|libgcc' "
echo.

echo [9] 前台运行并后台化，测试 nohup 方案
adb shell "cd %DEV_DIR% && LD_LIBRARY_PATH=%DEV_DIR% nohup ./alice-pusher-bot -w >> /tmp/_apb_bg.log 2>&1 & sleep 3; cat /tmp/_apb_bg.log 2>/dev/null; echo ---; ls -l /tmp/_apb_bg.log 2>/dev/null"
echo.

echo 诊断结束。请把上面所有输出发回。
echo.
:END
pause
endlocal
exit /b 0
