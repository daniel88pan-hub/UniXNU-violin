// SPDX-License-Identifier: BSD-2-Clause-Patent
/*
 * ViolinPenPairCore.h — Wave 3.15 (v8.0) pure-C11 freestanding BLE MAC parser,
 * Focus Pen (M80p / P81c Focus Pen Pro) advertisement & service/GATT-UUID
 * classifier (incl. Xiaomi P81C FE10/FE11/FE12 vendor service + DIS 2A24..2A29),
 * 24A446 bluetoothd daemon-class signing-ID validator, persistent-bond
 * --connect-paired / --daemon unlimited-hold & auto-reconnect policy, and selftest (20/20).
 */

#ifndef VIOLIN_PEN_PAIR_CORE_H
#define VIOLIN_PEN_PAIR_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define VPEN_MODE_PROBE_API   0
#define VPEN_MODE_LIST_PAIRED 1
#define VPEN_MODE_SCAN        2
#define VPEN_MODE_PAIR_MAC    3
#define VPEN_MODE_PAIR_UUID   4
#define VPEN_MODE_PAIR_AUTO      5
#define VPEN_MODE_GATT_PROBE     6
#define VPEN_MODE_CONNECT_PAIRED 7
#define VPEN_MODE_SHOW_POPUP     8
#define VPEN_MODE_SCREENSHOT     9
#define VPEN_MODE_POWER_ON       10

#define VPEN_RC_OK            0
#define VPEN_RC_USAGE         1
#define VPEN_RC_UNAVAILABLE   2
#define VPEN_RC_CONNECT_FAIL  3
#define VPEN_RC_PAIR_FAIL     4
#define VPEN_RC_TIMEOUT       5

#define VPEN_CB_STATE_UNKNOWN       0
#define VPEN_CB_STATE_RESETTING     1
#define VPEN_CB_STATE_UNSUPPORTED   2
#define VPEN_CB_STATE_UNAUTHORIZED  3
#define VPEN_CB_STATE_POWERED_OFF   4
#define VPEN_CB_STATE_POWERED_ON    5

#define VPEN_PAIR_TYPE_JUST_WORKS   0
#define VPEN_PAIR_TYPE_PASSKEY_DISP 1
#define VPEN_PAIR_TYPE_PASSKEY_ENT  2
#define VPEN_PAIR_TYPE_PASSKEY_CONF 4
#define VPEN_PAIR_TYPE_OOB          5

#define VPEN_CAND_MATCH_EXACT_MAC   (1u << 0)
#define VPEN_CAND_MATCH_NAME        (1u << 1)
#define VPEN_CAND_MATCH_UUID_1812   (1u << 2)
#define VPEN_CAND_MATCH_UUID_FE11   (1u << 3)
#define VPEN_CAND_MATCH_MFG_XIAOMI  (1u << 4)
#define VPEN_CAND_MATCH_UUID_XIAOMI (1u << 5) /* FCC0 / FC66 / FE95 */
#define VPEN_CAND_MATCH_UUID_FEF5   (1u << 6) /* Dialog/Renesas SUOTA advertised by P81C */

#define VPEN_GATT_CHAR_OTHER        0u
#define VPEN_GATT_CHAR_PNP_ID       1u /* 2A50 */
#define VPEN_GATT_CHAR_BATTERY      2u /* 2A19 */
#define VPEN_GATT_CHAR_HID_REPORT   3u /* 2A4D */
#define VPEN_GATT_DESC_REPORT_REF   4u /* 2908 */
#define VPEN_GATT_CHAR_HID_INFO     5u /* 2A4A */
#define VPEN_GATT_CHAR_REPORT_MAP       6u /* 2A4B */
#define VPEN_GATT_DESC_CCCD             7u /* 2902 */
#define VPEN_GATT_CHAR_XIAOMI_NOTIFY    8u /* 0000FE12-AA6C-462A-964A-7F2ED5B3E512 / FED2 */
#define VPEN_GATT_CHAR_XIAOMI_WRITE     9u /* 0000FE11-AA6C-462A-964A-7F2ED5B3E512 / FED1 */
#define VPEN_GATT_CHAR_DIS_INFO         10u /* 2A24 / 2A26 / 2A27 / 2A28 / 2A29 / 2A00 */

#define VPEN_PAIR_OPT_USE_MITM      (1u << 0)
#define VPEN_PAIR_OPT_DIST_IRK      (1u << 1)
#define VPEN_PAIR_OPT_DISABLE_CTKD  (1u << 2)

#define VPEN_HOLD_INFINITE          0
#define VPEN_HOLD_MAX_FINITE_SEC    86400

static inline int vpen_hex_nibble(char c)
{
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (int)(c - 'A' + 10);
    return -1;
}

static inline char vpen_tolower(char c)
{
    if (c >= 'A' && c <= 'Z') return (char)(c + ('a' - 'A'));
    return c;
}

static inline bool vpen_str_icontains(const char *hay, const char *needle)
{
    if (!hay || !needle || !needle[0]) return false;
    for (size_t i = 0u; hay[i] != '\0'; ++i) {
        size_t j = 0u;
        while (needle[j] != '\0' && hay[i + j] != '\0' &&
               vpen_tolower(hay[i + j]) == vpen_tolower(needle[j])) {
            ++j;
        }
        if (needle[j] == '\0') return true;
    }
    return false;
}

static inline bool vpen_str_ieq(const char *a, const char *b)
{
    if (!a || !b) return false;
    size_t i = 0u;
    while (a[i] != '\0' && b[i] != '\0') {
        if (vpen_tolower(a[i]) != vpen_tolower(b[i])) return false;
        ++i;
    }
    return a[i] == '\0' && b[i] == '\0';
}

static inline bool vpen_str_iprefix(const char *s, const char *prefix)
{
    if (!s || !prefix) return false;
    size_t i = 0u;
    while (prefix[i] != '\0') {
        if (s[i] == '\0' || vpen_tolower(s[i]) != vpen_tolower(prefix[i])) return false;
        ++i;
    }
    return true;
}

static inline bool vpen_mac_is_valid(const uint8_t mac[6])
{
    if (!mac) return false;
    uint8_t or_all = 0u;
    uint8_t and_all = 0xFFu;
    for (unsigned i = 0u; i < 6u; ++i) {
        or_all |= mac[i];
        and_all &= mac[i];
    }
    return (or_all != 0u) && (and_all != 0xFFu);
}

static inline bool vpen_mac_equal(const uint8_t a[6], const uint8_t b[6])
{
    if (!a || !b) return false;
    for (unsigned i = 0u; i < 6u; ++i) {
        if (a[i] != b[i]) return false;
    }
    return true;
}

static inline bool vpen_parse_mac_bytes(const uint8_t *raw, size_t len, uint8_t out[6])
{
    if (!raw || !out || len != 6u) return false;
    if (!vpen_mac_is_valid(raw)) return false;
    for (unsigned i = 0u; i < 6u; ++i) out[i] = raw[i];
    return true;
}

