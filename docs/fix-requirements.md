# 修复需求：长短信 UDH 解析 / 分片合并 / 可选原始 PDU 输出

> 面向在另一个对话中执行修复的开发者。本文件只描述**需求与验收标准**，不包含实现。
> 基线仓库：`D:\GitHub\bcmdy\alice-pusher-bot-zxic`（fork 自 `Amamiyashi0n/alice-pusher-bot-zxic`）
> 基线 commit：`dd3eb5d`（`Add port conflict recovery and dual autostart`）

---

## 0. 背景与结论（务必先读）

设备 MF791D，`alice-pusher-bot` 通过 `strace` / `sms-ptrace` 抓取短信 PDU 后转发钉钉。长短信为带 UDH 的多分片。

用户此前遇到过两个"版本"，各自只对了一半：

| 版本 | 剥 UDH | 分片合并 | 带原始 PDU | 现象 |
|---|---|---|---|---|
| 版本一 | ❌ | ✅ | ✅ | 能合并成一条，但正文乱码（`؈њİ၎...`），且附带原始 PDU |
| 版本二 | ✅ | ❌ | ❌ | 每片独立推送（3 片 → 3 条），中文正常，无原始 PDU |

**两者的历史来源**：`ver-0.1-beta`（commit `db8c651`）里同时并存 5 个重复源文件，分别对应上述两种行为；其中 `make.sh` 实际编译的是 `src/alice-pusher-bot.c`（会剥 UDH 但**无合并**），`make-mbedtls-ver.sh` 另外产出 `alice-sms-webhook_mbedtls`（有合并但**不剥 UDH**，即乱码根源）。

**当前基线 `dd3eb5d` 已经解决了这两个问题的一半**：它已经具备正确的 UDH 解析、剥头解码和分片合并。因此本次修复**不是重写**，而是在现有正确框架上补齐缺失能力并加固边界。

### 基线已具备（不要推翻重做）

| 能力 | 位置（`src/alice-pusher-bot.c`） |
|---|---|
| UDH 解析（IEI `0x00` 8 位引用号 / `0x08` 16 位引用号） | `parse_concat_udh()` L924 |
| GSM 7-bit 剥头解码（`header_septets = (header_bytes*8+6)/7`） | `decode_gsm7_text()` L967 |
| UCS2 剥头解码（从 `header_bytes` 起按 2 字节码元读） | `decode_ucs2_text()` L1009 |
| 分片缓存 / 去重 / 120s 超时 | `concat_key_matches()` L1160、`add_concat_segment()` L1226 |
| 齐片后按序号拼接、只推一条 | 调用点 L2212：`concat_rc == 1` 才 `push_decoded_sms()` |
| 回归测试（含真实 UDH 结构构造） | `tests/test_pdu.c` |

### 基线缺失（本次要做）

1. **可选的原始 PDU 输出**——基线已把该功能彻底移除（全仓 0 处匹配）。
2. **合并键的健壮性缺陷**——`concat_key_matches()` 把 `timestamp` 也纳入键，同发件人同秒的多条长短信会误合并。
3. **裸二进制启动即失败**——`start_strace_with_pipe()` 强依赖环境变量 `ALICE_PUSHER_TRACE_HELPER`，未设置时直接 `_exit(127)`。

---

## 1. 需求一：可选原始 PDU 输出

### 1.1 目标

恢复"是否在推送消息中附带原始 PDU 十六进制"的能力，**默认关闭**，可由 WebUI 开关控制。

### 1.2 数据结构（`src/alice-pusher-bot.c`）

- `sms_info_t`（L735–753）新增字段保存本条 PDU 的完整 hex 串。
- `sms_concat_assembly_t`（L760–770）新增按序号的原始 PDU 分片数组，与现有 `parts[]` 平行。
- 新增宏控制单条 PDU 上限；`SMS_PAYLOAD_MAX` 已在 L32 定义为 `ALICE_ENGINE_PAYLOAD_MAX`（24576），可复用或另立更小的值。

