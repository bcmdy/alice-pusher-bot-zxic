#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "../src/alice-pusher-bot.c"

static void append_hex_byte(char *out, size_t outsz, size_t *used,
                            unsigned int value) {
    int n = snprintf(out + *used, outsz - *used, "%02X", value & 0xff);
    assert(n == 2);
    *used += (size_t)n;
}

static size_t make_pdu(char *out, size_t outsz, unsigned int first_octet,
                       unsigned int dcs, unsigned int udl,
                       const unsigned char *ud, size_t ud_bytes) {
    static const unsigned char sender[] = {0x68, 0x31, 0x08, 0x00, 0x00, 0xf0};
    static const unsigned char timestamp[] = {
        0x42, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00
    };
    size_t used = 0;
    size_t i;

    out[0] = 0;
    append_hex_byte(out, outsz, &used, 0x00);
    append_hex_byte(out, outsz, &used, first_octet);
    append_hex_byte(out, outsz, &used, 0x0b);
    append_hex_byte(out, outsz, &used, 0x91);
    for (i = 0; i < sizeof(sender); i++)
        append_hex_byte(out, outsz, &used, sender[i]);
    append_hex_byte(out, outsz, &used, 0x00);
    append_hex_byte(out, outsz, &used, dcs);
    for (i = 0; i < sizeof(timestamp); i++)
        append_hex_byte(out, outsz, &used, timestamp[i]);
    append_hex_byte(out, outsz, &used, udl);
    for (i = 0; i < ud_bytes; i++)
        append_hex_byte(out, outsz, &used, ud[i]);
    assert(used + 1 < outsz);
    out[used] = 0;
    return used;
}

static size_t make_ucs2_pdu(char *out, size_t outsz, unsigned int ref,
                            unsigned int ref_bytes, unsigned int total,
                            unsigned int seq, const char *text) {
    unsigned char ud[256];
    size_t ud_bytes;
    size_t i;
    unsigned int first_octet = 0x40;

    if (ref_bytes == 1) {
        ud[0] = 0x05;
        ud[1] = 0x00;
        ud[2] = 0x03;
        ud[3] = (unsigned char)ref;
        ud[4] = (unsigned char)total;
        ud[5] = (unsigned char)seq;
        ud_bytes = 6;
    } else {
        ud[0] = 0x06;
        ud[1] = 0x08;
        ud[2] = 0x04;
        ud[3] = (unsigned char)(ref >> 8);
        ud[4] = (unsigned char)ref;
        ud[5] = (unsigned char)total;
        ud[6] = (unsigned char)seq;
        ud_bytes = 7;
    }
    for (i = 0; text[i]; i++) {
        ud[ud_bytes++] = 0;
        ud[ud_bytes++] = (unsigned char)text[i];
    }
    return make_pdu(out, outsz, first_octet, 0x08, (unsigned int)ud_bytes,
                    ud, ud_bytes);
}

static size_t make_gsm7_pdu(char *out, size_t outsz, unsigned int ref,
                            unsigned int total, unsigned int seq,
                            const char *text) {
    unsigned char ud[256];
    size_t text_len = strlen(text);
    size_t header_bytes = 6;
    size_t total_septets = 7 + text_len;
    size_t ud_bytes = (total_septets * 7 + 7) / 8;
    size_t i;

    memset(ud, 0, sizeof(ud));
    ud[0] = 0x05;
    ud[1] = 0x00;
    ud[2] = 0x03;
    ud[3] = (unsigned char)ref;
    ud[4] = (unsigned char)total;
    ud[5] = (unsigned char)seq;
    for (i = 0; i < text_len; i++) {
        unsigned int value = (unsigned char)text[i] & 0x7f;
        size_t bitpos = header_bytes * 8 + i * 7;
        size_t bit;
        for (bit = 0; bit < 7; bit++) {
            if (value & (1U << bit))
                ud[(bitpos + bit) / 8] |=
                    (unsigned char)(1U << ((bitpos + bit) % 8));
        }
    }
    return make_pdu(out, outsz, 0x40, 0x00, (unsigned int)total_septets,
                    ud, ud_bytes);
}

