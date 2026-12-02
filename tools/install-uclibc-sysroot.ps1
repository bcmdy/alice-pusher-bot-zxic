#Requires -Version 5.1
<#
.SYNOPSIS
    把采集到的 ARM/uClibc 运行库安装进仓库自带交叉工具链的 sysroot。

.DESCRIPTION
    输入是 collect-uclibc.ps1 产出的目录（含 lib\ 与 manifest.json）。
    脚本会再次校验每个库的 ELF 头与 ABI，然后：
      - 拷贝 libNAME.so.N 到 <sysroot>\lib\；
      - 生成 -lNAME 需要的 libNAME.so（用副本，不用符号链接：
        本仓库 core.symlinks=false，符号链接在 Windows 上会被提交成文本文件）；
      - 可选同时补齐 <sysroot>\lib32 的缺失；
      - 最后核对 make.sh 的四项硬性检查是否齐备。

    所有过程都会同时打印到控制台并写入 logs\install-uclibc-<时间>.log。

.PARAMETER SourceDir
    collect-uclibc.ps1 的输出目录（其下有 lib\）。默认脚本目录下的 uclibc-stage。

.PARAMETER SysrootDir
    目标 sysroot，默认是仓库内 toolchain 的 sysroot。

.PARAMETER LogDir
    日志目录，默认是脚本目录下的 logs。

.PARAMETER DryRun
    只做校验与打印计划，不写任何文件。

.PARAMETER Force
    目标位置已存在同名真实文件时覆盖。默认遇到真实文件会跳过并告警。

.EXAMPLE
    .\install-uclibc-sysroot.ps1 -DryRun

.EXAMPLE
    .\install-uclibc-sysroot.ps1 -SourceDir D:\stage -Force
#>
[CmdletBinding()]
param(
    [string]$SourceDir,
    [string]$SysrootDir,
    [string]$LogDir,
    [switch]$DryRun,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch {
}

$script:LogFile = $null
# 注意：不要用 $script:SysrootDir，它和同名参数共用脚本作用域，会清空参数值。
$script:ResolvedSysroot = $null
$script:ToolchainRoot = $null

function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO', 'STEP', 'OK', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )

    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line = '[' + $stamp + '][' + $Level.PadRight(5) + '] ' + $Message

    $color = 'Gray'
    switch ($Level) {
        'STEP' { $color = 'Cyan' }
        'OK' { $color = 'Green' }
        'WARN' { $color = 'Yellow' }
        'ERROR' { $color = 'Red' }
        'INFO' { $color = 'Gray' }
    }
    try {
        Write-Host $line -ForegroundColor $color
    } catch {
        Write-Host $line
    }

    if ($script:LogFile) {
        try {
            $utf8 = New-Object System.Text.UTF8Encoding($false)
            [System.IO.File]::AppendAllText($script:LogFile, $line + "`r`n", $utf8)
        } catch {
        }
    }
}

function Initialize-LogFile {
    param([string]$Directory, [string]$Prefix)

    if (-not (Test-Path -LiteralPath $Directory)) {
        [void](New-Item -ItemType Directory -Path $Directory -Force)
    }

    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $script:LogFile = Join-Path $Directory ($Prefix + '-' + $stamp + '.log')
    [System.IO.File]::WriteAllText($script:LogFile, '', (New-Object System.Text.UTF8Encoding($false)))

    Write-Log ('日志文件：' + $script:LogFile)
    Write-Log ('PowerShell：' + $PSVersionTable.PSVersion.ToString())
}

function Get-ElfInfo {
    param([string]$Path)

    $info = [pscustomobject]@{
        Exists      = $false
        Size        = 0
        IsElf       = $false
        Is32Bit     = $false
        IsArm       = $false
        Flags       = 0
        HardFloat   = $false
        Uclibc      = ''
        GccComments = @()
        Ok          = $false
        Reason      = ''
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        $info.Reason = '文件不存在'
        return $info
    }

    $info.Exists = $true
    $item = Get-Item -LiteralPath $Path
    $info.Size = $item.Length

    if ($item.Length -lt 52) {
        $info.Reason = ('文件过小（' + $item.Length + ' 字节），疑似软链接文本')
        return $info
    }

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if (($bytes[0] -ne 0x7F) -or ($bytes[1] -ne 0x45) -or ($bytes[2] -ne 0x4C) -or ($bytes[3] -ne 0x46)) {
        $info.Reason = '不是 ELF 文件'
        return $info
    }

    $info.IsElf = $true
    $info.Is32Bit = ($bytes[4] -eq 1)
    $info.IsArm = ($bytes[18] -eq 0x28)
    $info.Flags = [BitConverter]::ToUInt32($bytes, 36)
    $info.HardFloat = (($info.Flags -band 0x40100000) -ne 0) -or (($info.Flags -band 0x00000400) -ne 0)

    $text = [System.Text.Encoding]::ASCII.GetString($bytes)
    $m = [regex]::Match($text, 'uClibc[ \-_]{1,3}(0\.9\.\d{1,2})|(?<![0-9.])(0\.9\.\d{1,2})(?![0-9.])')
    if ($m.Success) {
        $info.Uclibc = $m.Groups[1].Value
        if ([string]::IsNullOrEmpty($info.Uclibc)) { $info.Uclibc = $m.Groups[2].Value }
    }
    $info.GccComments = @([regex]::Matches($text, 'GCC:\s*\([^)]{1,80}\)') | ForEach-Object { $_.Value } | Select-Object -Unique)

    if (-not $info.Is32Bit) { $info.Reason = '不是 ELF32'; return $info }
    if (-not $info.IsArm) { $info.Reason = '不是 ARM 平台'; return $info }
    if ($info.HardFloat) {
        $info.Reason = ('带硬浮点/VFP 标记（e_flags=0x' + $info.Flags.ToString('x8') + '）')
        return $info
    }

    $info.Ok = $true
    return $info
}