### 1.3 行为要求

- `decode_pdu()` 成功时把入参完整 hex 存入 `info`。
- **合并场景**：`add_concat_segment()` 除正文外还要缓存每一片的原始 PDU；拼齐后按序号拼成**完整的、按片拼接的长 PDU 串**（不是只留最后一片）。
- 输出时，原始 PDU 作为**可选附加段**追加在现有消息体之后，格式建议保持与原版一致的可读性：

  ```
  原始PDU十六进制码如下：
  <hex>
  ```

- 开关关闭时，输出与基线**完全一致**（不得有任何多余空行或字段）。

### 1.4 配置与开关

| 层 | 位置 | 改动 |
|---|---|---|
| 引擎接口 | `src/alice-pusher-bot.h` | `alice_engine_service_config_t` 增加 `int include_raw_pdu;` |
| 引擎传参 | `src/alice-pusher-bot.c` | `process_strace_line_for_sms()` 增加形参并透传到 `push_decoded_sms()` |
| 配置结构 | `src/webui.c` `web_config_t` | 增加 `int include_raw_pdu;` |
| 默认值 | `src/webui.c` `load_web_config()`（参照 L1603 的 `long_sms_reassembly = 1;`） | 默认 **0（关闭）** |
| 读写 | `src/webui.c` | 解析键（参照 L1691–1692）、写回（参照 L1810） |
| 引擎下发 | `src/webui.c` | 参照 L2441 传 `engine_cfg.include_raw_pdu` |
| CLI 路径 | `src/webui.c` L4482 附近 | `--mode=service_start` 时同样下发 |

配置文件键名：`include_raw_pdu`，取值 `0`/`1`。

### 1.5 WebUI

在"实验功能"页（`render_experimental()`，`src/webui.c` L3212 起）增加一个 checkbox，与现有"启用长短信分段拼合"并列：

- 表单字段名：`include_raw_pdu`，`value="1"`
- 保存处理：`handle_save_experimental()`（L3882 起）读取并持久化；若短信服务正在运行，参照现有逻辑重启服务使其生效。
- 文案要明确风险：原始 PDU 会显著增加推送体积，且包含完整短信内容，仅供调试。

### 1.6 验收标准

- [ ] 开关关闭：推送内容与基线逐字节一致。
- [ ] 开关开启 + 单条短信：消息末尾出现该条 PDU 的完整 hex。
- [ ] 开关开启 + 3 片长短信：**只推 1 条**，且附带的 PDU 能按片序拼回完整长 PDU。
- [ ] WebUI 保存后配置写入 `/mnt/userdata/etc_rw/alice_pusher.conf`，重启服务后生效。
- [ ] `include_raw_pdu=1` 时若消息总长超过 `ALICE_ENGINE_PUSH_MESSAGE_MAX`（6144），必须有明确日志且不得越界（不得截断成半截 hex 静默发送）。

---

## 2. 需求二：修正合并键（当前真实缺陷）

### 2.1 问题

`concat_key_matches()`（L1160）当前匹配条件：

```c
assembly->reference == info->concat_ref &&
assembly->reference_bytes == info->concat_ref_bytes &&
assembly->total == info->concat_total &&
strcmp(assembly->sender, info->sender) == 0 &&
strcmp(assembly->timestamp, info->timestamp) == 0   // ← 问题
```

把 `timestamp` 纳入键会导致：
- 同一发件人在**同一秒**内收到两条不同长短信（ref 相同、内容不同）时被误判为同一组，产生串片。
- 反过来，若同一长短信的各片时间戳不一致（部分设备每片独立打戳），则**永远无法合并**。

### 2.2 要求