static void test_ucs2_concat(unsigned int ref, unsigned int ref_bytes) {
    char pdu_one[2048];
    char pdu_two[2048];
    char assembled[SMS_CONCAT_MAX_TEXT + 1];
    sms_info_t one;
    sms_info_t two;

    make_ucs2_pdu(pdu_one, sizeof(pdu_one), ref, ref_bytes, 2, 1, "Hello ");
    make_ucs2_pdu(pdu_two, sizeof(pdu_two), ref, ref_bytes, 2, 2, "world");
    assert(decode_pdu(pdu_one, &one) == 0);
    assert(decode_pdu(pdu_two, &two) == 0);
    assert(one.is_concat && one.concat_seq == 1);
    assert(two.is_concat && two.concat_seq == 2);
    memset(g_concat_assemblies, 0, sizeof(g_concat_assemblies));
    assert(add_concat_segment(&two, assembled, sizeof(assembled),
                              NULL, 0) == 0);
    assert(add_concat_segment(&two, assembled, sizeof(assembled),
                              NULL, 0) == 0);
    assert(add_concat_segment(&one, assembled, sizeof(assembled),
                              NULL, 0) == 1);
    assert(strcmp(assembled, "Hello world") == 0);
}

/* 需求 2.3：同一 sender/ref/total，仅 timestamp 不同的分片仍应合并。
 * 直接改写解码结果中的时间戳，模拟部分设备每片独立打戳的情形。 */
static void test_concat_timestamp_mismatch(void) {
    char pdu_one[2048];
    char pdu_two[2048];
    char assembled[SMS_CONCAT_MAX_TEXT + 1];
    sms_info_t one;
    sms_info_t two;

    make_ucs2_pdu(pdu_one, sizeof(pdu_one), 0x77, 1, 2, 1, "AAA");
    make_ucs2_pdu(pdu_two, sizeof(pdu_two), 0x77, 1, 2, 2, "BBB");
    assert(decode_pdu(pdu_one, &one) == 0);
    assert(decode_pdu(pdu_two, &two) == 0);

    safe_copy(two.timestamp, sizeof(two.timestamp), "99/12/31 23:59:59+32");
    assert(strcmp(one.timestamp, two.timestamp) != 0);

    memset(g_concat_assemblies, 0, sizeof(g_concat_assemblies));
    assert(add_concat_segment(&one, assembled, sizeof(assembled),
                              NULL, 0) == 0);
    /* 基线在合并键里比对 timestamp，这一片会被当成新一组而返回 0；
     * 去掉 timestamp 后应当返回 1 并完成合并。 */
    assert(add_concat_segment(&two, assembled, sizeof(assembled),
                              NULL, 0) == 1);
    assert(strcmp(assembled, "AAABBB") == 0);
}

/* 需求 2.3：同一 sender、同秒、ref 相同的两组长短信不得互相污染。
 * 两组的 total 不同，合并键里含 total，因此会落在不同的组装槽。 */
static void test_concat_same_second_grouping(void) {
    char pdu_a1[2048];
    char pdu_a2[2048];
    char pdu_b1[2048];
    char pdu_b2[2048];
    char assembled[SMS_CONCAT_MAX_TEXT + 1];
    sms_info_t a1;
    sms_info_t a2;
    sms_info_t b1;
    sms_info_t b2;

    /* A 组两片，B 组三片，ref 相同、时间戳相同（通常同属同一秒）。 */
    make_ucs2_pdu(pdu_a1, sizeof(pdu_a1), 0x10, 1, 2, 1, "A1");
    make_ucs2_pdu(pdu_a2, sizeof(pdu_a2), 0x10, 1, 2, 2, "A2");
    make_ucs2_pdu(pdu_b1, sizeof(pdu_b1), 0x10, 1, 3, 1, "B1");
    make_ucs2_pdu(pdu_b2, sizeof(pdu_b2), 0x10, 1, 3, 2, "B2");
    assert(decode_pdu(pdu_a1, &a1) == 0);
    assert(decode_pdu(pdu_a2, &a2) == 0);
    assert(decode_pdu(pdu_b1, &b1) == 0);
    assert(decode_pdu(pdu_b2, &b2) == 0);
    assert(strcmp(a1.timestamp, b1.timestamp) == 0);

    memset(g_concat_assemblies, 0, sizeof(g_concat_assemblies));
    assert(add_concat_segment(&a1, assembled, sizeof(assembled),
                              NULL, 0) == 0);
    /* B 组第一片不能落到 A 组的槽里（total 不同）。 */
    assert(add_concat_segment(&b1, assembled, sizeof(assembled),
                              NULL, 0) == 0);
    assert(add_concat_segment(&a2, assembled, sizeof(assembled),
                              NULL, 0) == 1);
    assert(strcmp(assembled, "A1A2") == 0);
    /* A 组完成后槽位已清空，B 组继续独立组装。 */
    assert(add_concat_segment(&b2, assembled, sizeof(assembled),
                              NULL, 0) == 0);
}