static inline bool vpen_parse_adv_mac_bytes(const uint8_t *raw, size_t len, uint8_t out[6])
{
    if (!raw || !out) return false;
    if (len == 6u) {
        return vpen_parse_mac_bytes(raw, 6u, out);
    }
    if (len == 7u) {
        if (raw[6] <= 1u) {
            uint8_t rev[6];
            for (unsigned i = 0u; i < 6u; ++i) rev[i] = raw[5u - i];
            if (vpen_mac_is_valid(rev)) {
                for (unsigned i = 0u; i < 6u; ++i) out[i] = rev[i];
                return true;
            }
        }
        if (raw[0] <= 1u && vpen_mac_is_valid(raw + 1)) {
            for (unsigned i = 0u; i < 6u; ++i) out[i] = raw[1u + i];
            return true;
        }
    }
    return false;
}

static inline bool vpen_parse_mac_str(const char *s, uint8_t out[6])
{
    if (!s || !out) return false;
    while (*s == ' ' || *s == '\t') ++s;
    if ((s[0] == 'P' || s[0] == 'p') && (s[1] == 'u' || s[1] == 'U') &&
        (s[2] == 'b' || s[2] == 'B') && (s[3] == 'l' || s[3] == 'L') &&
        (s[4] == 'i' || s[4] == 'I') && (s[5] == 'c' || s[5] == 'C') &&
        (s[6] == ' ' || s[6] == '\t')) {
        s += 7;
        while (*s == ' ' || *s == '\t') ++s;
    }
    uint8_t tmp[6];
    char sep = '\0';
    for (unsigned i = 0u; i < 6u; ++i) {
        int hi = vpen_hex_nibble(s[0]);
        int lo = vpen_hex_nibble(s[1]);
        if (hi < 0 || lo < 0) return false;
        tmp[i] = (uint8_t)((hi << 4) | lo);
        s += 2;
        if (i < 5u) {
            if (s[0] != ':' && s[0] != '-') return false;
            if (sep == '\0') sep = s[0];
            else if (s[0] != sep) return false;
            ++s;
        }
    }
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') ++s;
    if (*s != '\0') return false;
    if (!vpen_mac_is_valid(tmp)) return false;
    for (unsigned i = 0u; i < 6u; ++i) out[i] = tmp[i];
    return true;
}

static inline void vpen_format_mac(const uint8_t mac[6], char out[18])
{
    static const char kHex[16] = {
        '0','1','2','3','4','5','6','7','8','9','A','B','C','D','E','F'
    };
    if (!mac || !out) return;
    for (unsigned i = 0u; i < 6u; ++i) {
        out[i * 3u + 0u] = kHex[(mac[i] >> 4u) & 0xFu];
        out[i * 3u + 1u] = kHex[mac[i] & 0xFu];
        if (i < 5u) out[i * 3u + 2u] = ':';
    }
    out[17] = '\0';
}

static inline uint32_t vpen_classify_service_uuid_str(const char *uuid_str)
{
    if (!uuid_str || !uuid_str[0]) return 0u;
    if (vpen_str_ieq(uuid_str, "1812") || vpen_str_iprefix(uuid_str, "00001812")) {
        return VPEN_CAND_MATCH_UUID_1812;
    }
    if (vpen_str_ieq(uuid_str, "FE11") || vpen_str_iprefix(uuid_str, "0000FE11") ||
        vpen_str_ieq(uuid_str, "FE10") || vpen_str_iprefix(uuid_str, "0000FE10") ||
        vpen_str_ieq(uuid_str, "FED0") || vpen_str_iprefix(uuid_str, "0000FED0")) {
        return VPEN_CAND_MATCH_UUID_FE11;
    }
    if (vpen_str_ieq(uuid_str, "FEF5") || vpen_str_iprefix(uuid_str, "0000FEF5")) {
        return VPEN_CAND_MATCH_UUID_FEF5;
    }
    if (vpen_str_ieq(uuid_str, "FCC0") || vpen_str_iprefix(uuid_str, "0000FCC0") ||
        vpen_str_ieq(uuid_str, "FC66") || vpen_str_iprefix(uuid_str, "0000FC66") ||
        vpen_str_ieq(uuid_str, "FE95") || vpen_str_iprefix(uuid_str, "0000FE95")) {
        return VPEN_CAND_MATCH_UUID_XIAOMI;
    }
    return 0u;
}

static inline uint32_t vpen_classify_gatt_uuid_str(const char *uuid_str)
{
    if (!uuid_str || !uuid_str[0]) return VPEN_GATT_CHAR_OTHER;
    if (vpen_str_ieq(uuid_str, "2A50") || vpen_str_iprefix(uuid_str, "00002A50")) {
        return VPEN_GATT_CHAR_PNP_ID;
    }
    if (vpen_str_ieq(uuid_str, "2A19") || vpen_str_iprefix(uuid_str, "00002A19")) {
        return VPEN_GATT_CHAR_BATTERY;
    }
    if (vpen_str_ieq(uuid_str, "2A4D") || vpen_str_iprefix(uuid_str, "00002A4D")) {
        return VPEN_GATT_CHAR_HID_REPORT;
    }
    if (vpen_str_ieq(uuid_str, "2908") || vpen_str_iprefix(uuid_str, "00002908")) {
        return VPEN_GATT_DESC_REPORT_REF;
    }
    if (vpen_str_ieq(uuid_str, "2A4A") || vpen_str_iprefix(uuid_str, "00002A4A")) {
        return VPEN_GATT_CHAR_HID_INFO;
    }
    if (vpen_str_ieq(uuid_str, "2A4B") || vpen_str_iprefix(uuid_str, "00002A4B")) {
        return VPEN_GATT_CHAR_REPORT_MAP;
    }
    if (vpen_str_ieq(uuid_str, "2902") || vpen_str_iprefix(uuid_str, "00002902")) {
        return VPEN_GATT_DESC_CCCD;
    }
    if (vpen_str_ieq(uuid_str, "FE12") || vpen_str_iprefix(uuid_str, "0000FE12") ||
        vpen_str_ieq(uuid_str, "FED2") || vpen_str_iprefix(uuid_str, "0000FED2")) {
        return VPEN_GATT_CHAR_XIAOMI_NOTIFY;
    }
    if (vpen_str_ieq(uuid_str, "FE11") || vpen_str_iprefix(uuid_str, "0000FE11") ||
        vpen_str_ieq(uuid_str, "FED1") || vpen_str_iprefix(uuid_str, "0000FED1")) {
        return VPEN_GATT_CHAR_XIAOMI_WRITE;
    }
    if (vpen_str_ieq(uuid_str, "2A24") || vpen_str_iprefix(uuid_str, "00002A24") ||
        vpen_str_ieq(uuid_str, "2A26") || vpen_str_iprefix(uuid_str, "00002A26") ||
        vpen_str_ieq(uuid_str, "2A27") || vpen_str_iprefix(uuid_str, "00002A27") ||
        vpen_str_ieq(uuid_str, "2A28") || vpen_str_iprefix(uuid_str, "00002A28") ||
        vpen_str_ieq(uuid_str, "2A29") || vpen_str_iprefix(uuid_str, "00002A29")) {
        return VPEN_GATT_CHAR_DIS_INFO;
    }
    return VPEN_GATT_CHAR_OTHER;
}