- 合并键改为：`sender + reference_bytes + reference + total`。
- 去掉 `timestamp` 参与键匹配。
- 用现有的 `last_seen` + `SMS_CONCAT_TIMEOUT_SECONDS`（120s）作为过期兜底，确保不会无限挂起。
- `sms_concat_assembly_t.timestamp` 字段可保留（用于日志），但不得参与匹配。

### 2.3 验收标准

- [ ] 同一 sender、同 ref、同 total、但 timestamp 不同的分片能正确合并。
- [ ] 同一 sender、同一秒内、ref 相同的**两组长短信**不会互相污染（可通过 total 或组装完成即清空槽位来区分）。
- [ ] `tests/test_pdu.c` 增加对应回归用例（覆盖"timestamp 不一致仍能合并"）。

---

## 3. 需求三：裸二进制启动路径修复

### 3.1 问题

`start_strace_with_pipe()`（L178 起）：

```c
const char *trace_helper = getenv("ALICE_PUSHER_TRACE_HELPER");
if (!trace_helper || !trace_helper[0]) {
    /* 打印 "sms-ptrace helper path is not configured" */
    _exit(127);
}
```

只有 `output/alice-pusher-bot.run` 启动器会注入该变量（`tools/make_self_extract.sh` L122/L130）。直接跑 `output/alice-pusher-bot`（README 里也提供了这种用法）时，短信采集**必然失败**，且现象是子进程退出、日志里只有一行英文提示，用户很难判断原因。

### 3.2 要求

按以下顺序解析 helper 路径，任一步成功即可：

1. 环境变量 `ALICE_PUSHER_TRACE_HELPER`（保持现有 `.run` 行为不变）。
2. 可执行文件同级目录的 `sms-ptrace`（解析 `/proc/self/exe` 的目录，注意需 `readlink` 得到真实路径）。
3. 可执行文件同级 `lib/sms-ptrace`。
4. `/tmp/alice-pusher-bot.sms-ptrace`（`.run` 的默认解压位置）。
5. 以上都不存在时：记录**明确的中文日志**（说明缺少 sms-ptrace、应使用 `.run` 或手动指定环境变量），并让服务继续以"无采集"状态运行或明确退出——**二选一必须写清楚，不能静默**。

### 3.3 验收标准

- [ ] 通过 `.run` 启动：行为与基线一致。
- [ ] 直接运行裸二进制且同级存在 `sms-ptrace`：采集正常。
- [ ] 直接运行裸二进制且无 helper：日志给出可操作的中文提示，不出现无解释的 `_exit(127)`。

---

## 4. 不得破坏的既有行为（回归红线）

| 项 | 说明 |
|---|---|
| UCS2 解码 | 剥离 UDH 后仅对正文按 2 字节解码，中文不得乱码 |
| GSM 7-bit 解码 | 必须按 `header_septets` 对齐位偏移，不得把 UDH 当正文 |
| 8 位 / 16 位引用号 | IEI `0x00` 与 `0x08` 均要正确解析 |
| 乱序 / 重复分片 | 乱序可合并；重复分片按 bitmask 去重 |
| 超时清理 | 120s 未齐片清理并记日志，不推送不完整内容 |
| 上限 | 最多 16 片、合并后最多 4096 字节；超限记日志并丢弃 |
| 单条推送 | 齐片后只推 1 条，不得逐片推送 |
| 开关语义 | `long_sms_reassembly=0` 时恢复逐片独立推送 |
| 多目标推送 | 最多 4 个目标，手机号/前后缀按目标独立生成 |
| 配置兼容 | 旧配置文件（无新键）必须能正常加载，新键取默认值 |

---

## 5. 测试要求

现有入口：`sh tests/run_tests.sh`（需 host `cc`、`python3`、`openssl`；`test_tls.sh` 还需 `unzip`）。
`tests/test_pdu.c` 采用 `#include "../src/alice-pusher-bot.c"` 白盒方式，新增用例请沿用该风格。

必须新增的用例：