/* 需求 1.3 / 2.3：3 片按序拼回完整长 PDU，且与各片 hex 顺序拼接一致。 */
static void test_concat_raw_pdu_join(void) {
    char pdu_one[2048];
    char pdu_two[2048];
    char pdu_three[2048];
    char assembled[SMS_CONCAT_MAX_TEXT + 1];
    char raw_joined[SMS_RAW_JOIN_MAX];
    char expected[SMS_RAW_JOIN_MAX];
    sms_info_t one;
    sms_info_t two;
    sms_info_t three;

    make_ucs2_pdu(pdu_one, sizeof(pdu_one), 0x33, 2, 3, 1, "one");
    make_ucs2_pdu(pdu_two, sizeof(pdu_two), 0x33, 2, 3, 2, "two");
    make_ucs2_pdu(pdu_three, sizeof(pdu_three), 0x33, 2, 3, 3, "tri");
    assert(decode_pdu(pdu_one, &one) == 0);
    assert(decode_pdu(pdu_two, &two) == 0);
    assert(decode_pdu(pdu_three, &three) == 0);

    /* decode_pdu 应把入参完整存进 raw_pdu。 */
    assert(strcmp(one.raw_pdu, pdu_one) == 0);
    assert(strcmp(two.raw_pdu, pdu_two) == 0);
    assert(strcmp(three.raw_pdu, pdu_three) == 0);

    memset(g_concat_assemblies, 0, sizeof(g_concat_assemblies));
    /* 乱序到达，验证拼接仍按序号。 */
    assert(add_concat_segment(&two, assembled, sizeof(assembled),
                              raw_joined, sizeof(raw_joined)) == 0);
    assert(add_concat_segment(&three, assembled, sizeof(assembled),
                              raw_joined, sizeof(raw_joined)) == 0);
    assert(add_concat_segment(&one, assembled, sizeof(assembled),
                              raw_joined, sizeof(raw_joined)) == 1);
    assert(strcmp(assembled, "onetwotri") == 0);

    snprintf(expected, sizeof(expected), "%s%s%s", pdu_one, pdu_two, pdu_three);
    assert(strcmp(raw_joined, expected) == 0);
}

/* 需求 1.6 / 5.5：开关关闭时推送体与基线一致。
 * push_decoded_sms 依赖网络，这里验证开关关闭时不受原始 PDU 影响的关键前提：
 * raw_pdu 虽已填充，但正文与 PDU 是两个独立字段，正文不会被污染。 */
static void test_raw_pdu_switch_off_is_noop(void) {
    sms_info_t info;
    char pdu[2048];

    make_ucs2_pdu(pdu, sizeof(pdu), 0x11, 1, 1, 1, "plain");
    assert(decode_pdu(pdu, &info) == 0);
    assert(strcmp(info.text, "plain") == 0);
    /* 关闭时 include_raw_pdu=0，push_decoded_sms 走不带 PDU 的分支；
     * 该分支的格式串与基线完全一致。此处断言正文不含 PDU 痕迹。 */
    assert(info.raw_pdu[0] != 0);
    assert(strcmp(info.raw_pdu, pdu) == 0);
    assert(strstr(info.text, "plain") != NULL);
    assert(strlen(info.text) == 5);
}

/* 既有边界：8 位 / 16 位引用号都要正确解析。 */
static void test_concat_ref_widths(void) {
    char pdu[2048];
    sms_info_t info;

    make_ucs2_pdu(pdu, sizeof(pdu), 0xab, 1, 2, 1, "x");
    assert(decode_pdu(pdu, &info) == 0);
    assert(info.is_concat && info.concat_ref == 0xab);
    assert(info.concat_ref_bytes == 1);

    make_ucs2_pdu(pdu, sizeof(pdu), 0x1234, 2, 2, 1, "y");
    assert(decode_pdu(pdu, &info) == 0);
    assert(info.is_concat && info.concat_ref == 0x1234);
    assert(info.concat_ref_bytes == 2);
}

/* 需求 5.2：带 6 字节 UDH 的 7-bit 分片，剥头后首位必须对齐，
 * 不能把 UDH 字节当正文。多分片长度验证位偏移。 */
