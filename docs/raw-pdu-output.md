# 原始 PDU 输出开关

## 用途

短信经 `strace` / `sms-ptrace` 抓取后，引擎先把 PDU（Protocol Data Unit）解码成可读文本再推送。
开启本开关后，推送消息末尾会额外附加该条短信的**原始 PDU 十六进制串**，用于排查解码问题
（例如长短信乱码、发件人或时间戳解析异常、编码类型判断错误）。

## 配置键名

配置文件 `/mnt/userdata/etc_rw/alice_pusher.conf` 中的键：

```
include_raw_pdu=0
```

| 取值 | 含义 |
| --- | --- |
| `0` | 关闭（默认）。推送内容与未引入该功能时**逐字节一致** |
| `1` | 开启。消息末尾追加原始 PDU 段 |

也可在 WebUI 的「实验功能」页面勾选「在推送消息中附带原始 PDU 十六进制」，
保存后若短信监控服务正在运行会自动重启使其立即生效。

旧配置文件即使没有该键也能正常加载，此时取默认值 `0`。

## 输出格式

开关开启且短信为单条时：

```
[pdu解码后的信息]
短消息服务中心:...
发件人:...
时间戳:...
短信内容:...

原始PDU十六进制码如下：
<完整 PDU 十六进制>
```

开关开启且为长短信（多分片）时，仍只推送 **1 条**，但 PDU 段是**各分片按序号拼回的完整串**，
不是只保留最后一片。

## 风险与限制

- **体积显著增加**：单片 PDU 最多约 350 个十六进制字符，长短信拼接后可达上千字符，
  会明显增大推送请求体。
- **明文包含短信原文**：PDU 是原始编码形式，可被离线还原为全文。请勿在正式使用中长期开启。
- **不校验证书链的传输**：本项目 HTTPS 当前不校验服务端证书，附带 PDU 会进一步放大泄露风险。
- **超限不发**：附带 PDU 后若消息总长超过 `ALICE_ENGINE_PUSH_MESSAGE_MAX`（6144 字节），
  引擎会记录包含 `text_bytes` / `raw_bytes` 的日志并**放弃发送**，
  不会发出被截断的半截十六进制串。
- **PDU 过长时截断留档**：单条 PDU 超过 `SMS_RAW_PDU_MAX`（384 字符）时只截断保存的副本，
  不影响解码与正文；拼接后超限则整段不附加，只记日志。

## 相关代码位置

| 项 | 位置 |
| --- | --- |
| 配置字段 | `src/webui.c` 的 `web_config_t.include_raw_pdu` |
| 引擎配置 | `src/alice-pusher-bot.h` 的 `alice_engine_service_config_t.include_raw_pdu` |
| 单条留档 | `src/alice-pusher-bot.c` 的 `decode_pdu()` 写入 `sms_info_t.raw_pdu` |
| 分片留档与拼接 | `src/alice-pusher-bot.c` 的 `add_concat_segment()` 与 `raw_parts[]` |
| 输出拼装 | `src/alice-pusher-bot.c` 的 `push_decoded_sms()` |