1. **UCS2 剥头正确性**：构造 16 位引用号 UDH（`06 08 04 60 42 03 01`）的 PDU，断言解出的正文**不含** UDH 字节残留。
2. **GSM7 剥头正确性**：构造带 6 字节 UDH 的 7-bit 分片，断言首位对齐正确。
3. **timestamp 不一致仍合并**：同 sender/ref/total，两片 timestamp 不同，断言最终 `add_concat_segment()` 返回 1。
4. **原始 PDU 拼接**：3 片场景下断言合并后的 PDU 串为三段按序拼接。
5. **开关关闭无副作用**：`include_raw_pdu=0` 时推送体与基线一致。

若无法在 Windows 上运行（见第 6 节），至少要在 Linux/交叉编译环境中跑通 `tests/run_tests.sh`。

---

## 6. 本地环境注意事项（重要）

### 6.1 toolchain 无法在 Windows 上执行

`toolchain/host/usr/bin/arm-buildroot-linux-uclibcgnueabi-gcc` 是 **ELF Linux 可执行文件**（magic `7F 45 4C 46`），Windows 下无法运行。`make.sh` 必须在 Linux 或 WSL 中执行。若宿主无 arm 交叉工具链，可用 `ALICE_BUILDROOT_OUTPUT` 或 `CC` / `SDK_CC` 覆盖。

### 6.2 工作区那 12 个"改不掉"的文件（已处理，勿重复操作）

**根因**：仓库索引中存在大量**仅大小写不同**的同名路径，Windows NTFS 不区分大小写，两个 blob 抢一个磁盘文件，导致永久显示 `M`。受影响的是 `toolchain/` 下的 terminfo 与内核头文件，典型如：

```
xt_mark.h / xt_MARK.h      xt_dscp.h / xt_DSCP.h      xt_connmark.h / xt_CONNMARK.h
eterm / Eterm              eterm-color / Eterm-color  p12 / P12
```

本次已用 `git update-index --skip-worktree` 把 12 个冲突路径标记为忽略，`git status` 现已干净。

**你必须知道的副作用**：

- 这 12 个路径的本地改动将**不会**出现在 `git status` / `git diff` 中。
- 它们**不会**被误提交，这是好事。
- 如需恢复跟踪：`git update-index --no-skip-worktree -- <path>`
- 查看已标记：`git ls-files -v | Select-String '^S '`（PowerShell）
- **不要**尝试 `git rm --cached` 或强行删除这些文件——会破坏索引中另一条大小写记录。

### 6.3 仓库自带编译产物

`output/alice-pusher-bot` 与 `output/alice-pusher-bot.run` 是入库的二进制，`.gitignore` 只忽略了 `/output/lib/`。提交修复时**不要**把重新构建的二进制一并提交，避免 diff 噪音；建议顺手补上忽略规则：

```gitignore
/output/alice-pusher-bot
/output/alice-pusher-bot.run
```

---

## 7. 交付物

1. 代码改动（`src/alice-pusher-bot.c`、`src/alice-pusher-bot.h`、`src/webui.c`）。
2. `tests/test_pdu.c` 新增用例。
3. `docs/` 下补充一段说明：原始 PDU 开关的用途、风险与配置键名；同步更新 `docs/refactor-todo.md` 的对应条目。
4. 本地提交（**不要 push**），提交信息用中文，标题与摘要说明清楚改了哪三件事。

提交建议拆分（便于 review）：

```
修复: 长短信合并键去掉 timestamp 避免同秒串片
新增: 可选原始 PDU 输出开关（默认关闭）
修复: 裸二进制自动发现 sms-ptrace 路径
测试: 补充 UDH 剥头与 timestamp 不一致合并用例
```

---

## 8. 一句话验收

> **正确解析 UDH → 剥离 UDH 后仅对正文解码 → 按 sender+ref 缓存去重 → 齐片按序拼接 → 只推一条 → 可选附带原始 PDU（默认关）。**
