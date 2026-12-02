@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion
title 从 .run 提取安装文件

rem ============================================================
rem  从 alice-pusher-bot.run 中提取安装所需的三个文件：
rem    alice-pusher-bot
rem    libbearssl.so.0
rem    sms-ptrace
rem  提取到本脚本所在目录，供 安装工具.bat 使用。
rem ============================================================

set "SCRIPT_DIR=%~dp0"
set "RUN_FILE=%~1"

if not defined RUN_FILE set "RUN_FILE=%SCRIPT_DIR%alice-pusher-bot.run"

echo ================================================================
echo            从 .run 提取安装文件
echo ================================================================
echo.

if not exist "%RUN_FILE%" (
    echo 错误：找不到 %RUN_FILE%
    echo.
    echo 用法：把 alice-pusher-bot.run 与本脚本放在同一目录后直接运行，
    echo       或将 .run 的完整路径拖到本脚本上。
    goto END
)
echo 源文件：%RUN_FILE%
for %%f in ("%RUN_FILE%") do echo 大小  ：%%~zf 字节
echo.

where powershell >nul 2>&1
if errorlevel 1 (
    echo 错误：需要 PowerShell 才能解包。
    goto END
)

echo 正在解包 ...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ErrorActionPreference='Stop';" ^
  "$run='%RUN_FILE%';" ^
  "$out='%SCRIPT_DIR%';" ^
  "$bytes=[System.IO.File]::ReadAllBytes($run);" ^
  "$zipStart=-1;" ^
  "for($i=0;$i -lt $bytes.Length-4;$i++){ if($bytes[$i] -eq 0x50 -and $bytes[$i+1] -eq 0x4B -and $bytes[$i+2] -eq 0x03 -and $bytes[$i+3] -eq 0x04){ $zipStart=$i; break } }" ^
  "if($zipStart -lt 0){ throw '未在 .run 中找到 zip 载荷' }" ^
  "$tmp=Join-Path $env:TEMP ('apb_'+[guid]::NewGuid().ToString('N')+'.zip');" ^
  "[System.IO.File]::WriteAllBytes($tmp, $bytes[$zipStart..($bytes.Length-1)]);" ^
  "Add-Type -AssemblyName System.IO.Compression.FileSystem;" ^
  "$arc=[System.IO.Compression.ZipFile]::OpenRead($tmp);" ^
  "foreach($e in $arc.Entries){" ^
  "  $dest=Join-Path $out ($e.Name);" ^
  "  [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e,$dest,$true);" ^
  "  Write-Host ('  提取: '+$e.Name+' ('+$e.Length+' 字节)')" ^
  "};" ^
  "$arc.Dispose(); Remove-Item $tmp -Force"

if errorlevel 1 (
    echo.
    echo 解包失败。
    goto END
)

echo.
echo 检查结果：
set "OK=1"
for %%n in (alice-pusher-bot libbearssl.so.0 sms-ptrace) do (
    if exist "%SCRIPT_DIR%%%n" (
        for %%f in ("%SCRIPT_DIR%%%n") do echo   [OK]   %%n  %%~zf 字节
    ) else (
        echo   [缺失] %%n
        set "OK=0"
    )
)

echo.
if "!OK!"=="1" (
    echo 三个文件已就绪，可直接运行 安装工具.bat。
) else (
    echo 有文件缺失，请检查 .run 是否完整。
)

:END
echo.
pause
endlocal
exit /b 0
