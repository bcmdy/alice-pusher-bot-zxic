#Requires -Version 5.1
<#
.SYNOPSIS
    在挂着随身 WiFi 的远程电脑上，用 adb 采集 ARM/uClibc 运行库，校验 ABI 后打包。

.DESCRIPTION
    本脚本只做采集与校验，不改动项目里的任何文件。
    产出一个目录（默认 .\uclibc-stage），内含 lib\*.so* 与 manifest.json，
    可选再打成一个 zip，带回项目所在机器后交给
    tools\install-uclibc-sysroot.ps1 安装进交叉工具链的 sysroot。

    所有过程都会同时打印到控制台并写入 logs\collect-uclibc-<时间>.log。

.PARAMETER Serial
    adb 设备序列号。只接一台设备时可省略。

.PARAMETER AdbPath
    adb 可执行文件路径，默认使用 PATH 中的 adb。

.PARAMETER OutDir
    采集输出目录，默认是脚本所在目录下的 uclibc-stage。

.PARAMETER LogDir
    日志目录，默认是 <OutDir>\logs。

.PARAMETER Zip
    采集成功后额外打包一个 alice-uclibc-sysroot.zip。

.PARAMETER Force
    输出目录已存在时先清空再采集。

.EXAMPLE
    .\collect-uclibc.ps1 -Zip

.EXAMPLE
    .\collect-uclibc.ps1 -Serial 0123456789ABCDEF -OutDir D:\tmp\stage -Zip
#>
[CmdletBinding()]
param(
    [string]$Serial,
    [string]$AdbPath = 'adb',
    [string]$OutDir,
    [string]$LogDir,
    [switch]$Zip,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- 基础设置 --

try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch {
    # 控制台编码设不了不影响采集，忽略。
}

$script:AdbCommand = $null
$script:LogFile = $null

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
            # 日志写不进去也不能中断采集本身。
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

    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($script:LogFile, '', $utf8)

    Write-Log ('日志文件：' + $script:LogFile)
    Write-Log ('主机：' + $env:COMPUTERNAME + '  用户：' + $env:USERNAME)
    Write-Log ('PowerShell：' + $PSVersionTable.PSVersion.ToString() + '  OS：' + [System.Environment]::OSVersion.VersionString)
    Write-Log ('项目根目录：' + $script:RepoRoot)
}

# ------------------------------------------------------------ adb 调用封装 --

function Invoke-Adb {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [switch]$AllowFailure,
        [switch]$Quiet
    )

    $full = @()
    if ($Serial) { $full += @('-s', $Serial) }
    $full += $Arguments

    if (-not $Quiet) {
        Write-Log ('adb ' + ($full -join ' ')) 'STEP'
    }

    $output = & $script:AdbCommand @full 2>&1
    $code = $LASTEXITCODE

    if (-not $Quiet) {
        foreach ($item in $output) {
            if ($null -eq $item) { continue }
            $text = $item -as [string]
            if ([string]::IsNullOrWhiteSpace($text)) { continue }
            Write-Log ('  | ' + $text.TrimEnd())
        }
    }

    if (($code -ne 0) -and (-not $AllowFailure)) {
        throw ('adb 命令失败（exit=' + $code + '）：adb ' + ($full -join ' '))
    }

    return [pscustomobject]@{
        ExitCode = $code
        Lines    = $output
        Text     = (($output | ForEach-Object { $_ -as [string] }) -join "`n")
    }
}