static inline uint32_t vpen_classify_adv(const char *name,
                                         bool has_uuid_1812,
                                         bool has_uuid_fe11,
                                         const uint8_t *mfg,
                                         size_t mfg_len,
                                         const uint8_t *have_mac,
                                         const uint8_t *target_mac)
{
    uint32_t flags = 0u;
    if (have_mac && target_mac && vpen_mac_is_valid(target_mac) &&
        vpen_mac_equal(have_mac, target_mac)) {
        flags |= VPEN_CAND_MATCH_EXACT_MAC;
    }
    if (name && (vpen_str_icontains(name, "focus pen") ||
                 vpen_str_icontains(name, "smart pen") ||
                 vpen_str_icontains(name, "xiaomi pen") ||
                 vpen_str_icontains(name, "mi pen") ||
                 vpen_str_icontains(name, "active pen") ||
                 vpen_str_icontains(name, "stylus") ||
                 vpen_str_icontains(name, "m80p") ||
                 vpen_str_icontains(name, "p81c"))) {
        flags |= VPEN_CAND_MATCH_NAME;
    }
    if (has_uuid_1812) flags |= VPEN_CAND_MATCH_UUID_1812;
    if (has_uuid_fe11) flags |= VPEN_CAND_MATCH_UUID_FE11;
    if (mfg && mfg_len >= 2u) {
        const uint16_t cid = (uint16_t)((uint16_t)mfg[0] | ((uint16_t)mfg[1] << 8u));
        if (cid == 0x038Fu || cid == 0x0022u) {
            flags |= VPEN_CAND_MATCH_MFG_XIAOMI;
        }
    }
    return flags;
}

static inline bool vpen_is_auto_pair_candidate(uint32_t flags)
{
    if (flags & VPEN_CAND_MATCH_EXACT_MAC) return true;
    if (flags & VPEN_CAND_MATCH_UUID_FE11) return true;
    if (flags & VPEN_CAND_MATCH_NAME) return true;
    if ((flags & VPEN_CAND_MATCH_UUID_1812) &&
        ((flags & VPEN_CAND_MATCH_MFG_XIAOMI) || (flags & VPEN_CAND_MATCH_UUID_XIAOMI))) {
        return true;
    }
    return false;
}

static inline int vpen_compute_exit_code(int mode,
                                         bool completed,
                                         int completed_rc)
{
    if (completed) {
        return completed_rc;
    }
    if (mode == VPEN_MODE_SCAN) {
        return VPEN_RC_OK;
    }
    return VPEN_RC_TIMEOUT;
}

static inline bool vpen_should_fallback_uuid_scan(int mode,
                                                  uint32_t discovered_count,
                                                  bool already_tried_fallback,
                                                  bool active_connecting,
                                                  bool completed)
{
    if (completed || active_connecting || already_tried_fallback) {
        return false;
    }
    if (mode != VPEN_MODE_SCAN &&
        mode != VPEN_MODE_PAIR_MAC &&
        mode != VPEN_MODE_PAIR_UUID &&
        mode != VPEN_MODE_PAIR_AUTO &&
        mode != VPEN_MODE_GATT_PROBE &&
        mode != VPEN_MODE_CONNECT_PAIRED) {
        return false;
    }
    return discovered_count == 0u;
}

static inline bool vpen_should_initiate_pairing(int mode)
{
    return (mode == VPEN_MODE_PAIR_MAC ||
            mode == VPEN_MODE_PAIR_UUID ||
            mode == VPEN_MODE_PAIR_AUTO);
}

/*
 * Wave 3.13: Skip redundant pairPeer:options: initiation / 5s escalation when
 * running --connect-paired / --gatt-probe, or when --pair-auto/--pair-mac/
 * --pair-uuid matches an already-bonded peer (wasPaired==1) without --unpair-first.
 */
static inline bool vpen_should_skip_pairing_for_bonded(int mode,
                                                       bool was_paired,
                                                       bool unpair_first)
{
    if (mode == VPEN_MODE_GATT_PROBE || mode == VPEN_MODE_CONNECT_PAIRED) {
        return true;
    }
    if (vpen_should_initiate_pairing(mode) && was_paired && !unpair_first) {
        return true;
    }
    return false;
}

static inline bool vpen_should_escalate_pair_agent(int mode,
                                                   bool has_active_peripheral,
                                                   bool did_connect,
                                                   bool pair_agent_invoked,
                                                   bool completed)
{
    if (completed || !has_active_peripheral || did_connect || pair_agent_invoked) {
        return false;
    }
    return vpen_should_initiate_pairing(mode);
}

/*
 * Wave 3.18 (24A446 SpringBoard.framework/BannersAuthorizedBundleIDs.plist +
 * BannerKit BNBannerSourceListener 0x1cdd1f1e4..0x1cdd1f228):
 * BNBannerSourceListener rejects any XPC client whose [remoteProcess bundleIdentifier]
 * is not listed in SpringBoard's BannersAuthorizedBundleIDs.plist ("not an authorized
 * bundle ID"). "com.apple.BannerKitTest" satisfies BOTH:
 *   1) Whitelisted in 24A446 BannersAuthorizedBundleIDs.plist (0 app collision)
 *   2) Starts with "com.apple" -> 24A446 bluetoothd sets isApp = 0 -> fAppState = 0x20
 *      (daemon class), preserving BLE programmatic pairing & HOGP!
 */
#define VPEN_BANNERKIT_AUTH_BUNDLE_ID "com.apple.BannerKitTest"

static inline bool vpen_str_eq_exact(const char *a, const char *b)
{
    if (!a || !b) return false;
    size_t i = 0u;
    while (a[i] != '\0' && b[i] != '\0') {
        if (a[i] != b[i]) return false;
        ++i;
    }
    return (a[i] == '\0' && b[i] == '\0');
}

static inline bool vpen_is_bannerkit_authorized_id(const char *bundle_id)
{
    if (!bundle_id || !bundle_id[0]) return false;
    return vpen_str_eq_exact(bundle_id, "com.apple.BannerKitTest") ||
           vpen_str_eq_exact(bundle_id, "com.apple.pencil.pairing.app") ||
           vpen_str_eq_exact(bundle_id, "com.apple.BluetoothUIService");
}

/*
 * Wave 3.12 (24A446 bluetoothd AppMonitor 0x1000a771c..0x1000a78a4):
 * For a non-BKS CLI binary (bksState == 0), bluetoothd sets isApp = 1 if
 * [signingId containsString:@"."] && ![signingId hasPrefix:@"com.apple"].
 * When isApp == 1, AppMonitor::applicationStateForProcess: (0x100036f34)
 * returns 0x01/0x02 instead of 0x20 (daemon), breaking BOTH
 * PairingManager::findPairingAgentForDevice (0x10048ab6c: cmp w9, #0x20)
 * AND CBCentralSession::connectPeripheral (0x1001988ac: cmp w8, #0x20).
 * A dotless signing ID (e.g. "violin-pen-pair") cleanly sets isApp = 0 -> fAppState = 0x20!
 */