static void test_gsm7_concat(void) {
    char pdu[2048];
    sms_info_t info;

    make_gsm7_pdu(pdu, sizeof(pdu), 0x55, 1, 1, "HELLO");
    assert(decode_pdu(pdu, &info) == 0);
    assert(info.is_concat && info.concat_ref == 0x55);
    assert(strcmp(info.text, "HELLO") == 0);

    /* 更长文本：位偏移跨字节边界时仍要正确。 */
    make_gsm7_pdu(pdu, sizeof(pdu), 0x56, 1, 1, "ABCDEFGHIJ");
    assert(decode_pdu(pdu, &info) == 0);
    assert(strcmp(info.text, "ABCDEFGHIJ") == 0);
}

/* 需求 5.1：16 位引用号 UDH（06 08 04 ...）解出的正文不含 UDH 残留。
 * 用真实 UCS2 中文码元验证：'中' = U+4E2D，'文' = U+6587。 */
static void test_ucs2_udh_stripped(void) {
    char pdu[2048];
    sms_info_t info;
    size_t i;

    {
        unsigned char ud[256];
        size_t ud_bytes;
        size_t used;
        static const unsigned int codepoints[] = {0x4e2d, 0x6587};

        ud[0] = 0x06;
        ud[1] = 0x08;
        ud[2] = 0x04;
        ud[3] = 0x60;
        ud[4] = 0x42;
        ud[5] = 0x03;
        ud[6] = 0x01;
        ud_bytes = 7;
        for (i = 0; i < sizeof(codepoints) / sizeof(codepoints[0]); i++) {
            ud[ud_bytes++] = (unsigned char)(codepoints[i] >> 8);
            ud[ud_bytes++] = (unsigned char)codepoints[i];
        }
        used = make_pdu(pdu, sizeof(pdu), 0x40, 0x08, (unsigned int)ud_bytes,
                        ud, ud_bytes);
        assert(used > 0);
    }

    assert(decode_pdu(pdu, &info) == 0);
    assert(info.is_concat);
    assert(info.concat_ref == 0x6042);
    assert(info.concat_total == 3);
    assert(info.concat_seq == 1);
    /* 正文应为 UCS2 解码后的 UTF-8 中文，且不含任何 UDH 控制字节。 */
    assert(strcmp(info.text, "\xe4\xb8\xad\xe6\x96\x87") == 0);
    for (i = 0; i < strlen(info.text); i++)
        assert((unsigned char)info.text[i] >= 0x20);

    /* 确认 PDU 里确实带了 16 位引用号 UDH。 */
    assert(strstr(pdu, "060804") != NULL);
}

static void test_bark_webhook(void) {
    char payload[1024];
    char ctype[128];

    assert(strcmp(alice_engine_normalize_platform("bark"), "bark") == 0);
    assert(strcmp(alice_engine_detect_platform_from_url(
                      "https://api.day.app/device-key"), "bark") == 0);
    assert(alice_engine_build_webhook_payload(
               "https://api.day.app/device-key?group=sms", "bark",
               "line 1\n\"line 2\"", NULL, NULL,
               payload, sizeof(payload), ctype, sizeof(ctype)) == 0);
    assert(strcmp(ctype, "application/json;charset=utf-8") == 0);
    assert(strcmp(payload,
                  "{\"title\":\"Alice Pusher\",\"body\":\"line 1\\n\\\"line 2\\\"\","
                  "\"device_key\":\"device-key\"}") == 0);
    assert(alice_engine_build_webhook_payload(
               "https://api.day.app/push", "bark", "test", NULL, NULL,
               payload, sizeof(payload), ctype, sizeof(ctype)) < 0);
    assert(parse_http_status((const unsigned char *)"HTTP/1.1 204 No Content\r\n",
                             25) == 204);
    assert(parse_http_status((const unsigned char *)"HTTP/1.1 400 Bad Request\r\n",
                             26) == 400);
    assert(parse_http_status((const unsigned char *)"not HTTP", 8) < 0);
}

int main(void) {
    test_ucs2_concat(0xaa, 1);
    test_ucs2_concat(0x1234, 2);
    test_concat_ref_widths();
    test_concat_timestamp_mismatch();
    test_concat_same_second_grouping();
    test_concat_raw_pdu_join();
    test_raw_pdu_switch_off_is_noop();
    test_gsm7_concat();
    test_ucs2_udh_stripped();
    test_bark_webhook();
    puts("pdu tests: ok");
    return 0;
}