function Resolve-Adb {
    param([string]$Candidate)

    if (Test-Path -LiteralPath $Candidate) {
        return (Resolve-Path -LiteralPath $Candidate).Path
    }
    $cmd = Get-Command $Candidate -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    # Candidate 是默认值 'adb' 时，再去常见位置找一遍。
    if ($Candidate -eq 'adb') {
        $common = @(
            (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'),
            (Join-Path $env:ProgramFiles 'Android\platform-tools\adb.exe'),
            (Join-Path ${env:ProgramFiles(x86)} 'Android\platform-tools\adb.exe'),
            (Join-Path $PSScriptRoot 'platform-tools\adb.exe'),
            (Join-Path $PSScriptRoot 'adb.exe'),
            'C:\adb\adb.exe',
            'C:\platform-tools\adb.exe',
            'D:\platform-tools\adb.exe'
        )
        foreach ($path in $common) {
            if ($path -and (Test-Path -LiteralPath $path)) {
                Write-Log ('在常见位置找到 adb：' + $path) 'OK'
                return (Resolve-Path -LiteralPath $path).Path
            }
        }

        $downloaded = Install-PlatformTools
        if ($downloaded) { return $downloaded }
    }

    throw ('找不到 adb：' + $Candidate + '。请安装 Android platform-tools，或用 -AdbPath 指定 adb.exe 的完整路径。')
}

# 常见位置都没有 adb 时，下载官方 platform-tools 到脚本目录下的 platform-tools。
function Install-PlatformTools {
    param()

    $target = Join-Path $PSScriptRoot 'platform-tools'
    $adbExe = Join-Path $target 'adb.exe'

    if (Test-Path -LiteralPath $adbExe) {
        return $adbExe
    }

    Write-Log '未找到 adb，尝试下载官方 platform-tools（约 10 MB）' 'WARN'

    $url = 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip'
    $zipPath = Join-Path $env:TEMP ('platform-tools-' + [guid]::NewGuid().ToString('N') + '.zip')

    try {
        $progress = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $url -OutFile $zipPath -UseBasicParsing -TimeoutSec 300
        } catch {
            # 某些环境（旧 .NET、代理、TLS 策略）下 Invoke-WebRequest 会握手失败，退到 curl.exe。
            Write-Log ('Invoke-WebRequest 失败：' + $_.Exception.Message + '，改用 curl.exe 重试') 'WARN'
            $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
            if (-not $curl) { throw }
            & $curl.Source -L --fail --retry 3 --max-time 300 -o $zipPath $url
            if ($LASTEXITCODE -ne 0) {
                throw ('curl.exe 下载失败（exit=' + $LASTEXITCODE + '）')
            }
        } finally {
            $ProgressPreference = $progress
        }

        if (-not (Test-Path -LiteralPath $zipPath)) {
            Write-Log '下载失败：未生成文件' 'ERROR'
            return $null
        }
        Write-Log ('已下载：' + $zipPath + '（' + (Get-Item -LiteralPath $zipPath).Length + ' 字节）') 'OK'

        $extractDir = Join-Path $env:TEMP ('platform-tools-extract-' + [guid]::NewGuid().ToString('N'))
        Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force

        $found = Get-ChildItem -LiteralPath $extractDir -Recurse -Filter 'adb.exe' -File -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if (-not $found) {
            Write-Log '压缩包内没有找到 adb.exe' 'ERROR'
            return $null
        }

        $parent = $found.Directory.FullName
        if (Test-Path -LiteralPath $target) {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
        Copy-Item -LiteralPath $parent -Destination $target -Recurse -Force
        Write-Log ('platform-tools 已安装到：' + $target) 'OK'

        if (Test-Path -LiteralPath $adbExe) {
            return $adbExe
        }
        return (Join-Path $target 'adb.exe')
    } catch {
        Write-Log ('下载 platform-tools 失败：' + $_.Exception.Message) 'ERROR'
        Write-Log '请手动下载 platform-tools 后用 -AdbPath 指定 adb.exe 路径。' 'ERROR'
        return $null
    } finally {
        if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue }
        if ($extractDir -and (Test-Path -LiteralPath $extractDir)) {
            Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-DeviceSerial {
    $result = Invoke-Adb -Arguments @('devices')
    $devices = @()
    foreach ($line in $result.Lines) {
        $text = ($line -as [string])
        if ($null -eq $text) { continue }
        if ($text -match '^\s*(\S+)\s+device\s*$') {
            $devices += $Matches[1]
        }
    }

    if ($Serial) {
        if ($devices -notcontains $Serial) {
            $joined = ($devices -join ', ')
            if ([string]::IsNullOrWhiteSpace($joined)) { $joined = '（无）' }
            throw ('指定的设备 ' + $Serial + ' 不在 adb devices 列表中。当前可用：' + $joined)
        }
        Write-Log ('使用指定设备：' + $Serial) 'OK'
        return
    }

    if ($devices.Count -eq 1) {
        Write-Log ('检测到唯一设备：' + $devices[0]) 'OK'
        return
    }
    if ($devices.Count -eq 0) {
        throw 'adb devices 里没有可用设备。请检查 USB 线、USB 调试开关，必要时先执行 adb kill-server 再重试。'
    }
    throw ('检测到多台设备：' + ($devices -join ', ') + '。请用 -Serial 指定其中一台。')
}

# ------------------------------------------------------------- 设备侧探测 --

function Test-RemoteFile {
    param([string]$RemotePath)

    $result = Invoke-Adb -Arguments @('shell', ('[ -f ' + $RemotePath + ' ] && echo YES || echo NO')) -AllowFailure -Quiet
    return ($result.Text -match 'YES')
}

function Find-RemotePath {
    param([string]$Name)

    foreach ($dir in @('/lib', '/usr/lib')) {
        $candidate = $dir + '/' + $Name
        if (Test-RemoteFile -RemotePath $candidate) {
            return $candidate
        }
    }
    return $null
}

function Invoke-RemoteShell {
    param([string]$Command)

    $result = Invoke-Adb -Arguments @('shell', $Command) -AllowFailure -Quiet
    return ($result.Text.Trim())
}

# --------------------------------------------------------------- 下载逻辑 --

function Save-AdbFile {
    param([string]$RemotePath, [string]$LocalPath)

    if (Test-Path -LiteralPath $LocalPath) {
        Remove-Item -LiteralPath $LocalPath -Force
    }

    $pull = Invoke-Adb -Arguments @('pull', $RemotePath, $LocalPath) -AllowFailure
    if (($pull.ExitCode -eq 0) -and (Test-Path -LiteralPath $LocalPath)) {
        return $true
    }
    return $false
}

# adb pull 在某些版本会把软链接当文本拷贝，这里用 exec-out cat 走二进制流兜底。
function Save-AdbFileBinary {
    param([string]$RemotePath, [string]$LocalPath)

    if (Test-Path -LiteralPath $LocalPath) {
        Remove-Item -LiteralPath $LocalPath -Force
    }

    $argsList = @()
    if ($Serial) { $argsList += @('-s', $Serial) }
    $argsList += @('exec-out', ('cat ' + $RemotePath))

    Write-Log ('adb ' + ($argsList -join ' ') + ' > ' + $LocalPath) 'STEP'

    $quoted = @()
    foreach ($arg in $argsList) {
        if ($arg -match '\s') { $quoted += ('"' + $arg + '"') } else { $quoted += $arg }
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:AdbCommand
    $psi.Arguments = ($quoted -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $process = [System.Diagnostics.Process]::Start($psi)
    $stream = [System.IO.File]::Create($LocalPath)
    try {
        $process.StandardOutput.BaseStream.CopyTo($stream)
    } finally {
        $stream.Flush()
        $stream.Close()
    }
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()

    if (-not [string]::IsNullOrWhiteSpace($stderr)) {
        Write-Log ('  | ' + $stderr.Trim()) 'WARN'
    }
    if ($process.ExitCode -ne 0) {
        throw ('exec-out cat 失败（exit=' + $process.ExitCode + '）：' + $RemotePath)
    }
    return $true
}

# ------------------------------------------------------------------ 校验 --

function Get-ElfInfo {
    param([string]$Path)

    $info = [pscustomobject]@{
        Exists       = $false
        Size         = 0
        IsElf        = $false
        Is32Bit      = $false
        IsArm        = $false
        Flags        = 0
        HardFloat    = $false
        UclibcMajor  = ''
        GccComments  = @()
        Ok           = $false
        Reason       = ''
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        $info.Reason = '文件不存在'
        return $info
    }

    $info.Exists = $true
    $item = Get-Item -LiteralPath $Path
    $info.Size = $item.Length

    if ($item.Length -lt 52) {
        $info.Reason = ('文件过小（' + $item.Length + ' 字节），疑似软链接文本或下载失败')
        return $info
    }

    $bytes = [System.IO.File]::ReadAllBytes($Path)

    if (($bytes[0] -ne 0x7F) -or ($bytes[1] -ne 0x45) -or ($bytes[2] -ne 0x4C) -or ($bytes[3] -ne 0x46)) {
        $head = [System.Text.Encoding]::ASCII.GetString($bytes, 0, [Math]::Min(64, $bytes.Length))
        $info.Reason = ('不是 ELF 文件，头部为：' + $head)
        return $info
    }

    $info.IsElf = $true
    $info.Is32Bit = ($bytes[4] -eq 1)
    $info.IsArm = ($bytes[18] -eq 0x28)
    $info.Flags = [BitConverter]::ToUInt32($bytes, 36)
    # EF_ARM_ABI_FLOAT_HARD = 0x00000400
    $info.HardFloat = (($info.Flags -band 0x40100000) -ne 0) -or (($info.Flags -band 0x00000400) -ne 0)

    $text = [System.Text.Encoding]::ASCII.GetString($bytes)

    # 版本串可能写成 "uClibc-0.9.33"，也可能在库里只出现独立的 "0.9.33"。
    $versionMatch = [regex]::Match($text, 'uClibc[ \-_]{1,3}(0\.9\.\d{1,2})|(?<![0-9.])(0\.9\.\d{1,2})(?![0-9.])')
    if ($versionMatch.Success) {
        $captured = $versionMatch.Groups[1].Value
        if ([string]::IsNullOrEmpty($captured)) { $captured = $versionMatch.Groups[2].Value }
        $info.UclibcMajor = $captured
    }

    $comments = @()
    foreach ($m in [regex]::Matches($text, 'GCC:\s*\([^)]{1,80}\)')) {
        $comments += $m.Value
    }
    $info.GccComments = @($comments | Select-Object -Unique)

    if (-not $info.Is32Bit) {
        $info.Reason = '不是 ELF32'
        return $info
    }
    if (-not $info.IsArm) {
        $info.Reason = ('不是 ARM 平台（e_machine=0x' + $bytes[18].ToString('x2') + '）')
        return $info
    }
    if ($info.HardFloat) {
        $info.Reason = ('带硬浮点/VFP 标记（e_flags=0x' + $info.Flags.ToString('x8') + '），与目标 soft-float 不匹配')
        return $info
    }

    $info.Ok = $true
    return $info
}

# ------------------------------------------------------------------ 采集 --

$script:LibrarySpecs = @(
    @{ Name = 'ld-uClibc.so.0';  Required = $true;  Purpose = '动态加载器' },
    @{ Name = 'libc.so.0';       Required = $true;  Purpose = 'C 运行库' },
    @{ Name = 'libpthread.so.0'; Required = $true;  Purpose = '线程（-pthread）' },
    @{ Name = 'libgcc_s.so.1';   Required = $true;  Purpose = 'GCC 运行支持' },
    @{ Name = 'libm.so.0';       Required = $false; Purpose = '数学库' },
    @{ Name = 'libdl.so.0';      Required = $false; Purpose = '动态加载' },
    @{ Name = 'librt.so.0';      Required = $false; Purpose = '实时扩展' },
    @{ Name = 'libcrypt.so.0';   Required = $false; Purpose = '加密' },
    @{ Name = 'libutil.so.0';    Required = $false; Purpose = '工具函数' },
    @{ Name = 'libnsl.so.0';     Required = $false; Purpose = 'NIS/网络服务' },
    @{ Name = 'libresolv.so.0';  Required = $false; Purpose = 'DNS 解析' }
)

function Invoke-Collect {
    Write-Log '===== 开始采集 =====' 'STEP'

    $script:AdbCommand = Resolve-Adb -Candidate $AdbPath
    Write-Log ('adb 路径：' + $script:AdbCommand) 'OK'

    Invoke-Adb -Arguments @('version') | Out-Null
    Invoke-Adb -Arguments @('start-server') -AllowFailure | Out-Null
    Get-DeviceSerial

    Write-Log '----- 设备信息 -----' 'STEP'
    foreach ($probe in @('uname -m', 'uname -a', 'cat /etc/version', 'getprop ro.product.model', 'getprop ro.build.version.release')) {
        $answer = Invoke-RemoteShell -Command $probe
        if ([string]::IsNullOrWhiteSpace($answer)) {
            Write-Log ('  ' + $probe + ' => （空）')
        } else {
            Write-Log ('  ' + $probe + ' => ' + $answer)
        }
    }

    $machine = Invoke-RemoteShell -Command 'uname -m'
    if ($machine -notmatch 'armv7') {
        Write-Log ('警告：uname -m 返回 "' + $machine + '"，预期 armv7l。请确认连接到的是目标设备。') 'WARN'
    }

    Write-Log '----- 采集运行库 -----' 'STEP'

    if ((Test-Path -LiteralPath $OutDir) -and $Force) {
        Write-Log ('清空已有输出目录：' + $OutDir) 'WARN'
        Remove-Item -LiteralPath $OutDir -Recurse -Force
    }

    $libDir = Join-Path $OutDir 'lib'
    [void](New-Item -ItemType Directory -Path $libDir -Force)

    $records = @()
    $missingRequired = @()

    foreach ($spec in $script:LibrarySpecs) {
        $name = $spec.Name
        Write-Log ('检查 ' + $name + '（' + $spec.Purpose + '）') 'STEP'

        $remotePath = Find-RemotePath -Name $name
        if (-not $remotePath) {
            if ($spec.Required) {
                Write-Log ('  未在 /lib 与 /usr/lib 找到必需库 ' + $name) 'ERROR'
                $missingRequired += $name
            } else {
                Write-Log '  设备上没有该库，跳过（可选）' 'WARN'
            }
            continue
        }

        $listing = Invoke-RemoteShell -Command ('ls -l ' + $remotePath)
        Write-Log ('  设备侧：' + $listing)

        $localPath = Join-Path $libDir $name
        $downloaded = $false
        try {
            $downloaded = Save-AdbFile -RemotePath $remotePath -LocalPath $localPath
        } catch {
            Write-Log ('  adb pull 异常：' + $_.Exception.Message) 'WARN'
        }

        $info = Get-ElfInfo -Path $localPath
        if ((-not $downloaded) -or (-not $info.Ok)) {
            if ($downloaded) {
                Write-Log ('  adb pull 结果不可用（' + $info.Reason + '），改用 exec-out cat 重新下载') 'WARN'
            }
            Save-AdbFileBinary -RemotePath $remotePath -LocalPath $localPath | Out-Null
            $info = Get-ElfInfo -Path $localPath
        }

        if (-not $info.Ok) {
            Write-Log ('  ' + $name + ' 校验失败：' + $info.Reason) 'ERROR'
            if ($spec.Required) { $missingRequired += $name }
            $records += [pscustomobject]@{
                Name       = $name
                Remote     = $remotePath
                Size       = $info.Size
                Valid      = $false
                Reason     = $info.Reason
                Flags      = ('0x' + $info.Flags.ToString('x8'))
                Uclibc     = $info.UclibcMajor
                Gcc        = ($info.GccComments -join '; ')
                Sha256     = ''
                Required   = [bool]$spec.Required
                Purpose    = $spec.Purpose
            }
            continue
        }

        $sha = (Get-FileHash -LiteralPath $localPath -Algorithm SHA256).Hash.ToLower()
        Write-Log ('  已下载 ' + $name + '  ' + $info.Size + ' 字节  e_flags=0x' + $info.Flags.ToString('x8')) 'OK'
        if ($info.UclibcMajor) {
            Write-Log ('  uClibc 版本标记：' + $info.UclibcMajor)
        }
        foreach ($comment in $info.GccComments) {
            Write-Log ('  编译注释：' + $comment)
        }
        Write-Log ('  sha256：' + $sha)

        $records += [pscustomobject]@{
            Name     = $name
            Remote   = $remotePath
            Size     = $info.Size
            Valid    = $true
            Reason   = ''
            Flags    = ('0x' + $info.Flags.ToString('x8'))
            Uclibc   = $info.UclibcMajor
            Gcc      = ($info.GccComments -join '; ')
            Sha256   = $sha
            Required = [bool]$spec.Required
            Purpose  = $spec.Purpose
        }
    }

    Write-Log '----- ABI 一致性检查 -----' 'STEP'
    $flagGroups = @($records | Where-Object { $_.Valid } | Select-Object -ExpandProperty Flags -Unique)
    if ($flagGroups.Count -gt 1) {
        Write-Log ('警告：采集到的库 e_flags 不一致：' + ($flagGroups -join ', ') + '。混用不同 SDK 的库可能在设备上崩溃。') 'WARN'
    } else {
        Write-Log ('e_flags 一致：' + ($flagGroups -join ', ')) 'OK'
    }

    $versions = @($records | Where-Object { $_.Valid -and $_.Uclibc } | Select-Object -ExpandProperty Uclibc -Unique)
    if ($versions.Count -gt 1) {
        Write-Log ('警告：uClibc 版本标记不一致：' + ($versions -join ', ')) 'WARN'
    } elseif ($versions.Count -eq 1) {
        if ($versions[0] -ne '0.9.33') {
            Write-Log ('提示：设备 uClibc 版本为 ' + $versions[0] + '，本项目 sysroot 头文件基于 0.9.33。若链接或运行异常，优先核对此项。') 'WARN'
        } else {
            Write-Log 'uClibc 版本与项目 sysroot 一致（0.9.33）' 'OK'
        }
    }

    $manifest = [pscustomobject]@{
        CollectedAt = (Get-Date).ToString('o')
        Host        = $env:COMPUTERNAME
        Serial      = $Serial
        DeviceModel = (Invoke-RemoteShell -Command 'getprop ro.product.model')
        Uname       = (Invoke-RemoteShell -Command 'uname -a')
        Libraries   = $records
    }
    $manifestPath = Join-Path $OutDir 'manifest.json'
    $json = $manifest | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($manifestPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    Write-Log ('清单已写出：' + $manifestPath) 'OK'

    Write-Log '----- 采集结果 -----' 'STEP'
    foreach ($record in $records) {
        $state = 'MISSING'
        if ($record.Valid) { $state = 'OK' }
        Write-Log ('  ' + $record.Name.PadRight(20) + $state.PadRight(9) + ($record.Size.ToString() + ' 字节'))
    }

    if ($Zip) {
        $zipPath = Join-Path (Split-Path -Parent $OutDir) 'alice-uclibc-sysroot.zip'
        if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
        Compress-Archive -Path (Join-Path $OutDir 'lib'), $manifestPath -DestinationPath $zipPath -Force
        Write-Log ('已打包：' + $zipPath) 'OK'
    }

    if ($missingRequired.Count -gt 0) {
        Write-Log ('缺少必需库：' + ($missingRequired -join ', ')) 'ERROR'
        Write-Log '请确认设备固件与项目目标一致（ARMv7 + uClibc 0.9.33 + soft-float），并检查 /lib 下是否存在这些文件。' 'ERROR'
        return 1
    }

    Write-Log '采集完成，所有必需库校验通过。' 'OK'
    Write-Log ('把目录 ' + $OutDir + ' 或打包好的 zip 带回项目所在机器，执行：') 'OK'
    Write-Log '  powershell -ExecutionPolicy Bypass -File tools\install-uclibc-sysroot.ps1 -SourceDir <采集目录>' 'OK'
    return 0
}

# ------------------------------------------------------------------- 入口 --

try {
    $script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path

    if ([string]::IsNullOrWhiteSpace($OutDir)) {
        $OutDir = Join-Path $PSScriptRoot 'uclibc-stage'
    }
    $OutDir = [System.IO.Path]::GetFullPath($OutDir)

    if ([string]::IsNullOrWhiteSpace($LogDir)) {
        $LogDir = Join-Path $OutDir 'logs'
    }

    Initialize-LogFile -Directory $LogDir -Prefix 'collect-uclibc'
    Write-Log ('输出目录：' + $OutDir)

    $exitCode = Invoke-Collect
    Write-Log ('===== 结束，退出码 ' + $exitCode + ' =====') 'STEP'
    if ($script:LogFile) {
        Write-Log ('日志：' + $script:LogFile)
    }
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