static inline bool vpen_is_daemon_signing_id(const char *signing_id)
{
    if (!signing_id || !signing_id[0]) return false;
    bool has_dot = false;
    for (size_t i = 0u; signing_id[i] != '\0'; ++i) {
        if (signing_id[i] == '.') {
            has_dot = true;
            break;
        }
    }
    if (!has_dot) return true;
    /* Exact case-sensitive prefix check matching bluetoothd 0x1000a7758 (@"com.apple") */
    const char *p = "com.apple";
    for (size_t i = 0u; p[i] != '\0'; ++i) {
        if (signing_id[i] != p[i]) return false;
    }
    return true;
}

/*
 * Wave 3.11 (24A446 bluetoothd 0x1006f47cc..0x1006f4858 + CoreBluetooth 0x207139908):
 * respondToPairingRequest:type:accept:data: expects an NSDictionary* (or nil), NOT an
 * NSNumber*. Passkey dictionary entry is only read by bluetoothd when ((1u << type) & 0x16u)
 * (types 1, 2, 4). For Just Works (type == 0), data MUST be nil / empty dictionary.
 */
static inline bool vpen_pairing_response_needs_passkey(int pairing_type)
{
    if (pairing_type < 0 || pairing_type > 4) return false;
    return (((1u << (unsigned)pairing_type) & 0x16u) != 0u);
}

static inline bool vpen_pairing_response_needs_oob(int pairing_type)
{
    return pairing_type == VPEN_PAIR_TYPE_OOB;
}

/*
 * Wave 3.11 (24A446 bluetoothd 0x100486144 + 0x10048aa1c):
 * CBPairingAgent delegate registration (CBMsgIdPairingAgentRegistered, msgId=10 with
 * kCBMsgArgProgrammaticPairing=1) MUST be issued AFTER CBCentralManager reaches
 * CBManagerStatePoweredOn (5), so the XPC sessionId is live in PairingManager::fSessions
 * and session->fPairingAgentState transitions to 2 (programmatic).
 */
static inline bool vpen_should_register_pairing_agent(int cb_state, bool already_registered)
{
    return (!already_registered) && (cb_state == VPEN_CB_STATE_POWERED_ON);
}

/*
 * Wave 3.11 post-boot / post-respawn wait-ready guard:
 * On 24A446, bluetoothd may take up to ~150s after boot/respawn before CBCentralManager
 * transitions from state=2 (Unsupported) to state=5 (PoweredOn).
 */
static inline bool vpen_should_wait_cb_ready(int cb_state, int wait_ready_sec, int elapsed_sec)
{
    if (cb_state == VPEN_CB_STATE_POWERED_ON) return false;
    if (wait_ready_sec <= 0) return false;
    return elapsed_sec < wait_ready_sec;
}

/*
 * Wave 3.11 pairPeer:options: policy builder (24A446 bluetoothd 0x1006f438c..0x1006f4448):
 * Default for Xiaomi Focus Pen Pro (P81C, LE Legacy Just Works):
 *   UseMITMAuthentication = NO, DistributeIRK = YES, DisableCTKD = YES.
 */
static inline uint32_t vpen_build_pair_policy(bool request_mitm,
                                              bool distribute_irk,
                                              bool disable_ctkd)
{
    uint32_t mask = 0u;
    if (request_mitm)   mask |= VPEN_PAIR_OPT_USE_MITM;
    if (distribute_irk) mask |= VPEN_PAIR_OPT_DIST_IRK;
    if (disable_ctkd)   mask |= VPEN_PAIR_OPT_DISABLE_CTKD;
    return mask;
}

/*
 * Wave 3.15 (v8.0): Unlimited resident hold (--daemon or --hold 0) and
 * bounded-backoff auto-reconnect policy so bluetoothd keeps the Focus Pen Pro
 * HOGP link alive across sleep/wake without a 120s timer expiry.
 */
static inline bool vpen_is_infinite_hold(int hold_sec, bool daemon_mode)
{
    return daemon_mode || (hold_sec <= VPEN_HOLD_INFINITE);
}

static inline int vpen_normalize_hold_sec(int raw_hold,
                                          bool hold_explicit,
                                          int mode,
                                          bool daemon_mode)
{
    if (daemon_mode) {
        return VPEN_HOLD_INFINITE;
    }
    if (hold_explicit) {
        if (raw_hold <= 0) return VPEN_HOLD_INFINITE;
        if (raw_hold > VPEN_HOLD_MAX_FINITE_SEC) return VPEN_HOLD_MAX_FINITE_SEC;
        return raw_hold;
    }
    if (mode == VPEN_MODE_CONNECT_PAIRED || mode == VPEN_MODE_GATT_PROBE) {
        return 8;
    }
    if (mode == VPEN_MODE_PAIR_AUTO) {
        return 6;
    }
    return 4;
}

static inline bool vpen_should_auto_reconnect(bool daemon_mode,
                                              bool infinite_hold,
                                              bool shutting_down,
                                              bool has_peripheral)
{
    if (shutting_down || !has_peripheral) return false;
    return daemon_mode || infinite_hold;
}

static inline uint32_t vpen_reconnect_backoff_ms(uint32_t consecutive_failures)
{
    if (consecutive_failures == 0u) return 500u;
    if (consecutive_failures == 1u) return 1000u;
    if (consecutive_failures == 2u) return 2000u;
    if (consecutive_failures == 3u) return 3000u;
    return 5000u;
}

/* Wave 3.16 (v8.1): Throttle high-rate 2A4D HID Report stdout in --quiet / --daemon mode
 * so 200 Hz live pen strokes never flood SSH/TTY pipes while preserving initial 3 samples,
 * periodic 500-packet heartbeats, and 100% of PnP/Battery/ReportMap/FE12 logs. */
#define VPEN_QUIET_HID_INITIAL_LOGS   3u
#define VPEN_QUIET_HID_SUMMARY_EVERY  500u

static inline bool vpen_should_log_gatt_val(bool quiet, uint32_t gatt_kind, uint32_t hid_seq)
{
    if (!quiet) return true;
    if (gatt_kind != VPEN_GATT_CHAR_HID_REPORT) return true;
    if (hid_seq <= VPEN_QUIET_HID_INITIAL_LOGS) return true;
    return (hid_seq % VPEN_QUIET_HID_SUMMARY_EVERY) == 0u;
}

/*
 * Wave 3.17 (v9.0): Pure-C freestanding native Pencil popup formatter, SF Symbol
 * selector, popup debounce/edge tracker, and screenshot dimension/stride helper.
 */
#define VPEN_POPUP_COOLDOWN_MS   3000ULL
#define VPEN_POPUP_TRIGGER_NONE  0u
#define VPEN_POPUP_TRIGGER_CONN  1u
#define VPEN_POPUP_TRIGGER_DOCK  2u
#define VPEN_POPUP_TRIGGER_CHG   3u
#define VPEN_POPUP_TRIGGER_BAT   4u

typedef struct {
    bool     initialized;
    bool     connected;
    bool     docked;
    bool     charging;
    int32_t  battery_pct;
    uint64_t last_popup_ms;
    bool     awaiting_first_battery;
} VPenPopupTracker;