# 需要安装的库：名字 -> 用途
$script:RequiredLibs = @('ld-uClibc.so.0', 'libc.so.0', 'libpthread.so.0', 'libgcc_s.so.1')
$script:OptionalLibs = @('libm.so.0', 'libdl.so.0', 'librt.so.0', 'libcrypt.so.0', 'libutil.so.0', 'libnsl.so.0', 'libresolv.so.0')

# libNAME.so.N -> 需要生成的 libNAME.so
function Get-DevLinkName {
    param([string]$LibName)

    if ($LibName -notmatch '^(lib.+?)\.so\.\d') { return $null }
    return ($Matches[1] + '.so')
}

function Invoke-Install {
    Write-Log '===== 检查输入 =====' 'STEP'

    if (-not (Test-Path -LiteralPath $SourceDir)) {
        throw ('源目录不存在：' + $SourceDir + '。请先运行 tools\collect-uclibc.ps1 采集。')
    }

    $sourceLibDir = Join-Path $SourceDir 'lib'
    if (-not (Test-Path -LiteralPath $sourceLibDir)) {
        throw ('源目录下没有 lib 子目录：' + $sourceLibDir)
    }

    $manifestPath = Join-Path $SourceDir 'manifest.json'
    if (Test-Path -LiteralPath $manifestPath) {
        try {
            $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
            Write-Log ('采集时间：' + $manifest.CollectedAt)
            Write-Log ('采集主机：' + $manifest.Host)
            if ($manifest.DeviceModel) { Write-Log ('设备型号：' + $manifest.DeviceModel) }
            if ($manifest.Uname) { Write-Log ('设备内核：' + $manifest.Uname) }
        } catch {
            Write-Log ('manifest.json 解析失败，忽略：' + $_.Exception.Message) 'WARN'
        }
    } else {
        Write-Log ('未找到 manifest.json，仅按文件内容校验：' + $manifestPath) 'WARN'
    }

    Write-Log '----- 校验源文件 -----' 'STEP'

    $valid = @{}
    $invalid = @()
    $missingRequired = @()

    foreach ($name in ($script:RequiredLibs + $script:OptionalLibs)) {
        $isRequired = ($script:RequiredLibs -contains $name)
        $path = Join-Path $sourceLibDir $name

        if (-not (Test-Path -LiteralPath $path)) {
            if ($isRequired) {
                Write-Log ('缺少必需库：' + $name) 'ERROR'
                $missingRequired += $name
            } else {
                Write-Log ('可选库不存在，跳过：' + $name)
            }
            continue
        }

        $info = Get-ElfInfo -Path $path
        if (-not $info.Ok) {
            Write-Log ($name + ' 校验失败：' + $info.Reason) 'ERROR'
            $invalid += $name
            if ($isRequired) { $missingRequired += $name }
            continue
        }

        $sha = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower()
        Write-Log ('  ' + $name.PadRight(20) + 'OK  ' + $info.Size.ToString().PadLeft(9) + ' 字节  e_flags=0x' + $info.Flags.ToString('x8')) 'OK'
        if ($info.Uclibc) { Write-Log ('       uClibc 标记：' + $info.Uclibc) }
        foreach ($comment in $info.GccComments) { Write-Log ('       编译注释：' + $comment) }
        $valid[$name] = [pscustomobject]@{
            Path = $path
            Info = $info
            Sha256 = $sha
        }
    }

    if ($missingRequired.Count -gt 0) {
        throw ('必需库不齐或校验失败：' + ($missingRequired -join ', ') + '。请重新采集。')
    }

    $flagGroups = @($valid.Values | ForEach-Object { '0x' + $_.Info.Flags.ToString('x8') } | Select-Object -Unique)
    if ($flagGroups.Count -gt 1) {
        Write-Log ('警告：e_flags 不一致：' + ($flagGroups -join ', ')) 'WARN'
    } else {
        Write-Log ('e_flags 一致：' + $flagGroups[0]) 'OK'
    }

    $versions = @($valid.Values | ForEach-Object { $_.Info.Uclibc } | Where-Object { $_ } | Select-Object -Unique)
    if ($versions.Count -eq 1) {
        if ($versions[0] -eq '0.9.33') {
            Write-Log 'uClibc 版本 0.9.33，与 sysroot 头文件一致' 'OK'
        } else {
            Write-Log ('提示：采集到的 uClibc 标记是 ' + $versions[0] + '，项目 sysroot 基于 0.9.33，请留意运行期兼容性') 'WARN'
        }
    } elseif ($versions.Count -gt 1) {
        Write-Log ('警告：uClibc 版本混杂：' + ($versions -join ', ')) 'WARN'
    }

    Write-Log '===== 检查目标 sysroot =====' 'STEP'
    Write-Log ('工具链根：' + $script:ToolchainRoot)
    Write-Log ('sysroot：' + $script:ResolvedSysroot)

    if (-not (Test-Path -LiteralPath $script:ResolvedSysroot)) {
        throw ('sysroot 不存在：' + $script:ResolvedSysroot + '。请确认在项目仓库根目录下运行，或显式指定 -SysrootDir。')
    }

    $targetLibDir = Join-Path $script:ResolvedSysroot 'lib'
    # libgcc.a 位于 host/usr/lib/gcc/<target>/<version>/，不在 host/usr/<target>/lib/gcc 下。
    $gccLibRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\toolchain\host\usr\lib\gcc'))
    $libgccA = $null
    if (Test-Path -LiteralPath $gccLibRoot) {
        $libgccA = Get-ChildItem -LiteralPath $gccLibRoot -Recurse -Filter 'libgcc.a' -File -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }
    $gccLibDir = $null
    if ($libgccA) { $gccLibDir = $libgccA.Directory }

    Write-Log '----- 安装前现状 -----' 'STEP'
    foreach ($name in $script:RequiredLibs) {
        $exists = Test-Path -LiteralPath (Join-Path $targetLibDir $name)
        Write-Log ('  ' + $name.PadRight(20) + $(if ($exists) { '已存在' } else { '缺失' }))
    }
    if ($libgccA) {
        Write-Log ('  libgcc.a            ' + '已存在（' + $libgccA.FullName + '）')
    } else {
        Write-Log '  libgcc.a            缺失（本次不做自动补齐，见文末说明）' 'WARN'
    }

    Write-Log '===== 写入 =====' 'STEP'
    if ($DryRun) {
        Write-Log '（DryRun：只打印计划，不写文件）' 'WARN'
    } elseif (-not (Test-Path -LiteralPath $targetLibDir)) {
        [void](New-Item -ItemType Directory -Path $targetLibDir -Force)
        Write-Log ('已创建目录：' + $targetLibDir) 'OK'
    }

    $written = @()

    foreach ($name in $valid.Keys) {
        $destination = Join-Path $targetLibDir $name
        $existingReal = (Test-Path -LiteralPath $destination) -and
                        (-not ((Get-Item -LiteralPath $destination).LinkType))

        if ($existingReal) {
            $existingSha = (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash.ToLower()
            if ($existingSha -eq $valid[$name].Sha256) {
                Write-Log ('  ' + $name + ' 已存在且内容一致，跳过') 'OK'
                $written += $name
                continue
            }
            if (-not $Force) {
                Write-Log ('  ' + $name + ' 已存在且内容不同，未覆盖（加 -Force 可覆盖）') 'WARN'
                continue
            }
            Write-Log ('  ' + $name + ' 已存在且内容不同，按 -Force 覆盖') 'WARN'
        }

        if ($DryRun) {
            Write-Log ('  计划拷贝：' + $valid[$name].Path + ' -> ' + $destination)
        } else {
            Copy-Item -LiteralPath $valid[$name].Path -Destination $destination -Force
            Write-Log ('  已拷贝：' + $name) 'OK'
        }
        $written += $name
    }

    Write-Log '----- 生成 -lNAME 所需的 libNAME.so -----' 'STEP'
    foreach ($name in $written) {
        $devName = Get-DevLinkName -LibName $name
        if (-not $devName) { continue }

        $devPath = Join-Path $targetLibDir $devName
        if ((Test-Path -LiteralPath $devPath) -and (-not $Force)) {
            Write-Log ('  ' + $devName + ' 已存在，跳过') 'OK'
            continue
        }

        if ($DryRun) {
            Write-Log ('  计划生成副本：' + $devName + ' <- ' + $name)
        } else {
            Copy-Item -LiteralPath (Join-Path $targetLibDir $name) -Destination $devPath -Force
            Write-Log ('  已生成副本：' + $devName + '（内容同 ' + $name + '）') 'OK'
        }
    }

    Write-Log '===== 验收 make.sh 的硬性检查 =====' 'STEP'
    $status = 0
    foreach ($name in @('ld-uClibc.so.0', 'libc.so.0', 'libgcc_s.so.1')) {
        $path = Join-Path $targetLibDir $name
        if (Test-Path -LiteralPath $path) {
            Write-Log ('  ok   ' + $path) 'OK'
        } else {
            Write-Log ('  FAIL ' + $path) 'ERROR'
            $status = 1
        }
    }

    $libcSo = Join-Path $targetLibDir 'libc.so'
    if (Test-Path -LiteralPath $libcSo) {
        Write-Log ('  ok   ' + $libcSo + '（-lc 需要）') 'OK'
    } else {
        Write-Log ('  FAIL ' + $libcSo + '（缺它链接会退回静态 libc.a，随后 DT_NEEDED 检查失败）') 'ERROR'
        $status = 1
    }

    if ($libgccA) {
        Write-Log ('  ok   ' + $libgccA.FullName) 'OK'
    } else {
        Write-Log '  FAIL 缺少 libgcc.a（make.sh 的 UCLIBC_RUNTIME_DIR 检查会失败）' 'ERROR'
        $status = 1
    }

    Write-Log '===== sysroot/lib 内容 =====' 'STEP'
    Get-ChildItem -LiteralPath $targetLibDir -File -ErrorAction SilentlyContinue |
        Sort-Object Name |
        ForEach-Object { Write-Log ('  ' + $_.Name.PadRight(26) + $_.Length.ToString().PadLeft(9) + ' 字节') }

    Write-Log '===== 后续步骤 =====' 'STEP'
    if ($status -eq 0) {
        Write-Log '四项检查全部通过。下一步在 Linux 环境（或远程 CI）执行 sh ./make.sh。' 'OK'
        Write-Log '若 $SDK_CC -print-sysroot 返回不存在的 /root/buildroot-... 路径，请显式指定：' 'OK'
        Write-Log ('  UCLIBC_SYSROOT=' + ($script:ResolvedSysroot -replace '\\', '/')) 'OK'
        if ($gccLibDir) {
            Write-Log ('  UCLIBC_RUNTIME_DIR=' + ($gccLibDir.FullName -replace '\\', '/')) 'OK'
        }
    } else {
        Write-Log '仍有检查未通过，暂不要提交，先按上面的 FAIL 项补齐。' 'ERROR'
    }

    Write-Log '注意：新增的 .so 是二进制文件，提交时用 git add -f 绕过 .gitignore，并确认没被 LFS 规则截走。' 'WARN'
    Write-Log '提示：sysroot/lib32 目前是指向 lib 的符号链接，本仓库 core.symlinks=false，Linux 检出后可能变成文本；如链接报 lib32 相关问题再单独处理。' 'WARN'

    return $status
}

try {
    $script:ToolchainRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\toolchain\host\usr\arm-buildroot-linux-uclibcgnueabi'))
    if ([string]::IsNullOrWhiteSpace($SysrootDir)) {
        $script:ResolvedSysroot = Join-Path $script:ToolchainRoot 'sysroot'
    } else {
        $script:ResolvedSysroot = [System.IO.Path]::GetFullPath($SysrootDir)
    }

    if ([string]::IsNullOrWhiteSpace($SourceDir)) {
        $SourceDir = Join-Path $PSScriptRoot 'uclibc-stage'
    }
    $SourceDir = [System.IO.Path]::GetFullPath($SourceDir)

    if ([string]::IsNullOrWhiteSpace($LogDir)) {
        $LogDir = Join-Path $PSScriptRoot 'logs'
    }

    Initialize-LogFile -Directory $LogDir -Prefix 'install-uclibc'
    Write-Log ('源目录：' + $SourceDir)

    $exitCode = Invoke-Install
    Write-Log ('===== 结束，退出码 ' + $exitCode + ' =====') 'STEP'
    Write-Log ('日志：' + $script:LogFile)
    exit $exitCode
} catch {
    $message = $_.Exception.Message
    try {
        Write-Log ('致命错误：' + $message) 'ERROR'
        Write-Log ('位置：' + $_.InvocationInfo.PositionMessage) 'ERROR'
        Write-Log ($_.ScriptStackTrace) 'ERROR'
        if ($script:LogFile) { Write-Log ('日志：' + $script:LogFile) 'ERROR' }
    } catch {
        Write-Host ('致命错误：' + $message) -ForegroundColor Red
    }
    exit 1
}
