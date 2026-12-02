# Alice Pusher Bot

这是一个基于开源的个人学习与研究项目，旨在为开发者提供一个用于学习和实验的工具。请在使用前仔细阅读以下内容。

---

## 免责声明

**本项目仅供个人学习和研究使用，禁止用于任何商业或非法目的。**

- 开发者保留对本项目的最终解释权。
- 使用者在使用本项目时，必须严格遵守 **中华人民共和国（含台湾省）** 以及使用者所在地区的法律法规。禁止将本项目用于任何违反相关法律法规的活动。
- 使用者应自行承担因使用本项目所产生的任何风险和责任。开发者不对因使用本项目而导致的任何直接或间接损失承担责任。
- 开发者不对本项目所提供的服务或内容的准确性、完整性或适用性作出任何明示或暗示的保证。使用者应自行评估使用本项目的风险。
- 若使用者发现任何商家或第三方以本项目进行收费或从事其他商业行为，所产生的任何问题或后果与本项目及开发者无关。使用者应自行承担相关风险。
- 本项目已采用 **Apache License 2.0** 开源协议，详情见项目根目录下的 `LICENSE` 文件。

---

## 构建平台

> **本项目不在本地编译或测试。** 所有编译与测试均由远程 GitHub Actions 完成，详见 [持续集成](#持续集成) 与仓库根目录的 `AGENTS.md`。

本项目在 Linux 上交叉编译，目标运行环境为 ARMv7/uClibc。构建只需要：

- 仓库自带的工具链 `toolchain/host/usr/`（含 4.9.3 交叉 gcc、crt 对象、libgcc 与 sysroot）
- Python 3 与 `readelf`

不需要额外安装 `arm-linux-gnueabi-gcc`：编译前端就用仓库自带的那套，
这样编译器、crt 启动对象、`libgcc.a` 与 `ld.bfd` 版本完全一致，避免混用
导致的链接失败。

---

## 交叉编译（CI 使用）

统一构建入口是 `.github/scripts/build-target.sh`，它会检查工具链与 sysroot、完成编译并校验产物：

```bash
./.github/scripts/build-target.sh
```

脚本会自动处理几件容易出错的事：

- 仓库以 `core.symlinks=false` 提交，`toolchain` 内的符号链接在 Windows 上被存成了文本文件。脚本按内容把它们还原成真正的符号链接，否则 `cc1` 会报 `libmpfr.so.4: cannot open shared object file`。
- 仓库 gcc 的 `-print-file-name=include` 返回构建机路径，脚本改用仓库内真实的 include 目录并经 `CC_INCLUDE_DIR` 传入。
- 仓库 gcc 的 `--with-sysroot` 指向 `/root/buildroot-2015.08.1/...`，脚本显式传入 `UCLIBC_SYSROOT` 与 `UCLIBC_RUNTIME_DIR`。
- 构建时把 `toolchain/host/usr/lib` 加入 `LD_LIBRARY_PATH`，供 `cc1` 加载 `libmpfr`/`libgmp`/`libmpc`。
- 关闭 PIE 产出 `ET_EXEC`，与历史产物保持一致（uClibc 0.9.33 的动态加载器对 PIE 支持不可靠）。

如需手动调用 `make.sh`，注意它需要外部提供 sysroot、运行库目录与头文件目录：

```bash
UCLIBC_SYSROOT=$PWD/toolchain/host/usr/arm-buildroot-linux-uclibcgnueabi/sysroot \
UCLIBC_RUNTIME_DIR=$PWD/toolchain/host/usr/lib/gcc/arm-buildroot-linux-uclibcgnueabi/4.9.3 \
CC_INCLUDE_DIR=$PWD/toolchain/host/usr/lib/gcc/arm-buildroot-linux-uclibcgnueabi/4.9.3/include \
LD_LIBRARY_PATH=$PWD/toolchain/host/usr/lib \
sh ./make.sh
```

编译成功后生成主程序 `output/alice-pusher-bot`、独立 BearSSL 动态库
`output/lib/libbearssl.so.0` 和自解压的 `output/alice-pusher-bot.run`。

---

## 持续集成

`.github/workflows/ci.yml` 在每次 push 与 PR 时运行三个任务：

| 任务 | 内容 |
| --- | --- |
| `宿主机单元测试` | `tests/run_tests.sh`：PDU 解码与长短信拼合、BearSSL Webhook/SMTP TLS、自启动 rc 钩子 |
| `ARM/uClibc 交叉编译` | 调用 `build-target.sh` 完整构建，并校验产物为 ARM/ELF32/ET_EXEC、依赖 `libc.so.0` 与 `libbearssl.so.0`、使用 `/lib/ld-uClibc.so.0` |
| `脚本语法检查` | 解析 `tools/*.ps1`，`sh -n` 检查全部 shell 脚本 |

也可在 Actions 页面用 `workflow_dispatch` 手动触发。

---

## 正式版发布

推送 `v*` 形式的标签即自动发布：

```bash
git tag v1.0.0
git push origin v1.0.0
```

`.github/workflows/release.yml` 会先跑完整宿主机测试，再交叉编译、校验产物，最后创建 GitHub Release 并上传资产：

| 文件 | 用途 |
| --- | --- |
| `alice-pusher-bot.run` | 自解压包，含主程序、`libbearssl.so.0` 与 `sms-ptrace`，**推荐使用** |
| `alice-pusher-bot` | 裸主程序，需自行放置 `lib/libbearssl.so.0` 并设置 `LD_LIBRARY_PATH` |
| `lib/libbearssl.so.0` | BearSSL 动态库 |
| `SHA256SUMS` | 校验和 |
| `BUILD-INFO.txt` | 本次构建的架构与动态依赖信息 |

也可在 Actions 页面用 `workflow_dispatch` 手动指定标签重发或补发。

---

## 编译步骤（历史说明）

以下为早期手动构建流程，现今应由 CI 承担。若当前目录旁边存在 `../alice-buildroot/output-target`，`make.sh` 会自动使用其中的 ARM/uClibc sysroot：

```bash
ALICE_BUILDROOT_OUTPUT=/path/to/alice-buildroot/output-target sh ./make.sh
```

编译器前端和 SDK 编译器仍可分别覆盖（一般无需这么做）：

```bash
CC=/path/to/arm-buildroot-linux-uclibcgnueabi-gcc \
SDK_CC=/path/to/arm-buildroot-linux-uclibcgnueabi-gcc sh ./make.sh
```

在目标设备上直接运行 `.run` 即会启动 WebUI，并自动安装或升级持久化入口：

```bash
/bin/sh ./alice-pusher-bot.run
```

由持久化入口开机拉起时会同时启动 WebUI 和短信监控服务（需已配置有效推送任务），并跳过重复安装；需要移除时在 WebUI 中点击“卸载自启动”。

---

## 源码结构

- `src/webui.c`：WebUI、配置、自启动、服务管理和 CLI 入口。
- `src/alice-pusher-bot.c`：PDU 解码、strace 跟踪、Webhook 和 SMTP 邮箱推送引擎核心。
- `src/bearssl_transport.c`：Webhook 与 SMTP 共用的 TCP/BearSSL 传输层。
- `src/alice-pusher-bot.h`：WebUI 调用引擎核心的公共接口。
- `third_party/bearssl`：构建独立 `libbearssl.so.0` 的 BearSSL 0.6 最小源码子集。
- `toolchain/host/usr`：Buildroot 2015.08 ARM/uClibc 交叉工具链，sysroot 内已含从设备采集的运行库。
- `tools/sms-ptrace-helper.c`：设备侧 ptrace 抓取工具源码，由 `make.sh` 编译为 `sms-ptrace`。
- `tools/make_self_extract.sh`：生成自解压 `.run` 包。
- `tools/collect-uclibc.ps1`：在连着目标设备的 Windows 机器上采集 uClibc 运行库。
- `tools/install-uclibc-sysroot.ps1`：把采集结果装入工具链 sysroot。
- `tests/test_pdu.c`：不连接网络的 PDU 解码与长短信拼合测试。
- `tests/run_tests.sh`：PDU、HTTPS、SMTP STARTTLS 和隐式 TLS 测试入口。
- `.github/scripts/build-target.sh`：唯一的交叉构建入口，CI 与发布流程共用。
- `.github/workflows/ci.yml`：持续集成。
- `.github/workflows/release.yml`：正式版发布。

---

## 注意事项

- 请确保您的系统环境满足依赖要求。
- `.run` 会携带独立的 `libbearssl.so.0` 和面向目标 ARMv7/uClibc 环境的轻量 `sms-ptrace`。启动器自动设置动态库目录；目标系统只需提供已有的 `libc.so.0`、`libpthread.so.0` 和 `libgcc_s.so.1`。TCP、Webhook 和 SMTP 传输代码保留在主程序中，BearSSL 库本身不包含业务接口。
- Pusher 持久化自启动优先通过 NV `path_sh` 加载 `/mnt/userdata/alice_pusher/global.sh`；NV 工具或写入校验不可用时，才尝试将 `/etc/rc` 所在分区临时重挂为可写并安装带标记的启动块。两种入口都不可用时安装直接失败，不写 MTD，也不依赖 Alice Wonder。
- 手动启动 WebUI 会自动执行持久化安装或升级；由持久化入口启动时会同时拉起短信监控服务（需已配置有效推送任务）且不会重复写入。WebUI 卸载后，本次运行会话内的端口切换或 WebUI 重启不会自动重装，下一次手动运行安装包时才会再次安装。
- WebUI 绑定目标端口遇到占用时，会在目标 Linux 设备上从 `/proc/net/tcp*` 定位监听 PID，先终止旧进程，必要时强制杀死后重试绑定；不会依赖主机 ADB 或本机端口状态。
- 如果 `/mnt/userdata` 可用空间不足以保存当前 payload，WebUI 的“开机自启动”状态会显示“设备不支持”，并禁用安装按钮。
- WebUI 支持最多 4 个推送目标；Webhook 和 SMTP 邮箱均可作为独立目标同时启用，每个目标使用独立的平台、地址和模板配置。邮箱支持明文、STARTTLS 和隐式 TLS。
- HTTPS/SMTP TLS 使用 BearSSL，固定为 TLS 1.2，支持 ECDHE-RSA 与 RSA 密钥交换以及 AES-128-GCM/CBC；Bark 可直接使用 `https://api.day.app/DEVICE_KEY`。为保持原有行为，当前不校验证书链、主机名和有效期，连接可能受到中间人攻击。
- WebUI 的“实验功能”页面默认启用长短信分段拼合，支持 UCS2、GSM 7-bit，以及 8 位和 16 位 UDH 引用号。分段支持乱序和重复到达，收齐后只推送一次。
- 长短信拼合限制为最多 16 段、拼合后最多 4096 字节，缓存超时时间为 120 秒。超时、超限或不支持的编码只记录并丢弃，不发送不完整短信；关闭开关后恢复每个 PDU 独立推送。
- 配置文件中的 `long_sms_reassembly=1` 或 `0` 控制该功能。通过 WebUI 保存时，如果短信监控服务正在运行，会自动重启服务使设置立即生效。
- 项目仅用于技术交流，请勿用于任何违法用途。

---

## 赞助支持

如果您喜欢这个项目并希望支持开发者持续维护和更新，欢迎通过以下链接了解赞助方式：

> ![1](https://github.com/user-attachments/assets/1fcd4665-efd8-4f0e-a0d4-506e991b7b2f)

---