static inline void vpen_popup_tracker_init(VPenPopupTracker *t)
{
    if (!t) return;
    t->initialized = false;
    t->connected = false;
    t->docked = false;
    t->charging = false;
    t->battery_pct = -1;
    t->last_popup_ms = 0ULL;
    t->awaiting_first_battery = false;
}

static inline int32_t vpen_clamp_battery_pct(int32_t pct)
{
    if (pct < 0) return -1;
    if (pct > 100) return 100;
    return pct;
}

static inline const char *vpen_battery_sf_symbol(int32_t battery_pct, bool charging)
{
    if (charging) return "battery.100.bolt";
    if (battery_pct < 0) return "battery.100";
    if (battery_pct >= 88) return "battery.100";
    if (battery_pct >= 63) return "battery.75";
    if (battery_pct >= 38) return "battery.50";
    if (battery_pct >= 13) return "battery.25";
    return "battery.0";
}

static inline size_t vpen_format_popup_subtitle(int32_t battery_pct,
                                                bool charging,
                                                char *out,
                                                size_t cap)
{
    if (!out || cap == 0u) return 0u;
    int32_t pct = vpen_clamp_battery_pct(battery_pct);
    const char *state = charging ? ((pct == 100) ? "Charged" : "Charging") : "Connected";
    char tmp[48];
    size_t pos = 0u;
    if (pct >= 0) {
        if (pct >= 100) {
            tmp[pos++] = '1';
            tmp[pos++] = '0';
            tmp[pos++] = '0';
        } else if (pct >= 10) {
            tmp[pos++] = (char)('0' + (pct / 10));
            tmp[pos++] = (char)('0' + (pct % 10));
        } else {
            tmp[pos++] = (char)('0' + pct);
        }
        tmp[pos++] = '%';
        tmp[pos++] = ' ';
        tmp[pos++] = '\xC2'; /* UTF-8 middle dot U+00B7 */
        tmp[pos++] = '\xB7';
        tmp[pos++] = ' ';
    }
    for (size_t i = 0u; state[i] != '\0' && pos + 1u < sizeof(tmp); ++i) {
        tmp[pos++] = state[i];
    }
    tmp[pos] = '\0';
    size_t n = (pos < cap - 1u) ? pos : (cap - 1u);
    for (size_t i = 0u; i < n; ++i) out[i] = tmp[i];
    out[n] = '\0';
    return n;
}

static inline uint32_t vpen_popup_tracker_update(VPenPopupTracker *t,
                                                 bool connected,
                                                 bool docked,
                                                 bool charging,
                                                 int32_t battery_pct,
                                                 uint64_t now_ms)
{
    if (!t) return VPEN_POPUP_TRIGGER_NONE;
    int32_t pct = vpen_clamp_battery_pct(battery_pct);
    uint32_t reason = VPEN_POPUP_TRIGGER_NONE;

    if (!t->initialized) {
        t->initialized = true;
        if (charging) reason = VPEN_POPUP_TRIGGER_CHG;
        else if (docked) reason = VPEN_POPUP_TRIGGER_DOCK;
        else if (connected) reason = VPEN_POPUP_TRIGGER_CONN;
        if (reason != VPEN_POPUP_TRIGGER_NONE && pct < 0) {
            t->awaiting_first_battery = true;
        }
    } else {
        if (!t->charging && charging) {
            reason = VPEN_POPUP_TRIGGER_CHG;
        } else if (!t->docked && docked) {
            reason = VPEN_POPUP_TRIGGER_DOCK;
        } else if (!t->connected && connected) {
            reason = VPEN_POPUP_TRIGGER_CONN;
            if (pct < 0) t->awaiting_first_battery = true;
        } else if (t->awaiting_first_battery && pct >= 0 && (connected || docked || charging)) {
            reason = VPEN_POPUP_TRIGGER_BAT;
            t->awaiting_first_battery = false;
        }
    }

    if (!connected && !docked && !charging) {
        t->awaiting_first_battery = false;
    }

    t->connected = connected;
    t->docked = docked;
    t->charging = charging;
    if (pct >= 0) t->battery_pct = pct;

    if (reason == VPEN_POPUP_TRIGGER_NONE) return VPEN_POPUP_TRIGGER_NONE;

    /* Allow immediate battery refinement right after connect; debounce duplicate edges */
    if (reason != VPEN_POPUP_TRIGGER_BAT &&
        t->last_popup_ms != 0ULL &&
        now_ms >= t->last_popup_ms &&
        (now_ms - t->last_popup_ms) < VPEN_POPUP_COOLDOWN_MS) {
        return VPEN_POPUP_TRIGGER_NONE;
    }
    t->last_popup_ms = (now_ms != 0ULL) ? now_ms : 1ULL;
    return reason;
}

static inline bool vpen_calc_screenshot_dims(uint32_t src_w,
                                             uint32_t src_h,
                                             uint32_t max_w,
                                             uint32_t *out_w,
                                             uint32_t *out_h,
                                             uint32_t *out_bpr)
{
    if (src_w == 0u || src_h == 0u || src_w > 16384u || src_h > 16384u) return false;
    uint32_t w = src_w;
    uint32_t h = src_h;
    if (max_w >= 64u && w > max_w) {
        uint64_t scaled_h = ((uint64_t)h * (uint64_t)max_w + (uint64_t)(w / 2u)) / (uint64_t)w;
        if (scaled_h == 0u) scaled_h = 1u;
        w = max_w;
        h = (uint32_t)scaled_h;
    }
    uint64_t raw_bpr = (uint64_t)w * 4ULL;
    uint64_t aligned_bpr = (raw_bpr + 63ULL) & ~63ULL;
    if (aligned_bpr > 0x10000000ULL) return false;
    if (out_w) *out_w = w;
    if (out_h) *out_h = h;
    if (out_bpr) *out_bpr = (uint32_t)aligned_bpr;
    return true;
}

