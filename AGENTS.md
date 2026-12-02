# 项目指令（AGENTS.md）

本文件对本仓库内的所有 AI 助手会话生效。与用户级全局指令冲突时，以“用户的当次明确要求”为准，其次以本文件为准。

---

## 一、禁止本地编译与本地测试（强制）

**本项目不得在本地执行任何编译或测试。**

原因：目标平台是 ARMv7 / uClibc / soft-float 的嵌入式设备（如 MF791D 随身 WiFi），本地（尤其 Windows）既没有可用的目标运行环境，也无法真实反映设备行为；历史上本地编译产物与设备实际表现多次不一致，误导判断。

具体禁止：

- ❌ 不得执行 `sh ./make.sh`、`./tests/run_tests.sh`、`./tests/test_tls.sh`
- ❌ 不得在本地用 `cc` / `gcc` / `arm-linux-gnueabi-gcc` 编译任何源文件
- ❌ 不得为了“验证一下”而生成 `output/` 下的二进制
- ❌ 不得在本地运行 ARM 产物、`.run` 包或任何目标设备侧程序
- ❌ 不得把“本地编译通过”当作任务完成的证据

必须改为：

- ✅ 一切编译与测试通过**远程 GitHub Actions** 完成（见 `.github/workflows/ci.yml`）
- ✅ 需要验证时，提交并推送分支，让 CI 跑；或使用 `workflow_dispatch` 手动触发
- ✅ 只读取 CI 日志与产物来判断结果
- ✅ 静态检查（`sh -n`、YAML 解析、PowerShell `Parser::ParseFile`）**允许**在本地做，因为它们不产生目标产物、也不替代 CI

允许在本机做但不产生构建产物的操作：

- 文本/配置文件编辑
- `sh -n script.sh` 语法检查
- PowerShell 脚本语法解析（`[Parser]::ParseFile`）
- YAML 结构解析
- `git` 操作
- ELF 头只读解析（读取已存在的二进制，用于确认架构）

---

## 二、构建环境要点（远程 CI 使用）

- 交叉工具链位于 `toolchain/host/usr/`，是 x86_64 Linux 的 Buildroot 2015.08 GCC 4.9.3。
- `sysroot` 的 uClibc 运行库（`ld-uClibc.so.0`、`libc.so.0`、`libpthread.so.0`、`libgcc_s.so.1` 等）由目标设备采集后入库，**不要删除或替换**。
- `sysroot/lib/libNAME.so` 是 `libNAME.so.N` 的**副本**而非符号链接：本仓库 `core.symlinks=false`，符号链接在 Windows 上会被提交成文本文件，Linux 检出后失效。
- 该 gcc 编译时的 `--with-sysroot` 指向构建机路径 `/root/buildroot-2015.08.1/...`，在 CI 上不存在，必须显式传入：
  - `UCLIBC_SYSROOT=<repo>/toolchain/host/usr/arm-buildroot-linux-uclibcgnueabi/sysroot`
  - `UCLIBC_RUNTIME_DIR=<repo>/toolchain/host/usr/lib/gcc/arm-buildroot-linux-uclibcgnueabi/4.9.3`
- 产物必须是 **ET_EXEC（非 PIE）**。Ubuntu 的 gcc 默认开 PIE，uClibc 0.9.33 的 `ld-uClibc` 对此不可靠，构建脚本已显式 `-fno-pie` / `-no-pie`。
- `lib-bin/strace` **不参与构建**，`make.sh` 不会使用它，反而会删除 `output/lib/strace`。不要把它接入构建链路。

统一构建入口是 `.github/scripts/build-target.sh`，CI 与发布流程都调用它；**不要**在两处各写一套构建逻辑。

---

## 三、发布流程

- 正式版通过推送 `v*` 标签触发 `.github/workflows/release.yml`。
- 也可用 `workflow_dispatch` 手动指定标签重发/补发。
- 发布前会先跑完整宿主机测试，再交叉编译并校验产物，最后创建 Release 上传资产。
- 发布资产：`alice-pusher-bot.run`（推荐）、`alice-pusher-bot`、`lib/libbearssl.so.0`、`SHA256SUMS`、`BUILD-INFO.txt`。

---

## 四、Git 提交

遵循用户级全局指令：

- 每次完成修改后提交到本地 Git，不留未提交改动。
- **只做本地提交，不得 `git push`**，除非用户在当次对话中明确要求推送。
- 提交标题与正文使用中文。
- 不提交构建产物、日志、密钥或与本次修改无关的文件。
- `.so` 等二进制若确需入库，用 `git add -f` 绕过忽略规则，并确认未被 LFS 规则截走。

---

## 五、代码结构约定

| 路径 | 说明 |
| --- | --- |
| `src/webui.c` | WebUI、配置、自启动、服务管理、CLI 入口 |
| `src/alice-pusher-bot.c` | PDU 解码、ptrace 抓取、Webhook/SMTP 推送引擎核心（无 `main`） |
| `src/bearssl_transport.c` | Webhook 与 SMTP 共用的 TCP/BearSSL 传输层 |
| `third_party/bearssl` | 构建独立 `libbearssl.so.0` 的最小 BearSSL 子集 |
| `tools/sms-ptrace-helper.c` | 目标设备侧的 ptrace 抓取工具源码，`make.sh` 编译为 `sms-ptrace` |
| `tools/make_self_extract.sh` | 生成自解压 `.run` 包 |
| `tests/` | 宿主机单元测试（PDU、TLS、自启动） |
| `.github/scripts/build-target.sh` | 唯一的交叉构建入口 |
| `tools/collect-uclibc.ps1` | 在连着设备的 Windows 机器上采集 uClibc 运行库 |
| `tools/install-uclibc-sysroot.ps1` | 把采集到的运行库装入工具链 sysroot |

---

## 六、修改约束

- 保持现有 CLI 兼容：`alice-pusher-bot`、`-w`/`--webui`、`--mode=service_start ...`、`--mode=send_once ...`。
- 保持配置文件格式兼容：`/mnt/userdata/etc_rw/alice_pusher.conf`。
- 保持产物名称不变：`output/alice-pusher-bot` 与 `output/alice-pusher-bot.run`。
- TLS 相关改动须同步 `tests/test_tls.sh` 覆盖的用例。
- 修改 PDU 解析或长短信拼合时，必须在 `tests/test_pdu.c` 补用例，由 CI 验证。
