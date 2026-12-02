# 安装工具（Windows 批处理）

在 Windows 上通过 adb 把 Alice Pusher Bot 部署到随身 WiFi 设备。

## 文件说明

| 文件 | 作用 |
| --- | --- |
| `安装工具.bat` | 主程序：环境检查、安装/升级、状态、停止、卸载、查看日志 |
| `提取安装文件.bat` | 从 `alice-pusher-bot.run` 解出安装所需的三个文件 |

## 准备工作

1. Windows 上安装 [platform-tools](https://developer.android.com/studio/releases/platform-tools)，把 `adb.exe` 所在目录加入 `PATH`。
2. 设备开启 ADB 调试并连上电脑，`adb devices` 能看到 `device` 状态。
   这类随身 WiFi 一般默认就是 root，无需额外提权。

## 用法一：用自解压包（推荐）

1. 从 Release 下载 `alice-pusher-bot.run`，放到本目录。
2. 双击 `安装工具.bat`，选 `1` 安装。

脚本会把 `.run` 上传到 `/mnt/userdata/alice_pusher/` 并执行一次，程序会自行完成持久化与开机自启动安装。

**为什么推荐这种方式**：程序生成的开机自启动脚本在检测到 `.run` 时，会用 `/bin/sh` 调用它，而 `.run` 启动器内部会设置 `LD_LIBRARY_PATH`。裸程序方式没有这一层，见下方注意事项。

## 用法二：用裸程序

1. 从 Release 下载 `alice-pusher-bot.run`，与 `提取安装文件.bat` 放在一起，运行它。
   会解出 `alice-pusher-bot`、`libbearssl.so.0`、`sms-ptrace` 三个文件。
2. 删除或移走 `.run`（脚本检测到 `.run` 就优先走方式一）。
3. 双击 `安装工具.bat`，选 `1` 安装。

## 安装位置与相关路径

| 项 | 路径 |
| --- | --- |
| 程序目录 | `/mnt/userdata/alice_pusher/` |
| 主程序 | `/mnt/userdata/alice_pusher/alice-pusher-bot` |
| BearSSL 库 | `/mnt/userdata/alice_pusher/libbearssl.so.0` |
| 短信抓取 helper | `/mnt/userdata/alice_pusher/sms-ptrace` |
| 配置文件 | `/mnt/userdata/etc_rw/alice_pusher.conf` |
| 运行日志 | `/tmp/alice_pusher.log` |
| 服务 PID | `/tmp/alice_pusher_service.pid` |
| WebUI 默认端口 | `51402` |

安装完成后用浏览器访问 `http://设备IP:51402` 配置推送任务。

## 注意事项

### 三个文件缺一不可

- 缺 `alice-pusher-bot`：无程序可跑。
- 缺 `libbearssl.so.0`：程序**根本起不来**（动态链接依赖）。
- 缺 `sms-ptrace`：程序能启动、WebUI 能用，但**永远收不到短信**。

### 裸程序方式的自启动需要额外处理

程序自身生成的开机自启动脚本，在只有裸程序的情况下直接执行二进制，**不设置 `LD_LIBRARY_PATH`**。而 `libbearssl.so.0` 放在 `/mnt/userdata/alice_pusher/` 下，不在动态加载器的默认搜索路径里，因此重启后可能启动失败。

`安装工具.bat` 在裸程序方式下会往 `/etc/rc` 追加一行带库路径的保底启动项（带 `alice_pusher_libpath` 标记，重复安装会先删旧的）。使用 `.run` 方式则不需要这一层，程序自带机制就能正确处理。

### 与旧版安装方式的差异

早期版本（2025 年 9 月前后）是**静态链接**的，依赖一个外部 `/sbin/strace` 进程来抓短信，因此当时只需推两个文件、在 `/etc/rc` 里写两行。

当前版本改为**动态链接**并自带 `sms-ptrace`，`strace` 已废弃。若设备上还残留旧架构的文件，本脚本安装时会自动清理：

- 删除 `/sbin/strace`
- 清理 `/etc/rc` 中 `/sbin/strace` 与 `/sbin/alice-pusher-bot` 的旧启动行

### 卸载

选 `4` 会停止服务、删除程序目录、清理启动项与 `/tmp` 运行文件。

配置文件 `/mnt/userdata/etc_rw/alice_pusher.conf` **默认保留**，避免误删推送配置；需要彻底清除请手动删除该文件。

## 排错

| 现象 | 排查 |
| --- | --- |
| 安装后浏览器打不开 | 选 `2` 看进程与监听端口；选 `5` 看日志 |
| 能打开 WebUI 但收不到短信 | 确认 `sms-ptrace` 已上传且可执行；确认设备上目标进程（默认 `/sbin/zte_mifi`）存在 |
| 重启后服务没起来 | 选 `2` 看自启动入口内容；裸程序方式下确认 `/etc/rc` 有 `alice_pusher_libpath` 那行 |
| 提示 adb 找不到 | 检查 platform-tools 是否在 `PATH` |
| `adb devices` 显示 `unauthorized` | 设备端未授权 USB 调试 |

常用手动命令：

```sh
adb shell "ps | grep alice"                          # 看进程
adb shell "tail -n 50 /tmp/alice_pusher.log"         # 看日志
adb shell "cat /mnt/userdata/alice_pusher/global.sh" # 看自启动脚本
adb shell "netstat -lntp | grep alice"               # 看端口
```