static inline int vpen_pair_core_selftest(uint32_t *passed_out)
{
    uint32_t pass = 0u;
    uint8_t m1[6], m2[6];
    char buf[18];

    /* 1. MAC string parse & uppercase format */
    if (vpen_parse_mac_str("28:ce:15:1c:28:0c", m1) &&
        vpen_parse_mac_str("Public 28-CE-15-1C-28-0C", m2) &&
        vpen_mac_equal(m1, m2)) {
        vpen_format_mac(m1, buf);
        if (buf[0] == '2' && buf[1] == '8' && buf[2] == ':' && buf[15] == '0' && buf[16] == 'C' && buf[17] == '\0') {
            pass++;
        }
    }

    /* 2. Invalid MAC rejection */
    if (!vpen_parse_mac_str("00:00:00:00:00:00", m1) &&
        !vpen_parse_mac_str("FF:FF:FF:FF:FF:FF", m1) &&
        !vpen_parse_mac_str("Random 11:22:33:44:55:66", m1) &&
        !vpen_parse_mac_str("11:22-33:44:55:66", m1) &&
        !vpen_parse_mac_str("11:22:33:44:55", m1)) {
        pass++;
    }

    /* 3. Raw 6-byte + 7-byte AD 0x1B MAC parsing */
    {
        const uint8_t raw6[6]  = {0x28u, 0xCEu, 0x15u, 0x1Cu, 0x28u, 0x0Cu};
        const uint8_t ad1b[7]  = {0x0Cu, 0x28u, 0x1Cu, 0x15u, 0xCEu, 0x28u, 0x00u};
        const uint8_t z[6]     = {0u, 0u, 0u, 0u, 0u, 0u};
        if (vpen_parse_mac_bytes(raw6, 6u, m1) &&
            !vpen_parse_mac_bytes(raw6, 5u, m2) &&
            !vpen_parse_mac_bytes(z, 6u, m2) &&
            vpen_parse_adv_mac_bytes(ad1b, 7u, m2) &&
            vpen_mac_equal(m1, m2)) {
            pass++;
        }
    }

    /* 4. Advertisement classification & auto-pair gating */
    {
        const uint8_t tgt[6] = {0x28u, 0xCEu, 0x15u, 0x1Cu, 0x28u, 0x0Cu};
        const uint8_t mfg_p81c[4] = {0x22u, 0x00u, 0x81u, 0x50u};
        const uint8_t mfg_ap[4]   = {0x4Cu, 0x00u, 0x01u, 0x02u};
        uint32_t f_exact = vpen_classify_adv(NULL, false, false, NULL, 0u, tgt, tgt);
        uint32_t f_name  = vpen_classify_adv("Xiaomi Focus Pen Pro", true, false, mfg_p81c, 4u, NULL, NULL);
        uint32_t f_fe11  = vpen_classify_adv(NULL, false, true, NULL, 0u, NULL, NULL);
        uint32_t f_mihid = vpen_classify_adv(NULL, true, false, mfg_p81c, 4u, NULL, NULL);
        uint32_t f_other = vpen_classify_adv("AirPods Pro", true, false, mfg_ap, 4u, NULL, tgt);
        if (vpen_is_auto_pair_candidate(f_exact) &&
            vpen_is_auto_pair_candidate(f_name) &&
            vpen_is_auto_pair_candidate(f_fe11) &&
            vpen_is_auto_pair_candidate(f_mihid) &&
            !vpen_is_auto_pair_candidate(f_other)) {
            pass++;
        }
    }

    /* 5. Service UUID classifier (including P81C live FEF5) */
    if (vpen_classify_service_uuid_str("1812") == VPEN_CAND_MATCH_UUID_1812 &&
        vpen_classify_service_uuid_str("00001812-0000-1000-8000-00805F9B34FB") == VPEN_CAND_MATCH_UUID_1812 &&
        vpen_classify_service_uuid_str("fe11") == VPEN_CAND_MATCH_UUID_FE11 &&
        vpen_classify_service_uuid_str("FEF5") == VPEN_CAND_MATCH_UUID_FEF5 &&
        vpen_classify_service_uuid_str("0000fef5-0000-1000-8000-00805f9b34fb") == VPEN_CAND_MATCH_UUID_FEF5 &&
        vpen_classify_service_uuid_str("FCC0") == VPEN_CAND_MATCH_UUID_XIAOMI &&
        vpen_classify_service_uuid_str("180A") == 0u) {
        pass++;
    }

    /* 6. Exit-code & midpoint UUID-fallback state machine */
    if (vpen_compute_exit_code(VPEN_MODE_SCAN, false, 0) == VPEN_RC_OK &&
        vpen_compute_exit_code(VPEN_MODE_PAIR_AUTO, false, 0) == VPEN_RC_TIMEOUT &&
        vpen_compute_exit_code(VPEN_MODE_PAIR_MAC, false, 0) == VPEN_RC_TIMEOUT &&
        vpen_compute_exit_code(VPEN_MODE_PAIR_UUID, false, 0) == VPEN_RC_TIMEOUT &&
        vpen_compute_exit_code(VPEN_MODE_PAIR_AUTO, true, VPEN_RC_OK) == VPEN_RC_OK &&
        vpen_compute_exit_code(VPEN_MODE_PAIR_AUTO, true, VPEN_RC_PAIR_FAIL) == VPEN_RC_PAIR_FAIL &&
        vpen_should_fallback_uuid_scan(VPEN_MODE_SCAN, 0u, false, false, false) &&
        !vpen_should_fallback_uuid_scan(VPEN_MODE_SCAN, 1u, false, false, false) &&
        !vpen_should_fallback_uuid_scan(VPEN_MODE_PAIR_AUTO, 0u, true, false, false)) {
        pass++;
    }

    /* 7. CBPairingAgent escalation watchdog guard */
    if (vpen_should_escalate_pair_agent(VPEN_MODE_PAIR_MAC, true, false, false, false) &&
        vpen_should_escalate_pair_agent(VPEN_MODE_PAIR_AUTO, true, false, false, false) &&
        !vpen_should_escalate_pair_agent(VPEN_MODE_PAIR_MAC, true, true, false, false) &&
        !vpen_should_escalate_pair_agent(VPEN_MODE_PAIR_MAC, true, false, true, false) &&
        !vpen_should_escalate_pair_agent(VPEN_MODE_SCAN, true, false, false, false) &&
        !vpen_should_escalate_pair_agent(VPEN_MODE_PAIR_MAC, false, false, false, false)) {
        pass++;
    }

    /* 8. GATT characteristic/descriptor UUID classifier */
    if (vpen_classify_gatt_uuid_str("2A50") == VPEN_GATT_CHAR_PNP_ID &&
        vpen_classify_gatt_uuid_str("00002a50-0000-1000-8000-00805f9b34fb") == VPEN_GATT_CHAR_PNP_ID &&
        vpen_classify_gatt_uuid_str("2A19") == VPEN_GATT_CHAR_BATTERY &&
        vpen_classify_gatt_uuid_str("2A4D") == VPEN_GATT_CHAR_HID_REPORT &&
        vpen_classify_gatt_uuid_str("2908") == VPEN_GATT_DESC_REPORT_REF &&
        vpen_classify_gatt_uuid_str("2A00") == VPEN_GATT_CHAR_OTHER) {
        pass++;
    }

    /* 9. Wave 3.11 respondToPairingRequest data marshaling guard (bluetoothd 0x1006f47e8) */
    if (!vpen_pairing_response_needs_passkey(VPEN_PAIR_TYPE_JUST_WORKS) &&
        vpen_pairing_response_needs_passkey(VPEN_PAIR_TYPE_PASSKEY_DISP) &&
        vpen_pairing_response_needs_passkey(VPEN_PAIR_TYPE_PASSKEY_ENT) &&
        !vpen_pairing_response_needs_passkey(3) &&
        vpen_pairing_response_needs_passkey(VPEN_PAIR_TYPE_PASSKEY_CONF) &&
        !vpen_pairing_response_needs_passkey(VPEN_PAIR_TYPE_OOB) &&
        !vpen_pairing_response_needs_passkey(-1) &&
        vpen_pairing_response_needs_oob(VPEN_PAIR_TYPE_OOB) &&
        !vpen_pairing_response_needs_oob(VPEN_PAIR_TYPE_JUST_WORKS)) {
        pass++;
    }

    /* 10. Wave 3.11 post-PoweredOn CBPairingAgent registration guard */
    if (!vpen_should_register_pairing_agent(VPEN_CB_STATE_UNKNOWN, false) &&
        !vpen_should_register_pairing_agent(VPEN_CB_STATE_UNSUPPORTED, false) &&
        !vpen_should_register_pairing_agent(VPEN_CB_STATE_POWERED_OFF, false) &&
        vpen_should_register_pairing_agent(VPEN_CB_STATE_POWERED_ON, false) &&
        !vpen_should_register_pairing_agent(VPEN_CB_STATE_POWERED_ON, true)) {
        pass++;
    }

    /* 11. Wave 3.11 post-boot/respawn wait-ready guard */
    if (!vpen_should_wait_cb_ready(VPEN_CB_STATE_UNSUPPORTED, 0, 0) &&
        vpen_should_wait_cb_ready(VPEN_CB_STATE_UNSUPPORTED, 180, 0) &&
        vpen_should_wait_cb_ready(VPEN_CB_STATE_UNSUPPORTED, 180, 179) &&
        !vpen_should_wait_cb_ready(VPEN_CB_STATE_UNSUPPORTED, 180, 180) &&
        !vpen_should_wait_cb_ready(VPEN_CB_STATE_POWERED_ON, 180, 10)) {
        pass++;
    }

    /* 12. Wave 3.11 pairPeer:options: Legacy Just Works policy builder */
    {
        uint32_t def_pol = vpen_build_pair_policy(false, true, true);
        uint32_t mitm_pol = vpen_build_pair_policy(true, true, false);
        if ((def_pol & VPEN_PAIR_OPT_USE_MITM) == 0u &&
            (def_pol & VPEN_PAIR_OPT_DIST_IRK) != 0u &&
            (def_pol & VPEN_PAIR_OPT_DISABLE_CTKD) != 0u &&
            (mitm_pol & VPEN_PAIR_OPT_USE_MITM) != 0u &&
            (mitm_pol & VPEN_PAIR_OPT_DISABLE_CTKD) == 0u) {
            pass++;
        }
    }

    /* 13. Wave 3.12 daemon-class signing ID validator (bluetoothd 0x1000a7744) */
    if (vpen_is_daemon_signing_id("violin-pen-pair") &&
        !vpen_is_daemon_signing_id("org.example.pen-app") &&
        !vpen_is_daemon_signing_id("") &&
        !vpen_is_daemon_signing_id(NULL) &&
        vpen_is_daemon_signing_id("com.apple.bluetoothd")) {
        pass++;
    }

    /* 14. Wave 3.12 --gatt-probe never initiates/escalates pairing, allows UUID fallback */
    if (!vpen_should_initiate_pairing(VPEN_MODE_GATT_PROBE) &&
        vpen_should_initiate_pairing(VPEN_MODE_PAIR_MAC) &&
        !vpen_should_escalate_pair_agent(VPEN_MODE_GATT_PROBE, true, false, false, false) &&
        vpen_should_fallback_uuid_scan(VPEN_MODE_GATT_PROBE, 0u, false, false, false) &&
        vpen_compute_exit_code(VPEN_MODE_GATT_PROBE, true, VPEN_RC_OK) == VPEN_RC_OK &&
        vpen_compute_exit_code(VPEN_MODE_GATT_PROBE, false, 0) == VPEN_RC_TIMEOUT) {
        pass++;
    }

    /* 15. Wave 3.12 extended GATT UUID classifier (2A4A/2A4B/2902) */
    if (vpen_classify_gatt_uuid_str("2A4A") == VPEN_GATT_CHAR_HID_INFO &&
        vpen_classify_gatt_uuid_str("2A4B") == VPEN_GATT_CHAR_REPORT_MAP &&
        vpen_classify_gatt_uuid_str("2902") == VPEN_GATT_DESC_CCCD &&
        vpen_classify_gatt_uuid_str("00002a4b-0000-1000-8000-00805f9b34fb") == VPEN_GATT_CHAR_REPORT_MAP) {
        pass++;
    }

    /* 16. Wave 3.13 --connect-paired mode guards (never initiates/escalates pairing) */
    if (!vpen_should_initiate_pairing(VPEN_MODE_CONNECT_PAIRED) &&
        !vpen_should_escalate_pair_agent(VPEN_MODE_CONNECT_PAIRED, true, false, false, false) &&
        vpen_should_fallback_uuid_scan(VPEN_MODE_CONNECT_PAIRED, 0u, false, false, false) &&
        vpen_compute_exit_code(VPEN_MODE_CONNECT_PAIRED, true, VPEN_RC_OK) == VPEN_RC_OK &&
        vpen_compute_exit_code(VPEN_MODE_CONNECT_PAIRED, false, 0) == VPEN_RC_TIMEOUT) {
        pass++;
    }

    /* 17. Wave 3.13 persistent-bond skip-pairing policy */
    if (vpen_should_skip_pairing_for_bonded(VPEN_MODE_CONNECT_PAIRED, false, false) &&
        vpen_should_skip_pairing_for_bonded(VPEN_MODE_GATT_PROBE, false, true) &&
        vpen_should_skip_pairing_for_bonded(VPEN_MODE_PAIR_AUTO, true, false) &&
        vpen_should_skip_pairing_for_bonded(VPEN_MODE_PAIR_MAC, true, false) &&
        !vpen_should_skip_pairing_for_bonded(VPEN_MODE_PAIR_AUTO, true, true) &&
        !vpen_should_skip_pairing_for_bonded(VPEN_MODE_PAIR_AUTO, false, false) &&
        !vpen_should_skip_pairing_for_bonded(VPEN_MODE_SCAN, false, false)) {
        pass++;
    }

    /* 18. Wave 3.13 Xiaomi P81C Focus Pen Pro GATT UUIDs (FE10/FE11/FE12 + DIS 2A26) */
    if (vpen_classify_service_uuid_str("0000fe10-aa6c-462a-964a-7f2ed5b3e512") == VPEN_CAND_MATCH_UUID_FE11 &&
        vpen_classify_gatt_uuid_str("0000fe12-aa6c-462a-964a-7f2ed5b3e512") == VPEN_GATT_CHAR_XIAOMI_NOTIFY &&
        vpen_classify_gatt_uuid_str("0000fe11-aa6c-462a-964a-7f2ed5b3e512") == VPEN_GATT_CHAR_XIAOMI_WRITE &&
        vpen_classify_gatt_uuid_str("2A26") == VPEN_GATT_CHAR_DIS_INFO &&
        vpen_classify_gatt_uuid_str("2A28") == VPEN_GATT_CHAR_DIS_INFO) {
        pass++;
    }

    /* 19. Wave 3.15 unlimited resident hold (--daemon / --hold 0) & finite clamp */
    if (vpen_is_infinite_hold(0, false) &&
        vpen_is_infinite_hold(10, true) &&
        !vpen_is_infinite_hold(10, false) &&
        vpen_normalize_hold_sec(0, true, VPEN_MODE_CONNECT_PAIRED, false) == VPEN_HOLD_INFINITE &&
        vpen_normalize_hold_sec(8, false, VPEN_MODE_CONNECT_PAIRED, true) == VPEN_HOLD_INFINITE &&
        vpen_normalize_hold_sec(0, false, VPEN_MODE_CONNECT_PAIRED, false) == 8 &&
        vpen_normalize_hold_sec(0, false, VPEN_MODE_PAIR_AUTO, false) == 6 &&
        vpen_normalize_hold_sec(3600, true, VPEN_MODE_CONNECT_PAIRED, false) == 3600 &&
        vpen_normalize_hold_sec(999999, true, VPEN_MODE_CONNECT_PAIRED, false) == VPEN_HOLD_MAX_FINITE_SEC) {
        pass++;
    }

    /* 20. Wave 3.15 auto-reconnect gate & bounded backoff curve */
    if (vpen_should_auto_reconnect(true, true, false, true) &&
        vpen_should_auto_reconnect(false, true, false, true) &&
        !vpen_should_auto_reconnect(false, false, false, true) &&
        !vpen_should_auto_reconnect(true, true, true, true) &&
        !vpen_should_auto_reconnect(true, true, false, false) &&
        vpen_reconnect_backoff_ms(0u) == 500u &&
        vpen_reconnect_backoff_ms(1u) == 1000u &&
        vpen_reconnect_backoff_ms(2u) == 2000u &&
        vpen_reconnect_backoff_ms(3u) == 3000u &&
        vpen_reconnect_backoff_ms(10u) == 5000u) {
        pass++;
    }

    /* 21. Wave 3.16 quiet 2A4D notification throttling (--daemon / --quiet) */
    if (vpen_should_log_gatt_val(false, VPEN_GATT_CHAR_HID_REPORT, 42u) &&
        vpen_should_log_gatt_val(true, VPEN_GATT_CHAR_BATTERY, 42u) &&
        vpen_should_log_gatt_val(true, VPEN_GATT_CHAR_PNP_ID, 42u) &&
        vpen_should_log_gatt_val(true, VPEN_GATT_CHAR_XIAOMI_NOTIFY, 42u) &&
        vpen_should_log_gatt_val(true, VPEN_GATT_CHAR_HID_REPORT, 1u) &&
        vpen_should_log_gatt_val(true, VPEN_GATT_CHAR_HID_REPORT, 3u) &&
        !vpen_should_log_gatt_val(true, VPEN_GATT_CHAR_HID_REPORT, 4u) &&
        !vpen_should_log_gatt_val(true, VPEN_GATT_CHAR_HID_REPORT, 499u) &&
        vpen_should_log_gatt_val(true, VPEN_GATT_CHAR_HID_REPORT, 500u) &&
        !vpen_should_log_gatt_val(true, VPEN_GATT_CHAR_HID_REPORT, 501u)) {
        pass++;
    }

    /* 22. Wave 3.17 popup subtitle formatter (Connected / Charging / Charged / unknown) */
    {
        char s1[48], s2[48], s3[48], s4[48];
        vpen_format_popup_subtitle(89, true, s1, sizeof(s1));
        vpen_format_popup_subtitle(89, false, s2, sizeof(s2));
        vpen_format_popup_subtitle(100, true, s3, sizeof(s3));
        vpen_format_popup_subtitle(-1, false, s4, sizeof(s4));
        if (vpen_str_ieq(s1, "89% \xC2\xB7 Charging") &&
            vpen_str_ieq(s2, "89% \xC2\xB7 Connected") &&
            vpen_str_ieq(s3, "100% \xC2\xB7 Charged") &&
            vpen_str_ieq(s4, "Connected")) {
            pass++;
        }
    }

    /* 23. Wave 3.17 SF Symbol battery icon selector */
    if (vpen_str_ieq(vpen_battery_sf_symbol(89, true), "battery.100.bolt") &&
        vpen_str_ieq(vpen_battery_sf_symbol(100, false), "battery.100") &&
        vpen_str_ieq(vpen_battery_sf_symbol(75, false), "battery.75") &&
        vpen_str_ieq(vpen_battery_sf_symbol(50, false), "battery.50") &&
        vpen_str_ieq(vpen_battery_sf_symbol(20, false), "battery.25") &&
        vpen_str_ieq(vpen_battery_sf_symbol(5, false), "battery.0")) {
        pass++;
    }

    /* 24. Wave 3.17 popup edge detector, battery refinement, and 3s debounce */
    {
        VPenPopupTracker tr;
        vpen_popup_tracker_init(&tr);
        uint32_t r1 = vpen_popup_tracker_update(&tr, true, false, false, -1, 1000ULL);
        uint32_t r2 = vpen_popup_tracker_update(&tr, true, false, false, 89, 1200ULL);
        uint32_t r3 = vpen_popup_tracker_update(&tr, true, false, false, 89, 1500ULL);
        uint32_t r4 = vpen_popup_tracker_update(&tr, true, true, true, 89, 2000ULL); /* inside 3s cooldown */
        uint32_t r5 = vpen_popup_tracker_update(&tr, true, false, false, 89, 5000ULL);
        uint32_t r6 = vpen_popup_tracker_update(&tr, true, true, true, 89, 6000ULL); /* past 3s cooldown */
        if (r1 == VPEN_POPUP_TRIGGER_CONN &&
            r2 == VPEN_POPUP_TRIGGER_BAT &&
            r3 == VPEN_POPUP_TRIGGER_NONE &&
            r4 == VPEN_POPUP_TRIGGER_NONE &&
            r5 == VPEN_POPUP_TRIGGER_NONE &&
            r6 == VPEN_POPUP_TRIGGER_CHG) {
            pass++;
        }
    }

    /* 25. Wave 3.17 screenshot dimension & 64B stride calculator */
    {
        uint32_t w = 0u, h = 0u, bpr = 0u;
        bool ok1 = vpen_calc_screenshot_dims(3200u, 2136u, 0u, &w, &h, &bpr);
        uint32_t w2 = 0u, h2 = 0u, bpr2 = 0u;
        bool ok2 = vpen_calc_screenshot_dims(3200u, 2136u, 1600u, &w2, &h2, &bpr2);
        bool bad = vpen_calc_screenshot_dims(0u, 100u, 0u, &w, &h, &bpr);
        if (ok1 && w == 3200u && h == 2136u && bpr == 12800u &&
            ok2 && w2 == 1600u && h2 == 1068u && bpr2 == 6400u && !bad) {
            pass++;
        }
    }

    /* 26. Wave 3.18 dual compatibility: BannerKit whitelist + bluetoothd daemon-class */
    if (vpen_is_daemon_signing_id(VPEN_BANNERKIT_AUTH_BUNDLE_ID) &&
        vpen_is_bannerkit_authorized_id(VPEN_BANNERKIT_AUTH_BUNDLE_ID) &&
        !vpen_is_bannerkit_authorized_id("violin-pen-pair") &&
        !vpen_is_bannerkit_authorized_id("com.apple.violin.stylus") &&
        !vpen_is_daemon_signing_id("org.example.non-daemon-app")) {
        pass++;
    }

    if (passed_out) *passed_out = pass;
    return (pass == 26u) ? 0 : -1;
}

#ifdef __cplusplus
}
#endif

#endif /* VIOLIN_PEN_PAIR_CORE_H */
