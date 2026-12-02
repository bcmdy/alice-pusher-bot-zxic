# 安装工具（Windows 批处理）

通过 adb 把 Alice Pusher Bot 部署到随身 WiFi 设备。

## 为什么在本地解包

设备的 busybox 裁剪很严重，实测连 `tail` 都没有，`unzip` 通常也缺失。
`.run` 自解压包依赖设备端的 `unzip` 才能展开，因此在设备上直接运行
`.run` 会失败——现象是只有 `.run` 文件被推上去，程序没解出来、
没有日志、502。

所以安装脚本改为**在 Windows 本地解包**，再把解出的三个文件逐个推送，
完全不依赖设备端的解包能力。

## 文件

只需要一个 `安装工具.bat`。

## 依赖文件

把 Release 里的 `alice-pusher-bot.run` 放到与脚本同一目录即可，脚本会自动解包。
也可以预先放好解出的三个文件，此时跳过解包：

- `alice-pusher-bot`
- `libbearssl.so.0`
- `sms-ptrace`

## 用法

1. Windows 安装 [platform-tools](https://developer.android.com/studio/releases/platform-tools)，
   把 `adb.exe` 所在目录加入 `PATH`
2. 设备开启 ADB 调试，`adb devices` 能看到 `device` 状态
3. 双击 `安装工具.bat`，选 `0` 检查环境，确认无误后选 `1` 安装

## 安装位置与路径

| 项 | 路径 |
| --- | --- |
| 程序目录 | `/mnt/userdata/alice_pusher/` |
| 主程序 | `/mnt/userdata/alice_pusher/alice-pusher-bot` |
| BearSSL 库 | `/mnt/userdata/alice_pusher/libbearssl.so.0` |
| 短信抓取 helper | `/mnt/userdata/alice_pusher/sms-ptrace` |
| 配置文件 | `/mnt/userdata/etc_rw/alice_pusher.conf` |
| 运行日志 | `/tmp/alice_pusher.log` |
| 自启动脚本 | `/mnt/userdata/alice_pusher/global.sh` |
| WebUI 端口 | `51402` |

安装后用浏览器访问 `http://设备IP:51402` 配置推送任务。
第一个推送目标的 Webhook 地址里就包含各平台的 token（如钉钉的
`access_token=`、企业微信的 `key=`）。

## 命令兼容性

设备 busybox 缺失的命令已全部替换：

| 原用法 | 改为 |
| --- | --- |
| `tail` / `head` | `cat` |
| `killall` | 扫描 `/proc/[0-9]*/cmdline` 后 `kill` |
| `ps \| grep` | 扫描 `/proc` |
| `netstat -lntp` | `netstat -ltn` |

只依赖 `cat`、`tr`、`kill`、`ls`、`rm`、`mkdir`、`chmod`、`sed`、`df`
和 shell 内建，这些在裁剪 busybox 上通常仍在。

## 自启动说明

程序启动后会自行写入 `/mnt/userdata/alice_pusher/global.sh` 并挂到 NV `path_sh`。

该脚本启动程序时**不设置 `LD_LIBRARY_PATH`**（这是程序自身的行为），
而 `libbearssl.so.0` 不在动态加载器默认路径下。若开机自启动后进程起不来，
表现为 WebUI 502，用 `安装工具.bat` 选 `2` 查看进程与日志确认。

## 与旧版安装方式的差异

2025 年 9 月前后的旧版本是**静态链接**的，配一个外部 `/sbin/strace`
进程抓短信，只需推两个文件、在 `/etc/rc` 写两行。

当前版本是**动态链接**并自带 `sms-ptrace`，`strace` 已废弃。
脚本安装时会自动清理旧架构遗留的 `/sbin/strace` 与 `/etc/rc` 相关行。

## 卸载

选 `4` 会停止服务、删除程序目录、清理启动项与 `/tmp` 运行文件。
配置文件默认保留。

## 排错

| 现象 | 排查 |
| --- | --- |
| 安装后浏览器 502 | 选 `2` 看进程是否在；选 `5` 看日志 |
| 进程不在、日志为空 | 选 `5` 看 `/tmp/alice_pusher_install.log`，确认二进制是否真的能执行 |
| 能开 WebUI 但收不到短信 | 确认 `/sbin/zte_mifi` 或 `/sbin/zte_ufi` 存在；确认 `sms-ptrace` 已推送且可执行 |
| 重启后失效 | 选 `2` 看 `global.sh` 内容；关注 `LD_LIBRARY_PATH` 问题 |
