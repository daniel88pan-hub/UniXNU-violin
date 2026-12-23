// SPDX-License-Identifier: BSD-2-Clause-Patent
/*
 * violin_pen_pair.m — Wave 3.18 (v9.1) Multi-Backend Programmatic BLE Stylus Pairing,
 * Resident Persistent-Bond GATT/HOGP Auto-Reconnect Daemon, Native iPadOS 27
 * BannerKit Pencil Connection/Charging Pill, IOPowerSources Accessory Battery
 * Publisher & Dual-Engine Screen Capture CLI for Xiaomi Pad 7S Pro
 * (violin / O81A, iPadOS 27.0.1 24A446).
 */

#import <CoreBluetooth/CoreBluetooth.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceRef.h>
#import <ImageIO/ImageIO.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

#include "ViolinPenPairCore.h"

/* ---------- Helpers ---------- */

static double monotonicSec(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static NSString *cbDynamicConst(const char *symName)
{
    void *p = dlsym(RTLD_DEFAULT, symName);
    if (!p) return nil;
    NSString * __unsafe_unretained *sp = (NSString * __unsafe_unretained *)p;
    return (*sp != nil) ? *sp : nil;
}

static void formatHexShort(const uint8_t *data, size_t len, char *out, size_t outCap)
{
    static const char kHex[] = "0123456789abcdef";
    if (!out || outCap == 0u) return;
    if (!data || len == 0u) {
        snprintf(out, outCap, "-");
        return;
    }
    size_t maxBytes = (outCap > 4u) ? ((outCap - 4u) / 2u) : 0u;
    size_t n = (len < maxBytes) ? len : maxBytes;
    size_t pos = 0u;
    for (size_t i = 0u; i < n; ++i) {
        out[pos++] = kHex[(data[i] >> 4u) & 0xFu];
        out[pos++] = kHex[data[i] & 0xFu];
    }
    if (len > n && pos + 3u < outCap) {
        out[pos++] = '.';
        out[pos++] = '.';
    }
    out[pos] = '\0';
}

/* ---------- Runtime MobileGestalt & sysctl Diagnostics ---------- */

static int probeMobileGestaltBool(const char *key)
{
    void *h = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY);
    if (!h) return -1;
    typedef Boolean (*mg_bool_fn)(CFStringRef);
    mg_bool_fn fn = (mg_bool_fn)dlsym(h, "MGGetBoolAnswer");
    if (!fn) return -2;
    CFStringRef cf = CFStringCreateWithCString(kCFAllocatorDefault, key, kCFStringEncodingUTF8);
    if (!cf) return -3;
    Boolean v = fn(cf);
    CFRelease(cf);
    return v ? 1 : 0;
}

static int probeHvVmmPresent(void)
{
    int v = -1;
    size_t sz = sizeof(v);
    if (sysctlbyname("kern.hv_vmm_present", &v, &sz, NULL, 0) != 0) {
        return -1;
    }
    return v;
}

/* ---------- MobileBluetooth.framework Dynamic Loader (dlopen, 0 static links) ---------- */

typedef void *BTSessionImpl;
typedef void *BTLocalDeviceImpl;
typedef void *BTDeviceImpl;
typedef void *BTDiscoveryAgentImpl;

typedef void (*BTSessionEventCb)(BTSessionImpl session, int event, int result, void *ctx);
typedef struct { BTSessionEventCb sessionEvent; } BTSessionCallbacks;

typedef void (*BTDiscoveryStatusCb)(BTDiscoveryAgentImpl agent, int status, int result, void *ctx);
typedef void (*BTDiscoveryDeviceCb)(BTDiscoveryAgentImpl agent, int event, BTDeviceImpl dev, uint32_t attrs, void *ctx);
typedef struct {
    BTDiscoveryStatusCb statusEvent;
    BTDiscoveryDeviceCb deviceEvent;
} BTDiscoveryAgentCallbacks;

typedef int (*fn_BTSessionAttachWithQueue)(const char *, const BTSessionCallbacks *, void *, dispatch_queue_t);
typedef int (*fn_BTSessionDetachWithQueue)(BTSessionImpl *);
typedef int (*fn_BTLocalDeviceGetDefault)(BTSessionImpl, BTLocalDeviceImpl *);
typedef int (*fn_BTLocalDeviceGetModulePower)(BTLocalDeviceImpl, int, int *);
typedef int (*fn_BTLocalDeviceSetModulePower)(BTLocalDeviceImpl, int, int);
typedef int (*fn_BTLocalDeviceGetAddressString)(BTLocalDeviceImpl, char *, size_t);
typedef int (*fn_BTLocalDeviceGetPairedDevices)(BTLocalDeviceImpl, BTDeviceImpl *, size_t *, size_t);
typedef int (*fn_BTDeviceGetAddressString)(BTDeviceImpl, char *, size_t);
typedef int (*fn_BTDeviceGetName)(BTDeviceImpl, char *, size_t);
typedef int (*fn_BTDeviceGetPairingStatus)(BTDeviceImpl, int *);
typedef int (*fn_BTDeviceAddressFromString)(const char *, uint8_t[6]);
typedef int (*fn_BTDeviceFromAddress)(BTSessionImpl, const uint8_t[6], BTDeviceImpl *);
typedef int (*fn_BTDeviceConnect)(BTDeviceImpl);
typedef int (*fn_BTDeviceConnectServices)(BTDeviceImpl, uint32_t);
typedef int (*fn_BTDiscoveryAgentCreate)(BTSessionImpl, const BTDiscoveryAgentCallbacks *, void *, BTDiscoveryAgentImpl *);
typedef int (*fn_BTDiscoveryAgentStartScan)(BTDiscoveryAgentImpl, int, uint32_t);
typedef int (*fn_BTDiscoveryAgentStopScan)(BTDiscoveryAgentImpl);
typedef int (*fn_BTDiscoveryAgentDestroy)(BTDiscoveryAgentImpl *);

typedef struct {
    void *handle;
    fn_BTSessionAttachWithQueue      attach;
    fn_BTSessionDetachWithQueue      detach;
    fn_BTLocalDeviceGetDefault       getDefault;
    fn_BTLocalDeviceGetModulePower   getModPower;
    fn_BTLocalDeviceSetModulePower   setModPower;
    fn_BTLocalDeviceGetAddressString getLocalAddr;
    fn_BTLocalDeviceGetPairedDevices getPaired;
    fn_BTDeviceGetAddressString      devAddr;
    fn_BTDeviceGetName               devName;
    fn_BTDeviceGetPairingStatus      devPairStat;
    fn_BTDeviceAddressFromString     addrFromStr;
    fn_BTDeviceFromAddress           devFromAddr;
    fn_BTDeviceConnect               devConnect;
    fn_BTDeviceConnectServices       devConnectSvcs;
    fn_BTDiscoveryAgentCreate        discCreate;
    fn_BTDiscoveryAgentStartScan     discStart;
    fn_BTDiscoveryAgentStopScan      discStop;
    fn_BTDiscoveryAgentDestroy       discDestroy;
    void                            *pairCreate;
} MobileBtApi;

static BOOL loadMobileBtApi(MobileBtApi *api)
{
    memset(api, 0, sizeof(*api));
    api->handle = dlopen("/System/Library/PrivateFrameworks/MobileBluetooth.framework/MobileBluetooth", RTLD_LAZY);
    if (!api->handle) return NO;
    api->attach        = (fn_BTSessionAttachWithQueue)dlsym(api->handle, "BTSessionAttachWithQueue");
    api->detach        = (fn_BTSessionDetachWithQueue)dlsym(api->handle, "BTSessionDetachWithQueue");
    api->getDefault    = (fn_BTLocalDeviceGetDefault)dlsym(api->handle, "BTLocalDeviceGetDefault");
    api->getModPower   = (fn_BTLocalDeviceGetModulePower)dlsym(api->handle, "BTLocalDeviceGetModulePower");
    api->setModPower   = (fn_BTLocalDeviceSetModulePower)dlsym(api->handle, "BTLocalDeviceSetModulePower");
    api->getLocalAddr  = (fn_BTLocalDeviceGetAddressString)dlsym(api->handle, "BTLocalDeviceGetAddressString");
    api->getPaired     = (fn_BTLocalDeviceGetPairedDevices)dlsym(api->handle, "BTLocalDeviceGetPairedDevices");
    api->devAddr       = (fn_BTDeviceGetAddressString)dlsym(api->handle, "BTDeviceGetAddressString");
    api->devName       = (fn_BTDeviceGetName)dlsym(api->handle, "BTDeviceGetName");
    api->devPairStat   = (fn_BTDeviceGetPairingStatus)dlsym(api->handle, "BTDeviceGetPairingStatus");
    api->addrFromStr   = (fn_BTDeviceAddressFromString)dlsym(api->handle, "BTDeviceAddressFromString");
    api->devFromAddr   = (fn_BTDeviceFromAddress)dlsym(api->handle, "BTDeviceFromAddress");
    api->devConnect    = (fn_BTDeviceConnect)dlsym(api->handle, "BTDeviceConnect");
    api->devConnectSvcs = (fn_BTDeviceConnectServices)dlsym(api->handle, "BTDeviceConnectServices");
    api->discCreate    = (fn_BTDiscoveryAgentCreate)dlsym(api->handle, "BTDiscoveryAgentCreate");
    api->discStart     = (fn_BTDiscoveryAgentStartScan)dlsym(api->handle, "BTDiscoveryAgentStartScan");
    api->discStop      = (fn_BTDiscoveryAgentStopScan)dlsym(api->handle, "BTDiscoveryAgentStopScan");
    api->discDestroy   = (fn_BTDiscoveryAgentDestroy)dlsym(api->handle, "BTDiscoveryAgentDestroy");
    api->pairCreate    = dlsym(api->handle, "BTPairingAgentCreate");
    return (api->attach != NULL && api->getDefault != NULL);
}

typedef struct {
    MobileBtApi        *api;
    BTSessionImpl       session;
    BTLocalDeviceImpl   localDev;
    int                 attachResult;
    BOOL                attached;
    BOOL                wantScan;
    BOOL                wantPairAuto;
    BOOL                hasTargetMac;
    uint8_t             targetMac[6];
    BOOL                matchedAndConnecting;
    int                 connectRc;
    uint32_t            discoveredCount;
    dispatch_semaphore_t sem;
} MbSessionCtx;

static void mbSessionEventCb(BTSessionImpl session, int event, int result, void *ctx)
{
    MbSessionCtx *c = (MbSessionCtx *)ctx;
    if (!c) return;
    if (event == 0) {
        c->session = session;
        c->attachResult = result;
        c->attached = (result == 0 && session != NULL);
        if (c->sem) dispatch_semaphore_signal(c->sem);
    }
}

static void mbDiscStatusCb(BTDiscoveryAgentImpl agent, int status, int result, void *ctx)
{
    (void)agent; (void)ctx;
    printf("[mb] discovery status=%d result=%d\n", status, result);
    fflush(stdout);
}

static void mbDiscDeviceCb(BTDiscoveryAgentImpl agent, int event, BTDeviceImpl dev, uint32_t attrs, void *ctx)
{
    (void)agent; (void)attrs;
    MbSessionCtx *c = (MbSessionCtx *)ctx;
    if (!c || !c->api || !dev) return;
    c->discoveredCount++;
    char addr[64] = {0};
    char name[128] = {0};
    if (c->api->devAddr) (void)c->api->devAddr(dev, addr, sizeof(addr));
    if (c->api->devName) (void)c->api->devName(dev, name, sizeof(name));
    uint8_t mac[6];
    BOOL hasMac = vpen_parse_mac_str(addr, mac);
    uint32_t flags = vpen_classify_adv(name[0] ? name : NULL, false, false, NULL, 0u,
                                       hasMac ? mac : NULL, c->hasTargetMac ? c->targetMac : NULL);
    BOOL isCand = vpen_is_auto_pair_candidate(flags);
    printf("[mb.scan] #%u ev=%d addr=%s name=\"%s\" cand=%d flags=0x%x\n",
           c->discoveredCount, event, addr[0] ? addr : "unknown",
           name[0] ? name : "(unnamed)", isCand ? 1 : 0, flags);
    fflush(stdout);
    if (!c->matchedAndConnecting &&
        ((c->hasTargetMac && (flags & VPEN_CAND_MATCH_EXACT_MAC)) ||
         (c->wantPairAuto && isCand))) {
        c->matchedAndConnecting = YES;
        int rc = c->api->devConnectSvcs ? c->api->devConnectSvcs(dev, 0xFFFFFFFFu)
                                        : (c->api->devConnect ? c->api->devConnect(dev) : -1);
        c->connectRc = rc;
        printf("[mb.pair] matched addr=%s connect rc=%d\n", addr, rc);
        fflush(stdout);
    }
}

static BOOL mbAttach(MobileBtApi *api, MbSessionCtx *ctx, dispatch_queue_t q, double timeoutSec)
{
    MbSessionCtx empty = {0};
    *ctx = empty;
    ctx->api = api;
    ctx->attachResult = -1;
    ctx->connectRc = -1;
    ctx->sem = dispatch_semaphore_create(0);
    BTSessionCallbacks cbs = { mbSessionEventCb };
    int rc = api->attach("violin-pen-pair", &cbs, ctx, q);
    if (rc != 0) {
        printf("[mb] BTSessionAttachWithQueue rc=%d\n", rc);
        return NO;
    }
    dispatch_time_t dt = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeoutSec * (double)NSEC_PER_SEC));
    if (dispatch_semaphore_wait(ctx->sem, dt) != 0 || !ctx->attached) {
        printf("[mb] BTSession attach timeout/fail (attached=%d res=%d)\n", ctx->attached ? 1 : 0, ctx->attachResult);
        return NO;
    }
    if (api->getDefault(ctx->session, &ctx->localDev) != 0 || !ctx->localDev) {
        printf("[mb] BTLocalDeviceGetDefault failed\n");
        return NO;
    }
    return YES;
}

static void mbEnsurePoweredOn(MobileBtApi *api, BTLocalDeviceImpl localDev)
{
    int modBr = 0, modLe = 0;
    int rcBr = api->getModPower ? api->getModPower(localDev, 1, &modBr) : -1;
    int rcLe = api->getModPower ? api->getModPower(localDev, 2, &modLe) : -1;
    printf("[mb] power before: br=0x%x(rc=%d) le=0x%x(rc=%d)\n",
           (unsigned)modBr, rcBr, (unsigned)modLe, rcLe);
    BOOL needWait = NO;
    if (api->setModPower && rcBr == 0 && modBr != -1) {
        printf("[mb] setModPower(1,-1)=%d\n", api->setModPower(localDev, 1, -1));
        needWait = YES;
    }
    if (api->setModPower && rcLe == 0 && modLe != -1) {
        printf("[mb] setModPower(2,-1)=%d\n", api->setModPower(localDev, 2, -1));
        needWait = YES;
    }
    if (needWait) {
        usleep(400000);
        if (api->getModPower) {
            rcBr = api->getModPower(localDev, 1, &modBr);
            rcLe = api->getModPower(localDev, 2, &modLe);
        }
        printf("[mb] power after : br=0x%x(rc=%d) le=0x%x(rc=%d)\n",
               (unsigned)modBr, rcBr, (unsigned)modLe, rcLe);
    }
    fflush(stdout);
}

static MbSessionCtx gMbActionCtx;

static int runMobileBtAction(int mode, const uint8_t *targetMac, int timeoutSec)
{
    MobileBtApi api;
    if (!loadMobileBtApi(&api)) {
        printf("[mb] MobileBluetooth.framework unavailable\n");
        return VPEN_RC_UNAVAILABLE;
    }
    dispatch_queue_t q = dispatch_queue_create("violin-pen-pair-mb", DISPATCH_QUEUE_SERIAL);
    MbSessionCtx *ctx = &gMbActionCtx;
    if (!mbAttach(&api, ctx, q, 5.0)) return VPEN_RC_UNAVAILABLE;

    char localAddr[64] = {0};
    if (api.getLocalAddr) (void)api.getLocalAddr(ctx->localDev, localAddr, sizeof(localAddr));
    printf("[mb] session attached local_bd=%s\n", localAddr[0] ? localAddr : "unknown");
    mbEnsurePoweredOn(&api, ctx->localDev);

    int rc = VPEN_RC_OK;
    if (mode == VPEN_MODE_POWER_ON) {
        rc = VPEN_RC_OK;
    } else if (mode == VPEN_MODE_LIST_PAIRED) {
        BTDeviceImpl devs[32];
        size_t count = 0;
        memset(devs, 0, sizeof(devs));
        int grc = api.getPaired ? api.getPaired(ctx->localDev, devs, &count, 32u) : -1;
        printf("[mb] paired count=%zu (rc=%d)\n", count, grc);
        for (size_t i = 0; i < count && i < 32u; ++i) {
            char a[64] = {0}, n[128] = {0};
            int ps = -1;
            if (api.devAddr) (void)api.devAddr(devs[i], a, sizeof(a));
            if (api.devName) (void)api.devName(devs[i], n, sizeof(n));
            if (api.devPairStat) (void)api.devPairStat(devs[i], &ps);
            printf("  [%zu] addr=%s name=\"%s\" paired=%d\n", i, a, n, ps);
        }
        fflush(stdout);
        rc = (grc == 0) ? VPEN_RC_OK : VPEN_RC_UNAVAILABLE;
    } else {
        if (mode == VPEN_MODE_PAIR_MAC && targetMac != NULL) {
            char macStr[18];
            vpen_format_mac(targetMac, macStr);
            uint8_t btAddr[6] = {0};
            if (api.addrFromStr && api.devFromAddr && api.addrFromStr(macStr, btAddr) == 0) {
                BTDeviceImpl dev = NULL;
                int drc = api.devFromAddr(ctx->session, btAddr, &dev);
                printf("[mb.pair-mac] BTDeviceFromAddress(%s) rc=%d dev=%p\n", macStr, drc, dev);
                if (drc == 0 && dev != NULL) {
                    int crc = api.devConnectSvcs ? api.devConnectSvcs(dev, 0xFFFFFFFFu)
                                                 : (api.devConnect ? api.devConnect(dev) : -1);
                    printf("[mb.pair-mac] direct connect rc=%d\n", crc);
                    fflush(stdout);
                }
            }
            ctx->hasTargetMac = YES;
            memcpy(ctx->targetMac, targetMac, 6u);
        } else {
            ctx->wantScan = YES;
            ctx->wantPairAuto = (mode == VPEN_MODE_PAIR_AUTO);
        }
        if (api.discCreate && api.discStart) {
            BTDiscoveryAgentImpl agent = NULL;
            BTDiscoveryAgentCallbacks dcbs = { mbDiscStatusCb, mbDiscDeviceCb };
            if (api.discCreate(ctx->session, &dcbs, ctx, &agent) == 0 && agent) {
                int src = api.discStart(agent, 0, 0xFFFFFFFFu);
                printf("[mb] discovery scan started (rc=%d, %ds)...\n", src, timeoutSec);
                fflush(stdout);
                for (int s = 0; s < timeoutSec * 10; ++s) {
                    usleep(100000);
                    if (ctx->matchedAndConnecting && s >= 30) break;
                }
                if (api.discStop) (void)api.discStop(agent);
                if (api.discDestroy) (void)api.discDestroy(&agent);
            }
        }
        rc = (mode == VPEN_MODE_SCAN) ? VPEN_RC_OK
                                      : ((ctx->matchedAndConnecting && ctx->connectRc == 0) ? VPEN_RC_OK : VPEN_RC_TIMEOUT);
        printf("[mb] finished discovered=%u matched=%d rc=%d\n",
               ctx->discoveredCount, ctx->matchedAndConnecting ? 1 : 0, rc);
        fflush(stdout);
    }

    if (api.detach && ctx->session) (void)api.detach(&ctx->session);
    return rc;
}

/* ---------- CoreBluetooth Private Selector Shims (100% Runtime Reflection) ---------- */

static id getPairingAgent(CBCentralManager *cm)
{
    SEL s = NSSelectorFromString(@"sharedPairingAgent");
    if (!cm || ![cm respondsToSelector:s]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cm, s);
}

static void setPairingAgentDelegate(id agent, id delegate)
{
    SEL s = NSSelectorFromString(@"setDelegate:");
    if (agent && [agent respondsToSelector:s]) {
        ((void (*)(id, SEL, id))objc_msgSend)(agent, s, delegate);
    }
}

static BOOL pairingAgentIsPaired(id agent, CBPeripheral *p)
{
    SEL s = NSSelectorFromString(@"isPeerPaired:");
    if (!agent || !p || ![agent respondsToSelector:s]) return NO;
    return ((BOOL (*)(id, SEL, id))objc_msgSend)(agent, s, p);
}

static void pairingAgentUnpairPeer(id agent, CBPeripheral *p)
{
    SEL s = NSSelectorFromString(@"unpairPeer:");
    if (agent && p && [agent respondsToSelector:s]) {
        ((void (*)(id, SEL, id))objc_msgSend)(agent, s, p);
    }
}

static void pairingAgentUpdateRegistration(id agent)
{
    SEL s = NSSelectorFromString(@"updateRegistration");
    if (agent && [agent respondsToSelector:s]) {
        ((void (*)(id, SEL))objc_msgSend)(agent, s);
    }
}

static void pairingAgentPairPeer(id agent, CBPeripheral *p, BOOL useMitm)
{
    if (!agent || !p) return;
    SEL sOpt = NSSelectorFromString(@"pairPeer:options:");
    uint32_t pol = vpen_build_pair_policy(useMitm ? true : false, true, true);
    NSString *kMitm = cbDynamicConst("CBPairingOptionsUseMITMAuthentication");
    NSString *kIrk  = cbDynamicConst("CBPairingOptionsDistributeIRK");
    NSString *kCtkd = cbDynamicConst("CBMsgArgPairingOptionsDisableCTKD");
    if ([agent respondsToSelector:sOpt] && (kMitm != nil || kIrk != nil || kCtkd != nil)) {
        NSMutableDictionary *opts = [NSMutableDictionary dictionary];
        if (kMitm) opts[kMitm] = (pol & VPEN_PAIR_OPT_USE_MITM) ? @YES : @NO;
        if (kIrk)  opts[kIrk]  = (pol & VPEN_PAIR_OPT_DIST_IRK) ? @YES : @NO;
        if (kCtkd) opts[kCtkd] = (pol & VPEN_PAIR_OPT_DISABLE_CTKD) ? @YES : @NO;
        printf("[cb.pair] invoking sharedPairingAgent pairPeer:options:{UseMITM=%d(key=%d) DistributeIRK=1(key=%d) DisableCTKD=1(key=%d)}\n",
               useMitm ? 1 : 0, kMitm ? 1 : 0, kIrk ? 1 : 0, kCtkd ? 1 : 0);
        fflush(stdout);
        ((void (*)(id, SEL, id, id))objc_msgSend)(agent, sOpt, p, [opts copy]);
        return;
    }
    SEL s = NSSelectorFromString(@"pairPeer:");
    if ([agent respondsToSelector:s]) {
        printf("[cb.pair] invoking sharedPairingAgent pairPeer:\n");
        fflush(stdout);
        ((void (*)(id, SEL, id))objc_msgSend)(agent, s, p);
    }
}

static void pairingAgentRespond(id agent, id peer, NSInteger type, BOOL accept, NSNumber *passkey)
{
    SEL s = NSSelectorFromString(@"respondToPairingRequest:type:accept:data:");
    if (!agent || !peer || ![agent respondsToSelector:s]) return;
    NSDictionary *data = nil;
    if (vpen_pairing_response_needs_passkey((int)type) && passkey != nil) {
        NSString *kPass = cbDynamicConst("CBPairingAgentPairingDataPasskeyKey");
        if (kPass) {
            data = @{ kPass: passkey };
        }
    }
    ((void (*)(id, SEL, id, NSInteger, BOOL, id))objc_msgSend)(agent, s, peer, type, accept, data);
}

static NSArray *pairingAgentRetrievePaired(id agent)
{
    SEL s = NSSelectorFromString(@"retrievePairedPeripherals");
    if (!agent || ![agent respondsToSelector:s]) return nil;
    id r = ((id (*)(id, SEL))objc_msgSend)(agent, s);
    return [r isKindOfClass:[NSArray class]] ? (NSArray *)r : nil;
}

static CBPeripheral *centralRetrievePeripheralWithAddress(CBCentralManager *cm, const char *macStr)
{
    if (!cm || !macStr || !macStr[0]) return nil;
    SEL s = NSSelectorFromString(@"retrievePeripheralWithAddress:");
    if (![cm respondsToSelector:s]) return nil;
    NSString *addr = [NSString stringWithUTF8String:macStr];
    id r = ((id (*)(id, SEL, id))objc_msgSend)(cm, s, addr);
    return [r isKindOfClass:[CBPeripheral class]] ? (CBPeripheral *)r : nil;
}

static BOOL extractMacFromObj(id val, uint8_t out[6])
{
    if (!val) return NO;
    if ([val isKindOfClass:[NSData class]]) {
        NSData *d = (NSData *)val;
        return vpen_parse_adv_mac_bytes((const uint8_t *)d.bytes, d.length, out) ? YES : NO;
    }
    if ([val isKindOfClass:[NSString class]]) {
        return vpen_parse_mac_str([(NSString *)val UTF8String], out) ? YES : NO;
    }
    return NO;
}

static BOOL extractPeripheralMac(CBCentralManager *cm,
                                 CBPeripheral *p,
                                 NSDictionary<NSString *, id> *adv,
                                 uint8_t out[6])
{
    SEL s = NSSelectorFromString(@"retrieveAddressForPeripheral:");
    if (cm && p && [cm respondsToSelector:s]) {
        id val = ((id (*)(id, SEL, id))objc_msgSend)(cm, s, p);
        if (extractMacFromObj(val, out)) return YES;
    }
    if (adv) {
        NSString *kAddr = cbDynamicConst("CBAdvertisementDataDeviceAddress");
        if (kAddr && extractMacFromObj(adv[kAddr], out)) return YES;
        NSString *kLeAddr = cbDynamicConst("CBAdvertisementDataLeBluetoothDeviceAddressKey");
        if (kLeAddr && extractMacFromObj(adv[kLeAddr], out)) return YES;
    }
    return NO;
}

static void probeBluetoothManagerObjc(void)
{
    void *h = dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
    Class cls = NSClassFromString(@"BluetoothManager");
    printf("  BluetoothManager (dlopen)             : %s (class=%s)\n", h ? "OK" : "MISSING", cls ? "OK" : "MISSING");
    if (!cls) return;
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (![cls respondsToSelector:sharedSel]) return;
    id mgr = ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    if (!mgr) return;
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
    SEL availSel = NSSelectorFromString(@"available");
    SEL enSel    = NSSelectorFromString(@"enabled");
    SEL pwrSel   = NSSelectorFromString(@"powered");
    SEL pairSel  = NSSelectorFromString(@"pairedDevices");
    BOOL avail = [mgr respondsToSelector:availSel] ? ((BOOL (*)(id, SEL))objc_msgSend)(mgr, availSel) : NO;
    BOOL en    = [mgr respondsToSelector:enSel]    ? ((BOOL (*)(id, SEL))objc_msgSend)(mgr, enSel)    : NO;
    BOOL pwr   = [mgr respondsToSelector:pwrSel]   ? ((BOOL (*)(id, SEL))objc_msgSend)(mgr, pwrSel)   : NO;
    NSArray *paired = [mgr respondsToSelector:pairSel] ? ((id (*)(id, SEL))objc_msgSend)(mgr, pairSel) : nil;
    printf("  BluetoothManager live                 : avail=%d enabled=%d powered=%d paired=%lu\n",
           avail ? 1 : 0, en ? 1 : 0, pwr ? 1 : 0, (unsigned long)(paired ? paired.count : 0));
}

static void tryBluetoothManagerConnect(const char *macStr)
{
    if (!macStr || !macStr[0]) return;
    void *h = dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
    if (!h) return;
    Class cls = NSClassFromString(@"BluetoothManager");
    if (!cls) return;
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (![cls respondsToSelector:sharedSel]) return;
    id mgr = ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    if (!mgr) return;
    SEL pairedSel = NSSelectorFromString(@"pairedDevices");
    SEL addrSel   = NSSelectorFromString(@"address");
    SEL connSel   = NSSelectorFromString(@"connectDevice:");
    if (![mgr respondsToSelector:pairedSel] || ![mgr respondsToSelector:connSel]) return;
    NSArray *devs = ((id (*)(id, SEL))objc_msgSend)(mgr, pairedSel);
    NSString *want = [[NSString stringWithUTF8String:macStr] lowercaseString];
    for (id d in devs) {
        if ([d respondsToSelector:addrSel]) {
            NSString *a = ((id (*)(id, SEL))objc_msgSend)(d, addrSel);
            if (a && [[a lowercaseString] isEqualToString:want]) {
                printf("[btmgr] triggering connectDevice: for %s\n", macStr);
                ((void (*)(id, SEL, id))objc_msgSend)(mgr, connSel, d);
                return;
            }
        }
    }
}

/* ---------- Wave 3.17: IOKit IORegistry + IOPowerSources + BannerKit Pill + Screenshot ---------- */

typedef uint32_t violin_io_object_t;
typedef violin_io_object_t violin_io_service_t;
typedef violin_io_object_t violin_io_registry_entry_t;

typedef CFMutableDictionaryRef (*fn_IOServiceMatching)(const char *name);
typedef violin_io_service_t (*fn_IOServiceGetMatchingService)(mach_port_t mainPort, CFDictionaryRef matching);
typedef CFTypeRef (*fn_IORegistryEntryCreateCFProperty)(violin_io_registry_entry_t entry, CFStringRef key, CFAllocatorRef alloc, uint32_t options);
typedef kern_return_t (*fn_IOObjectRelease)(violin_io_object_t obj);
typedef kern_return_t (*fn_IOPSCreatePowerSource)(CFTypeRef *outPS);
typedef kern_return_t (*fn_IOPSSetPowerSourceDetails)(CFTypeRef ps, CFDictionaryRef details);
typedef kern_return_t (*fn_IOPSReleasePowerSource)(CFTypeRef ps);

typedef struct {
    void *handle;
    fn_IOServiceMatching               matching;
    fn_IOServiceGetMatchingService     getMatching;
    fn_IORegistryEntryCreateCFProperty copyProp;
    fn_IOObjectRelease                 releaseObj;
    fn_IOPSCreatePowerSource           psCreate;
    fn_IOPSSetPowerSourceDetails       psSetDetails;
    fn_IOPSReleasePowerSource          psRelease;
} ViolinIOKitApi;

static ViolinIOKitApi *getIOKitApi(void)
{
    static ViolinIOKitApi api;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        memset(&api, 0, sizeof(api));
        api.handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        void *h = api.handle ? api.handle : RTLD_DEFAULT;
        api.matching     = (fn_IOServiceMatching)dlsym(h, "IOServiceMatching");
        api.getMatching  = (fn_IOServiceGetMatchingService)dlsym(h, "IOServiceGetMatchingService");
        api.copyProp     = (fn_IORegistryEntryCreateCFProperty)dlsym(h, "IORegistryEntryCreateCFProperty");
        api.releaseObj   = (fn_IOObjectRelease)dlsym(h, "IOObjectRelease");
        api.psCreate     = (fn_IOPSCreatePowerSource)dlsym(h, "IOPSCreatePowerSource");
        api.psSetDetails = (fn_IOPSSetPowerSourceDetails)dlsym(h, "IOPSSetPowerSourceDetails");
        api.psRelease    = (fn_IOPSReleasePowerSource)dlsym(h, "IOPSReleasePowerSource");
    });
    return &api;
}

typedef struct {
    BOOL found;
    BOOL stylusConnected;
    BOOL dockAttached;
    BOOL dockCharging;
    int  batteryPercent;
    int  dockBatteryPercent;
    char dockMac[20];
} KernelStylusTelemetry;

static int readIoPropInt(ViolinIOKitApi *io, violin_io_service_t svc, CFStringRef key, int fallback)
{
    if (!io || !io->copyProp || !svc) return fallback;
    CFTypeRef v = io->copyProp(svc, key, kCFAllocatorDefault, 0);
    if (!v) return fallback;
    int res = fallback;
    if (CFGetTypeID(v) == CFNumberGetTypeID()) {
        int tmp = fallback;
        if (CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &tmp)) res = tmp;
    } else if (CFGetTypeID(v) == CFBooleanGetTypeID()) {
        res = CFBooleanGetValue((CFBooleanRef)v) ? 1 : 0;
    }
    CFRelease(v);
    return res;
}

static void readIoPropCStr(ViolinIOKitApi *io, violin_io_service_t svc, CFStringRef key, char *out, size_t cap)
{
    if (!out || cap == 0u) return;
    out[0] = '\0';
    if (!io || !io->copyProp || !svc) return;
    CFTypeRef v = io->copyProp(svc, key, kCFAllocatorDefault, 0);
    if (!v) return;
    if (CFGetTypeID(v) == CFStringGetTypeID()) {
        (void)CFStringGetCString((CFStringRef)v, out, (CFIndex)cap, kCFStringEncodingUTF8);
    }
    CFRelease(v);
}

static void readKernelStylusTelemetry(KernelStylusTelemetry *out)
{
    if (!out) return;
    memset(out, 0, sizeof(*out));
    out->batteryPercent = -1;
    out->dockBatteryPercent = -1;
    ViolinIOKitApi *io = getIOKitApi();
    if (!io->matching || !io->getMatching || !io->copyProp || !io->releaseObj) return;
    CFMutableDictionaryRef match = io->matching("ViolinStylusHid");
    if (!match) return;
    violin_io_service_t svc = io->getMatching(0, match);
    if (!svc) return;
    out->found = YES;
    out->stylusConnected = (readIoPropInt(io, svc, CFSTR("StylusConnected"), 0) != 0);
    out->dockAttached    = (readIoPropInt(io, svc, CFSTR("DockAttached"), 0) != 0);
    out->dockCharging    = (readIoPropInt(io, svc, CFSTR("DockCharging"), 0) != 0);
    int bp = readIoPropInt(io, svc, CFSTR("BatteryPercent"), -1);
    int db = readIoPropInt(io, svc, CFSTR("DockBatteryPercent"), -1);
    out->batteryPercent     = (bp >= 0 && bp <= 100) ? bp : -1;
    out->dockBatteryPercent = (db >= 0 && db <= 100) ? db : -1;
    readIoPropCStr(io, svc, CFSTR("DockPenMAC"), out->dockMac, sizeof(out->dockMac));
    io->releaseObj(svc);
}

/* Native 24A446 IOPowerSources Accessory Battery Publisher (populates Battery Widget) */
@interface ViolinPowerSourceManager : NSObject {
    CFTypeRef _psRef;
}
@property (nonatomic, assign) BOOL active;
@property (nonatomic, assign) int lastBattery;
@property (nonatomic, assign) BOOL lastCharging;
@property (nonatomic, copy) NSString *lastName;
@property (nonatomic, copy) NSString *lastMac;
- (BOOL)updateWithName:(NSString *)name
                   mac:(NSString *)mac
               battery:(int)batteryPct
              charging:(BOOL)charging;
- (void)releasePowerSource;
@end

@implementation ViolinPowerSourceManager

- (instancetype)init
{
    self = [super init];
    if (self) {
        _psRef = NULL;
        _lastBattery = -1;
    }
    return self;
}

- (void)dealloc
{
    [self releasePowerSource];
}

- (BOOL)updateWithName:(NSString *)name
                   mac:(NSString *)mac
               battery:(int)batteryPct
              charging:(BOOL)charging
{
    ViolinIOKitApi *io = getIOKitApi();
    if (!io->psCreate || !io->psSetDetails) return NO;
    NSString *useName = (name && name.length > 0) ? name : @"Xiaomi Focus Pen Pro";
    NSString *useMac  = (mac && mac.length > 0) ? mac : @"28:CE:15:1C:28:0C";
    int useBat = (batteryPct >= 0 && batteryPct <= 100) ? batteryPct : ((self.lastBattery >= 0) ? self.lastBattery : 100);

    if (_psRef == NULL) {
        kern_return_t crc = io->psCreate(&_psRef);
        if (crc != KERN_SUCCESS || _psRef == NULL) {
            printf("[iops] IOPSCreatePowerSource failed rc=0x%x\n", (unsigned)crc);
            fflush(stdout);
            _psRef = NULL;
            return NO;
        }
    }

    NSDictionary *details = @{
        @"Name": useName,
        @"Type": @"Accessory Source",
        @"Accessory Category": @"Pencil",
        @"Transport Type": @"Bluetooth LE",
        @"Power Source State": charging ? @"AC Power" : @"Battery Power",
        @"Is Present": @YES,
        @"Is Charging": @(charging),
        @"Show Charging UI": @YES,
        @"Current Capacity": @(useBat),
        @"Max Capacity": @(100),
        @"Accessory Identifier": useMac,
        @"Group Identifier": useMac,
        @"Vendor ID": @(0x2717),
        @"Product ID": @(0x4D80),
    };
    kern_return_t urc = io->psSetDetails(_psRef, (__bridge CFDictionaryRef)details);
    BOOL changed = (!self.active || self.lastBattery != useBat || self.lastCharging != charging);
    self.active = (urc == KERN_SUCCESS);
    self.lastBattery = useBat;
    self.lastCharging = charging;
    self.lastName = useName;
    self.lastMac = useMac;
    if (changed || urc != KERN_SUCCESS) {
        printf("[iops] publish name=\"%s\" mac=%s bat=%d%% chg=%d rc=0x%x\n",
               [useName UTF8String], [useMac UTF8String], useBat, charging ? 1 : 0, (unsigned)urc);
        fflush(stdout);
    }
    return (urc == KERN_SUCCESS);
}

- (void)releasePowerSource
{
    if (_psRef != NULL) {
        ViolinIOKitApi *io = getIOKitApi();
        if (io->psRelease) {
            kern_return_t rc = io->psRelease(_psRef);
            printf("[iops] released power source rc=0x%x\n", (unsigned)rc);
            fflush(stdout);
        }
        _psRef = NULL;
    }
    self.active = NO;
}
@end

/* Native 24A446 BannerKit Host-Side Template Presentable (SpringBoard PLPillView) */
static BOOL loadBannerKitFramework(void)
{
    static BOOL loaded = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/BannerKit.framework/BannerKit", RTLD_LAZY);
        loaded = (h != NULL &&
                  NSClassFromString(@"BNBannerSource") != nil &&
                  NSClassFromString(@"BNTemplateItemProvider") != nil &&
                  NSClassFromString(@"BNImageProvider") != nil);
    });
    return loaded;
}

@interface ViolinStylusPillPresentable : NSObject
@property (nonatomic, copy) NSString *requesterIdentifier;
@property (nonatomic, copy) NSString *requestIdentifier;
@property (nonatomic, copy) NSUUID *uniquePresentableIdentifier;
@property (nonatomic, strong) id leadingTemplateViewProvider;
@property (nonatomic, strong) id trailingTemplateViewProvider;
@property (nonatomic, strong) id primaryTemplateItemProvider;
@property (nonatomic, strong) id secondaryTemplateItemProvider;
@property (nonatomic, copy) NSString *presentableAccessibilityIdentifier;
@property (nonatomic, weak) id presentableContext;
@end

@implementation ViolinStylusPillPresentable

- (instancetype)init
{
    self = [super init];
    if (self) {
        _uniquePresentableIdentifier = [NSUUID UUID];
    }
    return self;
}

- (BOOL)providesTemplateContent { return YES; }
- (NSInteger)presentableBehavior { return 1; } /* BNPresentableBehaviorNotice (24A446 SBBannerManager _isPresentableNotice) */
- (NSInteger)presentableType { return 0; }
- (BOOL)isDraggingDismissalEnabled { return YES; }
- (BOOL)isDraggingInteractionEnabled { return YES; }
- (BOOL)isTouchOutsideDismissalEnabled { return YES; }
- (BOOL)shouldAcquireWindowLevelAssertion { return NO; }
- (void)handleTemplateContentEvent:(NSInteger)event { (void)event; }

@end

static void attachBannerProtocolsOnce(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!loadBannerKitFramework()) return;
        Class cls = [ViolinStylusPillPresentable class];
        const char *protos[] = {
            "BNPresentableIdentifying",
            "BNPresentableUniquelyIdentifying",
            "BNPresentable",
            "BNTemplateContentProviding",
        };
        for (size_t i = 0u; i < 4u; ++i) {
            Protocol *p = objc_getProtocol(protos[i]);
            if (p) {
                (void)class_addProtocol(cls, p);
            }
        }
    });
}

@interface ViolinBannerPillManager : NSObject
@property (nonatomic, strong) id bannerSource;
@property (nonatomic, copy) NSString *requesterId;
@property (nonatomic, assign) uint32_t postCount;
- (BOOL)postPillWithTitle:(NSString *)title
                  battery:(int)batteryPct
                 charging:(BOOL)charging
                   reason:(const char *)reason;
- (void)revokeAllWithReason:(NSString *)reason;
- (void)invalidate;
@end

@implementation ViolinBannerPillManager

- (instancetype)init
{
    self = [super init];
    if (self) {
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
        if (bid && bid.length > 0 && vpen_is_bannerkit_authorized_id([bid UTF8String])) {
            _requesterId = [bid copy];
        } else {
            _requesterId = @VPEN_BANNERKIT_AUTH_BUNDLE_ID;
        }
    }
    return self;
}

- (void)dealloc
{
    [self invalidate];
}

- (BOOL)ensureSource
{
    if (self.bannerSource) return YES;
    if (!loadBannerKitFramework()) return NO;
    attachBannerProtocolsOnce();
    Class srcCls = NSClassFromString(@"BNBannerSource");
    if (!srcCls) return NO;
    SEL sFact = NSSelectorFromString(@"bannerSourceForDestination:forRequesterIdentifier:");
    if (![srcCls respondsToSelector:sFact]) return NO;
    self.bannerSource = ((id (*)(id, SEL, NSInteger, id))objc_msgSend)(srcCls, sFact, (NSInteger)0, self.requesterId);
    return (self.bannerSource != nil);
}

- (id)makeSystemImageTemplateItem:(NSString *)symbolName
{
    Class imgCls = NSClassFromString(@"BNImageProvider");
    Class itemCls = NSClassFromString(@"BNTemplateItemProvider");
    if (!imgCls || !itemCls || !symbolName) return nil;
    SEL sImg = NSSelectorFromString(@"initWithSystemImageName:");
    SEL sItem = NSSelectorFromString(@"initWithItem:");
    id img = ((id (*)(id, SEL, id))objc_msgSend)([imgCls alloc], sImg, symbolName);
    if (!img) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)([itemCls alloc], sItem, img);
}

- (id)makeTextTemplateItem:(NSString *)text
{
    Class itemCls = NSClassFromString(@"BNTemplateItemProvider");
    if (!itemCls || !text) return nil;
    SEL sItem = NSSelectorFromString(@"initWithItem:");
    return ((id (*)(id, SEL, id))objc_msgSend)([itemCls alloc], sItem, text);
}

- (BOOL)postPillWithTitle:(NSString *)title
                  battery:(int)batteryPct
                 charging:(BOOL)charging
                   reason:(const char *)reason
{
    if (![self ensureSource]) {
        printf("[pill] BannerKit unavailable (bannerSource=nil)\n");
        fflush(stdout);
        return NO;
    }
    NSString *useTitle = (title && title.length > 0) ? title : @"Xiaomi Focus Pen Pro";
    char subBuf[64];
    (void)vpen_format_popup_subtitle(batteryPct, charging ? true : false, subBuf, sizeof(subBuf));
    NSString *subtitle = [NSString stringWithUTF8String:subBuf];
    const char *batSymC = vpen_battery_sf_symbol(batteryPct, charging ? true : false);
    NSString *batSym = [NSString stringWithUTF8String:batSymC];

    ViolinStylusPillPresentable *pill = [[ViolinStylusPillPresentable alloc] init];
    pill.requesterIdentifier = self.requesterId;
    pill.requestIdentifier = @"violin.stylus.status";
    pill.presentableAccessibilityIdentifier = @"violin.stylus.pill";
    pill.leadingTemplateViewProvider  = [self makeSystemImageTemplateItem:@"applepencil"];
    pill.primaryTemplateItemProvider  = [self makeTextTemplateItem:useTitle];
    pill.secondaryTemplateItemProvider = [self makeTextTemplateItem:subtitle];
    pill.trailingTemplateViewProvider = [self makeSystemImageTemplateItem:batSym];

    NSError *layoutErr = nil;
    SEL sLayout = NSSelectorFromString(@"layoutDescriptionWithError:");
    id layoutDesc = nil;
    if ([self.bannerSource respondsToSelector:sLayout]) {
        layoutDesc = ((id (*)(id, SEL, NSError * __autoreleasing *))objc_msgSend)(
            self.bannerSource, sLayout, &layoutErr);
    }
    BOOL srcValid = NO;
    SEL sValid = NSSelectorFromString(@"isValid");
    if ([self.bannerSource respondsToSelector:sValid]) {
        srcValid = ((BOOL (*)(id, SEL))objc_msgSend)(self.bannerSource, sValid);
    }
    if (!layoutDesc || layoutErr) {
        printf("[pill] preflight req=%s valid=%d layout=%s err=%s(%ld:%s)\n",
               [self.requesterId UTF8String], srcValid ? 1 : 0,
               layoutDesc ? [[layoutDesc description] UTF8String] : "nil",
               layoutErr ? [[layoutErr domain] UTF8String] : "none",
               layoutErr ? (long)[layoutErr code] : 0L,
               layoutErr ? [[layoutErr localizedDescription] UTF8String] : "none");
        fflush(stdout);
    }

    SEL sPost = NSSelectorFromString(@"postPresentable:options:userInfo:error:");
    if (![self.bannerSource respondsToSelector:sPost]) {
        printf("[pill] BNBannerSource missing postPresentable:options:userInfo:error:\n");
        fflush(stdout);
        return NO;
    }
    NSError *err = nil;
    BOOL ok = ((BOOL (*)(id, SEL, id, NSUInteger, id, NSError * __autoreleasing *))objc_msgSend)(
        self.bannerSource, sPost, pill, (NSUInteger)0, nil, &err);
    self.postCount++;
    printf("[pill] post #%u ok=%d req=%s reason=%s title=\"%s\" subtitle=\"%s\" icon=%s err=%s(%ld:%s)\n",
           self.postCount, ok ? 1 : 0, [self.requesterId UTF8String],
           reason ? reason : "manual",
           [useTitle UTF8String], subBuf, batSymC,
           err ? [[err domain] UTF8String] : "none",
           err ? (long)[err code] : 0L,
           err ? [[err localizedDescription] UTF8String] : "none");
    fflush(stdout);
    return ok;
}

- (void)revokeAllWithReason:(NSString *)reason
{
    if (!self.bannerSource) return;
    SEL sRev = NSSelectorFromString(@"revokeAllPresentablesWithReason:userInfo:error:");
    if ([self.bannerSource respondsToSelector:sRev]) {
        NSError *err = nil;
        (void)((id (*)(id, SEL, id, id, NSError * __autoreleasing *))objc_msgSend)(
            self.bannerSource, sRev, reason ?: @"violin.done", nil, &err);
    }
}

- (void)invalidate
{
    if (!self.bannerSource) return;
    SEL sInv = NSSelectorFromString(@"invalidate");
    if ([self.bannerSource respondsToSelector:sInv]) {
        ((void (*)(id, SEL))objc_msgSend)(self.bannerSource, sInv);
    }
    self.bannerSource = nil;
}
@end

/* Dual-Engine Live Screen Capture (CARenderServerRenderDisplay + IOMobileFramebuffer fallback) */
typedef void (*fn_CARenderServerRenderDisplay)(kern_return_t a, CFStringRef displayName, IOSurfaceRef surface, int x, int y);
typedef kern_return_t (*fn_IOMFBGetMainDisplay)(void **fbOut);
typedef kern_return_t (*fn_IOMFBGetLayerDefaultSurface)(void *fb, int surface, IOSurfaceRef *outSurf);
typedef kern_return_t (*fn_IOMFBCopyLayerDisplayedSurface)(void *fb, int layer, IOSurfaceRef *outSurf);

static BOOL writeBgraBufferToPng(const uint8_t *bgra,
                                 uint32_t srcW,
                                 uint32_t srcH,
                                 uint32_t srcBpr,
                                 uint32_t maxWidth,
                                 NSString *outPath,
                                 uint32_t *outWPtr,
                                 uint32_t *outHPtr,
                                 double *nonBlackPctOut,
                                 uint64_t *fileBytesOut)
{
    if (!bgra || srcW == 0u || srcH == 0u || srcBpr < srcW * 4u || !outPath) return NO;

    uint64_t nonBlack = 0ULL;
    const uint64_t totalPx = (uint64_t)srcW * (uint64_t)srcH;
    for (uint32_t y = 0u; y < srcH; ++y) {
        const uint8_t *row = bgra + (size_t)y * (size_t)srcBpr;
        for (uint32_t x = 0u; x < srcW; ++x) {
            const uint8_t b = row[x * 4u + 0u];
            const uint8_t g = row[x * 4u + 1u];
            const uint8_t r = row[x * 4u + 2u];
            if ((r | g | b) != 0u) nonBlack++;
        }
    }
    double pct = (totalPx > 0ULL) ? (100.0 * (double)nonBlack / (double)totalPx) : 0.0;
    if (nonBlackPctOut) *nonBlackPctOut = pct;

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    if (!cs) return NO;

    size_t dataLen = (size_t)srcBpr * (size_t)srcH;
    CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, bgra, dataLen, NULL);
    if (!prov) {
        CGColorSpaceRelease(cs);
        return NO;
    }
    CGBitmapInfo bi = (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | (CGBitmapInfo)kCGBitmapByteOrder32Little;
    CGImageRef srcImg = CGImageCreate(srcW, srcH, 8, 32, srcBpr, cs, bi, prov, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(prov);
    if (!srcImg) {
        CGColorSpaceRelease(cs);
        return NO;
    }

    uint32_t outW = srcW, outH = srcH, outBpr = srcBpr;
    (void)vpen_calc_screenshot_dims(srcW, srcH, maxWidth, &outW, &outH, &outBpr);

    CGImageRef finalImg = srcImg;
    CGImageRetain(finalImg);
    if (outW != srcW || outH != srcH) {
        CGContextRef ctx = CGBitmapContextCreate(NULL, outW, outH, 8, outBpr, cs, bi);
        if (ctx) {
            CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
            CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)outW, (CGFloat)outH), srcImg);
            CGImageRef scaled = CGBitmapContextCreateImage(ctx);
            CGContextRelease(ctx);
            if (scaled) {
                CGImageRelease(finalImg);
                finalImg = scaled;
            }
        }
    }
    CGImageRelease(srcImg);
    CGColorSpaceRelease(cs);

    NSURL *url = [NSURL fileURLWithPath:outPath];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    if (!dest) {
        CGImageRelease(finalImg);
        return NO;
    }
    CGImageDestinationAddImage(dest, finalImg, NULL);
    BOOL ok = CGImageDestinationFinalize(dest) ? YES : NO;
    CFRelease(dest);
    CGImageRelease(finalImg);

    uint64_t fbytes = 0ULL;
    struct stat st;
    if (ok && stat([outPath UTF8String], &st) == 0) {
        fbytes = (uint64_t)st.st_size;
    }
    if (outWPtr) *outWPtr = outW;
    if (outHPtr) *outHPtr = outH;
    if (fileBytesOut) *fileBytesOut = fbytes;
    return ok && (fbytes > 0ULL);
}

static void *loadQuartzCoreFramework(void)
{
    static void *h = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        h = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY);
    });
    return h;
}

static void queryMainDisplayInfo(NSString **nameOut, uint32_t *wOut, uint32_t *hOut)
{
    (void)loadQuartzCoreFramework();
    NSString *dispName = @"LCD";
    uint32_t w = 3200u, h = 2136u;
    Class caDispCls = NSClassFromString(@"CADisplay");
    if (caDispCls) {
        SEL sMain = NSSelectorFromString(@"mainDisplay");
        if ([caDispCls respondsToSelector:sMain]) {
            id mainDisp = ((id (*)(id, SEL))objc_msgSend)(caDispCls, sMain);
            if (mainDisp) {
                SEL sName = NSSelectorFromString(@"name");
                if ([mainDisp respondsToSelector:sName]) {
                    id n = ((id (*)(id, SEL))objc_msgSend)(mainDisp, sName);
                    if ([n isKindOfClass:[NSString class]] && [(NSString *)n length] > 0) {
                        dispName = (NSString *)n;
                    }
                }
                SEL sMode = NSSelectorFromString(@"currentMode");
                if ([mainDisp respondsToSelector:sMode]) {
                    id mode = ((id (*)(id, SEL))objc_msgSend)(mainDisp, sMode);
                    if (mode) {
                        SEL sW = NSSelectorFromString(@"width");
                        SEL sH = NSSelectorFromString(@"height");
                        if ([mode respondsToSelector:sW] && [mode respondsToSelector:sH]) {
                            NSUInteger mw = ((NSUInteger (*)(id, SEL))objc_msgSend)(mode, sW);
                            NSUInteger mh = ((NSUInteger (*)(id, SEL))objc_msgSend)(mode, sH);
                            if (mw >= 64u && mh >= 64u && mw <= 16384u && mh <= 16384u) {
                                w = (uint32_t)mw;
                                h = (uint32_t)mh;
                            }
                        }
                    }
                }
            }
        }
    }
    if (nameOut) *nameOut = dispName;
    if (wOut) *wOut = w;
    if (hOut) *hOut = h;
}

static int captureScreenToPng(NSString *outPath, NSString *enginePref, uint32_t maxWidth)
{
    if (!outPath || outPath.length == 0) return VPEN_RC_USAGE;
    BOOL tryCa    = (!enginePref || [enginePref isEqualToString:@"auto"] || [enginePref isEqualToString:@"ca"]);
    BOOL tryIomfb = (!enginePref || [enginePref isEqualToString:@"auto"] || [enginePref isEqualToString:@"iomfb"]);

    NSString *dispName = @"LCD";
    uint32_t dispW = 3200u, dispH = 2136u;
    queryMainDisplayInfo(&dispName, &dispW, &dispH);

    /* Engine 1: CARenderServerRenderDisplay (full SpringBoard + BannerKit composited scene) */
    if (tryCa) {
        void *qcH = loadQuartzCoreFramework();
        fn_CARenderServerRenderDisplay fnRender =
            (fn_CARenderServerRenderDisplay)dlsym(qcH ? qcH : RTLD_DEFAULT, "CARenderServerRenderDisplay");
        if (fnRender) {
            uint32_t surfW = 0u, surfH = 0u, bpr = 0u;
            if (vpen_calc_screenshot_dims(dispW, dispH, 0u, &surfW, &surfH, &bpr)) {
                uint64_t allocSz = (uint64_t)bpr * (uint64_t)surfH;
                NSDictionary *props = @{
                    (__bridge NSString *)kIOSurfaceWidth: @(surfW),
                    (__bridge NSString *)kIOSurfaceHeight: @(surfH),
                    (__bridge NSString *)kIOSurfaceBytesPerElement: @(4),
                    (__bridge NSString *)kIOSurfaceBytesPerRow: @(bpr),
                    (__bridge NSString *)kIOSurfaceAllocSize: @(allocSz),
                    (__bridge NSString *)kIOSurfacePixelFormat: @(0x42475241u), /* 'BGRA' */
                };
                IOSurfaceRef surf = IOSurfaceCreate((__bridge CFDictionaryRef)props);
                if (surf) {
                    fnRender(0, (__bridge CFStringRef)dispName, surf, 0, 0);
                    IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
                    const uint8_t *base = (const uint8_t *)IOSurfaceGetBaseAddress(surf);
                    uint32_t realW = (uint32_t)IOSurfaceGetWidth(surf);
                    uint32_t realH = (uint32_t)IOSurfaceGetHeight(surf);
                    uint32_t realBpr = (uint32_t)IOSurfaceGetBytesPerRow(surf);
                    uint32_t outW = 0u, outH = 0u;
                    double nonBlackPct = 0.0;
                    uint64_t fbytes = 0ULL;
                    BOOL ok = writeBgraBufferToPng(base, realW, realH, realBpr, maxWidth, outPath,
                                                   &outW, &outH, &nonBlackPct, &fbytes);
                    IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
                    CFRelease(surf);
                    if (ok && (nonBlackPct > 0.01 || !tryIomfb)) {
                        printf("[screenshot] PASS engine=ca display=%s src=%ux%u out=%ux%u non_black=%.2f%% bytes=%llu path=%s\n",
                               [dispName UTF8String], realW, realH, outW, outH, nonBlackPct,
                               (unsigned long long)fbytes, [outPath UTF8String]);
                        fflush(stdout);
                        return VPEN_RC_OK;
                    }
                    printf("[screenshot] ca returned non_black=%.2f%% ok=%d -> trying iomfb fallback...\n",
                           nonBlackPct, ok ? 1 : 0);
                    fflush(stdout);
                }
            }
        } else if (!tryIomfb) {
            printf("[screenshot] FAIL: CARenderServerRenderDisplay symbol unavailable\n");
            fflush(stdout);
            return VPEN_RC_UNAVAILABLE;
        }
    }

    /* Engine 2: IOMobileFramebuffer fallback (direct scanout surface) */
    if (tryIomfb) {
        void *h = dlopen("/System/Library/PrivateFrameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY);
        fn_IOMFBGetMainDisplay fnMain = h ? (fn_IOMFBGetMainDisplay)dlsym(h, "IOMobileFramebufferGetMainDisplay") : NULL;
        fn_IOMFBCopyLayerDisplayedSurface fnCopy = h ? (fn_IOMFBCopyLayerDisplayedSurface)dlsym(h, "IOMobileFramebufferCopyLayerDisplayedSurface") : NULL;
        fn_IOMFBGetLayerDefaultSurface fnDef = h ? (fn_IOMFBGetLayerDefaultSurface)dlsym(h, "IOMobileFramebufferGetLayerDefaultSurface") : NULL;
        if (fnMain && (fnCopy || fnDef)) {
            void *fb = NULL;
            kern_return_t mrc = fnMain(&fb);
            if (mrc == KERN_SUCCESS && fb != NULL) {
                IOSurfaceRef surf = NULL;
                const char *sub = "copy";
                kern_return_t src = fnCopy ? fnCopy(fb, 0, &surf) : KERN_FAILURE;
                if (src != KERN_SUCCESS || surf == NULL) {
                    sub = "default";
                    src = fnDef ? fnDef(fb, 0, &surf) : KERN_FAILURE;
                }
                if (src == KERN_SUCCESS && surf != NULL) {
                    IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
                    const uint8_t *base = (const uint8_t *)IOSurfaceGetBaseAddress(surf);
                    uint32_t realW = (uint32_t)IOSurfaceGetWidth(surf);
                    uint32_t realH = (uint32_t)IOSurfaceGetHeight(surf);
                    uint32_t realBpr = (uint32_t)IOSurfaceGetBytesPerRow(surf);
                    uint32_t outW = 0u, outH = 0u;
                    double nonBlackPct = 0.0;
                    uint64_t fbytes = 0ULL;
                    BOOL ok = writeBgraBufferToPng(base, realW, realH, realBpr, maxWidth, outPath,
                                                   &outW, &outH, &nonBlackPct, &fbytes);
                    IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
                    if (strcmp(sub, "copy") == 0) CFRelease(surf);
                    if (ok) {
                        printf("[screenshot] PASS engine=iomfb(%s) display=%s src=%ux%u out=%ux%u non_black=%.2f%% bytes=%llu path=%s\n",
                               sub, [dispName UTF8String], realW, realH, outW, outH, nonBlackPct,
                               (unsigned long long)fbytes, [outPath UTF8String]);
                        fflush(stdout);
                        return VPEN_RC_OK;
                    }
                } else {
                    printf("[screenshot] iomfb surface failed rc=0x%x\n", (unsigned)src);
                    fflush(stdout);
                }
            } else {
                printf("[screenshot] IOMobileFramebufferGetMainDisplay failed rc=0x%x\n", (unsigned)mrc);
                fflush(stdout);
            }
        }
    }

    printf("[screenshot] FAIL: all screenshot engines failed for path=%s\n", [outPath UTF8String]);
    fflush(stdout);
    return VPEN_RC_UNAVAILABLE;
}

static void pumpRunLoopMs(int ms)
{
    if (ms <= 0) return;
    double endT = monotonicSec() + (double)ms / 1000.0;
    while (monotonicSec() < endT) {
        double rem = endT - monotonicSec();
        if (rem <= 0.0) break;
        double step = (rem > 0.05) ? 0.05 : rem;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, step, false);
    }
}

/* ---------- CoreBluetooth Controller (Wave 3.9..3.18 v9.1) ---------- */

@interface ViolinPenPairController : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
@property (nonatomic, assign) int mode;
@property (nonatomic, assign) int timeoutSec;
@property (nonatomic, assign) int holdSec;
@property (nonatomic, assign) BOOL daemonMode;
@property (nonatomic, assign) BOOL quietMode;
@property (nonatomic, assign) BOOL shuttingDown;
@property (nonatomic, assign) BOOL reconnectPending;
@property (nonatomic, assign) uint32_t reconnectAttempts;
@property (nonatomic, assign) uint32_t consecutiveFailures;
@property (nonatomic, assign) uint32_t disconnectCount;
@property (nonatomic, assign) BOOL showAll;
@property (nonatomic, assign) BOOL explicitUuidFirst;
@property (nonatomic, assign) BOOL pairAgentFirst;
@property (nonatomic, assign) BOOL unpairFirst;
@property (nonatomic, assign) BOOL useMitm;
@property (nonatomic, assign) int waitReadySec;
@property (nonatomic, assign) BOOL pairingAgentRegistered;
@property (nonatomic, assign) double waitStartTime;
@property (nonatomic, assign) BOOL hasTargetMac;
@property (nonatomic, copy)   NSString *targetUuid;
@property (nonatomic, strong) dispatch_queue_t cbQueue;
@property (nonatomic, strong) dispatch_semaphore_t doneSem;
@property (nonatomic, strong) CBCentralManager *central;
@property (nonatomic, strong) id pairingAgent;
@property (nonatomic, strong) CBPeripheral *activePeripheral;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *seenSigByUuid;
@property (nonatomic, assign) BOOL done;
@property (nonatomic, assign) BOOL didConnect;
@property (nonatomic, assign) BOOL pairedOk;
@property (nonatomic, assign) int exitCode;
@property (nonatomic, assign) BOOL needMobileBtFallback;
@property (nonatomic, assign) BOOL pairingRequested;
@property (nonatomic, assign) BOOL pairingConsentSent;
@property (nonatomic, assign) BOOL scanStarted;
@property (nonatomic, assign) BOOL uuidFallbackTried;
@property (nonatomic, assign) BOOL finishScheduled;
@property (nonatomic, assign) uint32_t discoveredCount;
@property (nonatomic, assign) uint32_t candidateCount;
@property (nonatomic, assign) uint32_t gattNotifySubCount;
@property (nonatomic, assign) uint32_t gattValueUpdateCount;
@property (nonatomic, assign) uint32_t hidReportUpdateCount;
@property (nonatomic, assign) double startTime;
@property (nonatomic, strong) ViolinPowerSourceManager *powerSourceMgr;
@property (nonatomic, strong) ViolinBannerPillManager *pillMgr;
@property (nonatomic, strong) dispatch_source_t dockPollTimer;
@property (nonatomic, copy)   NSString *penDisplayName;
@property (nonatomic, assign) int lastBleBattery;
@end

@implementation ViolinPenPairController {
    uint8_t _targetMac[6];
    uint8_t _activeMac[6];
    BOOL _hasActiveMac;
    BOOL _finishedSignaled;
    NSDictionary<NSString *, id> *_scanOpts;
    NSDictionary<NSString *, id> *_connOpts;
    BOOL _optPriv, _optActive, _optPaused, _optSysEvt;
    BOOL _optNoEncDisc, _optRstHist, _optNoPollWait, _optNoBridge;
    VPenPopupTracker _popupTracker;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _cbQueue = dispatch_queue_create("violin-pen-pair-cb", DISPATCH_QUEUE_SERIAL);
        _doneSem = dispatch_semaphore_create(0);
        _seenSigByUuid = [NSMutableDictionary dictionary];
        _startTime = monotonicSec();
        _holdSec = 4;
        _powerSourceMgr = [[ViolinPowerSourceManager alloc] init];
        _pillMgr = [[ViolinBannerPillManager alloc] init];
        _penDisplayName = @"Xiaomi Focus Pen Pro";
        _lastBleBattery = -1;
        vpen_popup_tracker_init(&_popupTracker);
    }
    return self;
}

- (NSString *)currentMacString
{
    if (_hasActiveMac) {
        char buf[18];
        vpen_format_mac(_activeMac, buf);
        return [NSString stringWithUTF8String:buf];
    }
    if (self.hasTargetMac) {
        char buf[18];
        vpen_format_mac(_targetMac, buf);
        return [NSString stringWithUTF8String:buf];
    }
    return @"28:CE:15:1C:28:0C";
}

- (void)syncUiAndPowerSourceLocked:(const char *)sourceTag
{
    KernelStylusTelemetry kt;
    readKernelStylusTelemetry(&kt);

    BOOL connected = self.didConnect || kt.stylusConnected;
    BOOL docked    = kt.dockAttached;
    BOOL charging  = kt.dockCharging;
    int bat = self.lastBleBattery;
    if (bat < 0 && kt.batteryPercent >= 0) bat = kt.batteryPercent;
    if (bat < 0 && kt.dockBatteryPercent >= 0) bat = kt.dockBatteryPercent;

    NSString *macStr = (kt.dockMac[0] != '\0')
        ? [NSString stringWithUTF8String:kt.dockMac]
        : [self currentMacString];

    if (connected || docked || charging) {
        [self.powerSourceMgr updateWithName:self.penDisplayName
                                        mac:macStr
                                    battery:bat
                                   charging:charging];
    } else if (self.powerSourceMgr.active) {
        [self.powerSourceMgr releasePowerSource];
    }

    uint64_t nowMs = (uint64_t)(monotonicSec() * 1000.0);
    uint32_t trig = vpen_popup_tracker_update(&_popupTracker,
                                              connected ? true : false,
                                              docked ? true : false,
                                              charging ? true : false,
                                              bat,
                                              nowMs);
    if (trig != VPEN_POPUP_TRIGGER_NONE) {
        const char *why = sourceTag ? sourceTag : "state";
        if (trig == VPEN_POPUP_TRIGGER_CHG) why = "dock-charging";
        else if (trig == VPEN_POPUP_TRIGGER_DOCK) why = "dock-attach";
        else if (trig == VPEN_POPUP_TRIGGER_CONN) why = "ble-connect";
        else if (trig == VPEN_POPUP_TRIGGER_BAT) why = "battery-ready";
        [self.pillMgr postPillWithTitle:self.penDisplayName
                                battery:bat
                               charging:charging
                                 reason:why];
    }
}

- (void)startDockMonitorTimerLocked
{
    if (self.dockPollTimer || !self.daemonMode) return;
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.cbQueue);
    if (!t) return;
    dispatch_source_set_timer(t,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                              (uint64_t)(2 * NSEC_PER_SEC),
                              (uint64_t)(250 * NSEC_PER_MSEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(t, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.done || s.shuttingDown) return;
        [s syncUiAndPowerSourceLocked:"dock-poll"];
    });
    self.dockPollTimer = t;
    dispatch_resume(t);
}

- (void)stopDockMonitorTimerLocked
{
    if (self.dockPollTimer) {
        dispatch_source_cancel(self.dockPollTimer);
        self.dockPollTimer = nil;
    }
}

- (void)setTargetMacBytes:(const uint8_t[6])mac
{
    memcpy(_targetMac, mac, 6u);
    self.hasTargetMac = YES;
}

- (void)finishWithCode:(int)rc
{
    self.exitCode = rc;
    self.done = YES;
    if (!_finishedSignaled) {
        _finishedSignaled = YES;
        dispatch_semaphore_signal(self.doneSem);
    }
}

- (void)requestShutdown:(int)sigNum
{
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.cbQueue, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.done) return;
        s.shuttingDown = YES;
        printf("[cb.daemon] signal %d received -> shutting down cleanly (reconnects=%u disconnects=%u)\n",
               sigNum, s.reconnectAttempts, s.disconnectCount);
        fflush(stdout);
        [s stopDockMonitorTimerLocked];
        [s.powerSourceMgr releasePowerSource];
        [s.pillMgr invalidate];
        [s stopScanSafely];
        if (s.central && s.activePeripheral && s.central.state == CBManagerStatePoweredOn) {
            [s.central cancelPeripheralConnection:s.activePeripheral];
        }
        [s finishWithCode:VPEN_RC_OK];
    });
}

- (void)scheduleReconnectLocked:(const char *)reason
{
    BOOL inf = vpen_is_infinite_hold(self.holdSec, self.daemonMode ? true : false) ? YES : NO;
    if (!vpen_should_auto_reconnect(self.daemonMode ? true : false, inf ? true : false,
                                    self.shuttingDown ? true : false,
                                    self.activePeripheral != nil)) {
        return;
    }
    if (self.reconnectPending || self.done) return;
    self.reconnectPending = YES;
    uint32_t delayMs = vpen_reconnect_backoff_ms(self.consecutiveFailures);
    self.consecutiveFailures += 1u;
    self.reconnectAttempts += 1u;
    printf("[cb.daemon] %s -> scheduling reconnect #%u in %ums (failures=%u)\n",
           reason ? reason : "disconnect", self.reconnectAttempts, delayMs, self.consecutiveFailures);
    fflush(stdout);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)delayMs * (int64_t)NSEC_PER_MSEC),
                   self.cbQueue, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.reconnectPending = NO;
        if (s.done || s.shuttingDown) return;
        if (!s.central || s.central.state != CBManagerStatePoweredOn) return;
        if (s.activePeripheral) {
            printf("[cb.daemon] reconnecting uuid=%s (attempt #%u)...\n",
                   [[s.activePeripheral.identifier UUIDString] UTF8String], s.reconnectAttempts);
            fflush(stdout);
            [s.central connectPeripheral:s.activePeripheral options:s->_connOpts];
        } else {
            s.scanStarted = NO;
            [s beginPoweredOnWork:s.central];
        }
    });
}

- (void)scheduleSuccessFinish
{
    if (self.finishScheduled) return;
    self.finishScheduled = YES;
    if (vpen_is_infinite_hold(self.holdSec, self.daemonMode ? true : false)) {
        printf("[cb.pair] resident hold active (unlimited, daemon=%d, auto_reconnect=1, SIGINT/SIGTERM to exit)...\n",
               self.daemonMode ? 1 : 0);
        fflush(stdout);
        return;
    }
    int hold = (self.holdSec >= 1) ? self.holdSec : 4;
    printf("[cb.pair] holding connection %ds for GATT/HOGP settlement...\n", hold);
    fflush(stdout);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)hold * (int64_t)NSEC_PER_SEC),
                   self.cbQueue, ^{ [weakSelf finishWithCode:VPEN_RC_OK]; });
}

- (NSArray<CBUUID *> *)explicitScanServiceUuids
{
    return @[
        [CBUUID UUIDWithString:@"FEF5"],
        [CBUUID UUIDWithString:@"1812"],
        [CBUUID UUIDWithString:@"180F"],
        [CBUUID UUIDWithString:@"FE11"],
        [CBUUID UUIDWithString:@"FCC0"],
        [CBUUID UUIDWithString:@"FC66"],
    ];
}

- (NSDictionary<NSString *, id> *)buildScanOptions
{
    NSMutableDictionary<NSString *, id> *opts = [NSMutableDictionary dictionary];
    opts[CBCentralManagerScanOptionAllowDuplicatesKey] = @YES;
    NSString *kPriv   = cbDynamicConst("CBCentralManagerScanOptionIsPrivilegedDaemonKey");
    NSString *kActive = cbDynamicConst("CBCentralManagerScanOptionActive");
    NSString *kPaused = cbDynamicConst("CBCentralManagerScanOptionAllowedInPaused");
    _optPriv = (kPriv != nil);
    _optActive = (kActive != nil);
    _optPaused = (kPaused != nil);
    if (kPriv)   opts[kPriv] = @YES;
    if (kActive) opts[kActive] = @YES;
    if (kPaused) opts[kPaused] = @YES;
    return [opts copy];
}

- (NSDictionary<NSString *, id> *)buildConnectOptions
{
    NSMutableDictionary<NSString *, id> *opts = [NSMutableDictionary dictionary];
    opts[CBConnectPeripheralOptionNotifyOnConnectionKey] = @YES;
    opts[CBConnectPeripheralOptionNotifyOnDisconnectionKey] = @YES;
    opts[CBConnectPeripheralOptionNotifyOnNotificationKey] = @YES;

    NSString *kNoEnc  = cbDynamicConst("CBConnectPeripheralOptionDoNotDisconnectOnEncryptionFailure");
    NSString *kRstHst = cbDynamicConst("CBConnectPeripheralOptionResetDisconnectionHistory");
    NSString *kNoPoll = cbDynamicConst("CBConnectPeripheralOptionConnectionCompleteAfterPoll");
    NSString *kNoBrdg = cbDynamicConst("CBConnectPeripheralOptionEnableTransportBridgingKey");
    _optNoEncDisc  = (kNoEnc != nil);
    _optRstHist    = (kRstHst != nil);
    _optNoPollWait = (kNoPoll != nil);
    _optNoBridge   = (kNoBrdg != nil);
    if (kNoEnc)  opts[kNoEnc] = @YES;
    if (kRstHst) opts[kRstHst] = @YES;
    if (kNoPoll) opts[kNoPoll] = @NO;
    if (kNoBrdg) opts[kNoBrdg] = @NO;
    return [opts copy];
}

- (void)createCentralManager
{
    NSMutableDictionary<NSString *, id> *initOpts = [NSMutableDictionary dictionary];
    initOpts[CBCentralManagerOptionShowPowerAlertKey] = @NO;
    NSString *kSysEvt = cbDynamicConst("CBCentralManagerOptionReceiveSystemEvents");
    _optSysEvt = (kSysEvt != nil);
    if (kSysEvt) initOpts[kSysEvt] = @YES;

    self.pairingAgentRegistered = NO;
    self.pairingAgent = nil;
    self.central = [[CBCentralManager alloc] initWithDelegate:self queue:self.cbQueue options:initOpts];
    /* Wave 3.11: Do NOT set pairingAgent.delegate before CBManagerStatePoweredOn (5),
     * otherwise CBMsgIdPairingAgentRegistered (msgId=10) races XPC check-in before
     * sessionId is registered in bluetoothd PairingManager::fSessions (0x100486144). */
}

- (void)start
{
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    const char *bidC = bid ? [bid UTF8String] : "(null)";
    printf("[id] violin-pen-pair v9.1 bundleId=%s daemonClass=%d mode=%d\n",
           bidC, vpen_is_daemon_signing_id(bid ? bidC : NULL) ? 1 : 0, self.mode);
    fflush(stdout);
    _scanOpts = [self buildScanOptions];
    _connOpts = [self buildConnectOptions];
    self.startTime = monotonicSec();
    self.waitStartTime = self.startTime;
    if (self.daemonMode) {
        dispatch_async(self.cbQueue, ^{
            [self startDockMonitorTimerLocked];
        });
    }
    [self createCentralManager];
}

- (void)stopScanSafely
{
    if (self.central && self.central.isScanning) {
        [self.central stopScan];
    }
}

- (void)handlePeripheralMatch:(CBPeripheral *)peripheral
                       macStr:(const char *)macStr
                        nameC:(const char *)nameC
                       hasMac:(BOOL)hasMac
                          mac:(const uint8_t[6])mac
{
    BOOL wasPaired = (self.pairingAgent && pairingAgentIsPaired(self.pairingAgent, peripheral));
    BOOL skipPair = vpen_should_skip_pairing_for_bonded(self.mode,
                                                        wasPaired ? true : false,
                                                        self.unpairFirst ? true : false) ? YES : NO;
    printf("[cb.pair] matched uuid=%s mac=%s name=\"%s\" wasPaired=%d skipPair=%d agentFirst=%d unpairFirst=%d connOpts(noEnc=%d rst=%d noPoll=%d noBr=%d)\n",
           [[peripheral.identifier UUIDString] UTF8String], macStr, nameC,
           wasPaired ? 1 : 0, skipPair ? 1 : 0,
           self.pairAgentFirst ? 1 : 0, self.unpairFirst ? 1 : 0,
           _optNoEncDisc ? 1 : 0, _optRstHist ? 1 : 0, _optNoPollWait ? 1 : 0, _optNoBridge ? 1 : 0);
    fflush(stdout);

    self.activePeripheral = peripheral;
    self.activePeripheral.delegate = self;
    _hasActiveMac = hasMac;
    if (hasMac) memcpy(_activeMac, mac, 6u);
    [self stopScanSafely];

    if (self.unpairFirst && self.pairingAgent && vpen_should_initiate_pairing(self.mode)) {
        printf("[cb.pair] unpairing stale peer record first...\n");
        fflush(stdout);
        pairingAgentUnpairPeer(self.pairingAgent, peripheral);
    }

    if (!skipPair && self.pairAgentFirst && self.pairingAgent && vpen_should_initiate_pairing(self.mode)) {
        self.pairingRequested = YES;
        pairingAgentPairPeer(self.pairingAgent, peripheral, self.useMitm);
        [self.central connectPeripheral:peripheral options:_connOpts];
        return;
    }

    printf("[cb.pair] calling connectPeripheral:options: (mode=%d skipPair=%d)...\n",
           self.mode, skipPair ? 1 : 0);
    fflush(stdout);
    [self.central connectPeripheral:peripheral options:_connOpts];

    if (skipPair) {
        if (wasPaired) {
            printf("[cb.pair] already bonded (wasPaired=1) -> direct GATT connect (skipping pairPeer: escalation)\n");
            fflush(stdout);
        }
        return;
    }

    /* Wave 3.11: 5s escalation watchdog -> invoke sharedPairingAgent pairPeer:options: if no didConnect */
    int escSec = 5;
    if (self.timeoutSec >= 6 && self.timeoutSec < 12) escSec = 4;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)escSec * (int64_t)NSEC_PER_SEC),
                   self.cbQueue, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.pairingAgent) return;
        if (!vpen_should_escalate_pair_agent(s.mode,
                                             s.activePeripheral != nil,
                                             s.didConnect ? true : false,
                                             s.pairingRequested ? true : false,
                                             s.done ? true : false)) {
            return;
        }
        s.pairingRequested = YES;
        printf("[cb.pair] %ds without didConnect (p.state=%ld) -> escalating to sharedPairingAgent pairPeer:options:\n",
               escSec, (long)s.activePeripheral.state);
        fflush(stdout);
        pairingAgentPairPeer(s.pairingAgent, s.activePeripheral, s.useMitm);
    });
}

- (void)checkAlreadyConnectedPeripherals:(CBCentralManager *)central
{
    NSArray<CBUUID *> *svcs = @[
        [CBUUID UUIDWithString:@"1812"],
        [CBUUID UUIDWithString:@"180F"],
        [CBUUID UUIDWithString:@"180A"],
        [CBUUID UUIDWithString:@"FEF5"],
        [CBUUID UUIDWithString:@"0000FE10-AA6C-462A-964A-7F2ED5B3E512"],
    ];
    NSArray<CBPeripheral *> *conn = [central retrieveConnectedPeripheralsWithServices:svcs];
    printf("[cb] connected_hid_peripherals=%lu\n", (unsigned long)(conn ? conn.count : 0));
    for (CBPeripheral *p in conn) {
        uint8_t mac[6];
        BOOL hasMac = extractPeripheralMac(central, p, nil, mac);
        char macStr[18] = "unknown";
        if (hasMac) vpen_format_mac(mac, macStr);
        const char *nameC = p.name ? [p.name UTF8String] : "(unnamed)";
        NSString *uuidStr = [p.identifier UUIDString];
        uint32_t flags = vpen_classify_adv(nameC, true, false, NULL, 0u,
                                           hasMac ? mac : NULL,
                                           self.hasTargetMac ? _targetMac : NULL);
        BOOL isCand = vpen_is_auto_pair_candidate(flags) ? YES : NO;
        printf("[cb.conn] uuid=%s mac=%s name=\"%s\" state=%ld flags=0x%x cand=%d\n",
               [uuidStr UTF8String], macStr, nameC, (long)p.state, flags, isCand ? 1 : 0);
        if (self.activePeripheral == nil && self.mode != VPEN_MODE_SCAN) {
            BOOL want = NO;
            if (self.mode == VPEN_MODE_GATT_PROBE || self.mode == VPEN_MODE_CONNECT_PAIRED) {
                if (self.hasTargetMac) want = ((flags & VPEN_CAND_MATCH_EXACT_MAC) != 0u);
                else if (self.targetUuid) want = ([uuidStr caseInsensitiveCompare:self.targetUuid] == NSOrderedSame);
                else want = isCand;
            } else if (self.mode == VPEN_MODE_PAIR_MAC && (flags & VPEN_CAND_MATCH_EXACT_MAC)) want = YES;
            else if (self.mode == VPEN_MODE_PAIR_UUID && self.targetUuid &&
                     [uuidStr caseInsensitiveCompare:self.targetUuid] == NSOrderedSame) want = YES;
            else if (self.mode == VPEN_MODE_PAIR_AUTO && isCand) want = YES;
            if (want) {
                [self handlePeripheralMatch:p macStr:macStr nameC:nameC hasMac:hasMac mac:mac];
            }
        }
    }
    fflush(stdout);
}

- (void)tryDirectRetrieveForKnownTarget:(CBCentralManager *)central
{
    if (self.activePeripheral != nil || self.mode == VPEN_MODE_SCAN) return;

    if (self.targetUuid && self.targetUuid.length > 0) {
        NSUUID *nsu = [[NSUUID alloc] initWithUUIDString:self.targetUuid];
        if (nsu) {
            NSArray<CBPeripheral *> *found = [central retrievePeripheralsWithIdentifiers:@[nsu]];
            if (found && found.count > 0) {
                CBPeripheral *p = found.firstObject;
                uint8_t mac[6];
                BOOL hasMac = extractPeripheralMac(central, p, nil, mac);
                char macStr[18] = "unknown";
                if (hasMac) vpen_format_mac(mac, macStr);
                const char *nameC = p.name ? [p.name UTF8String] : "(unnamed)";
                printf("[cb.direct] retrievePeripheralsWithIdentifiers hit uuid=%s mac=%s name=\"%s\" state=%ld\n",
                       [[p.identifier UUIDString] UTF8String], macStr, nameC, (long)p.state);
                fflush(stdout);
                [self handlePeripheralMatch:p macStr:macStr nameC:nameC hasMac:hasMac mac:mac];
                return;
            }
        }
    }

    if (self.hasTargetMac) {
        char macStr[18];
        vpen_format_mac(_targetMac, macStr);
        CBPeripheral *p = centralRetrievePeripheralWithAddress(central, macStr);
        if (p) {
            const char *nameC = p.name ? [p.name UTF8String] : "(unnamed)";
            printf("[cb.direct] retrievePeripheralWithAddress(%s) hit uuid=%s name=\"%s\" state=%ld\n",
                   macStr, [[p.identifier UUIDString] UTF8String], nameC, (long)p.state);
            fflush(stdout);
            [self handlePeripheralMatch:p macStr:macStr nameC:nameC hasMac:YES mac:_targetMac];
            return;
        }
    }
}

- (void)beginPoweredOnWork:(CBCentralManager *)central
{
    if (self.done || central != self.central) return;

    if (self.mode == VPEN_MODE_LIST_PAIRED) {
        NSArray *paired = pairingAgentRetrievePaired(self.pairingAgent);
        printf("[cb] paired_peripherals=%lu\n", (unsigned long)(paired ? paired.count : 0));
        for (id obj in paired) {
            if (![obj isKindOfClass:[CBPeripheral class]]) continue;
            CBPeripheral *p = (CBPeripheral *)obj;
            uint8_t mac[6];
            char macStr[18] = "unknown";
            if (extractPeripheralMac(central, p, nil, mac)) vpen_format_mac(mac, macStr);
            printf("  uuid=%s mac=%s name=\"%s\" state=%ld\n",
                   [[p.identifier UUIDString] UTF8String], macStr,
                   p.name ? [p.name UTF8String] : "(unnamed)", (long)p.state);
        }
        fflush(stdout);
        [self finishWithCode:VPEN_RC_OK];
        return;
    }

    if (self.scanStarted) return;
    self.scanStarted = YES;

    NSArray *paired = pairingAgentRetrievePaired(self.pairingAgent);
    printf("[cb] paired_cache=%lu\n", (unsigned long)(paired ? paired.count : 0));
    [self checkAlreadyConnectedPeripherals:central];
    if (self.activePeripheral != nil) return;
    [self tryDirectRetrieveForKnownTarget:central];
    if (self.activePeripheral != nil) return;

    if (self.explicitUuidFirst) {
        self.uuidFallbackTried = YES;
        [central scanForPeripheralsWithServices:[self explicitScanServiceUuids] options:_scanOpts];
        printf("[cb] uuid-scan started (timeout=%ds isScanning=%d priv=%d active=%d paused=%d sysEvt=%d)\n",
               self.timeoutSec, central.isScanning ? 1 : 0,
               _optPriv ? 1 : 0, _optActive ? 1 : 0, _optPaused ? 1 : 0, _optSysEvt ? 1 : 0);
        fflush(stdout);
        return;
    }

    [central scanForPeripheralsWithServices:nil options:_scanOpts];
    printf("[cb] scan started (timeout=%ds isScanning=%d priv=%d active=%d paused=%d sysEvt=%d)\n",
           self.timeoutSec, central.isScanning ? 1 : 0,
           _optPriv ? 1 : 0, _optActive ? 1 : 0, _optPaused ? 1 : 0, _optSysEvt ? 1 : 0);
    fflush(stdout);

    int midSec = self.timeoutSec / 2;
    if (midSec < 2) midSec = 2;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)midSec * (int64_t)NSEC_PER_SEC),
                   self.cbQueue, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (!vpen_should_fallback_uuid_scan(s.mode, s.discoveredCount,
                                            s.uuidFallbackTried ? true : false,
                                            s.activePeripheral != nil,
                                            s.done ? true : false)) {
            return;
        }
        s.uuidFallbackTried = YES;
        printf("[cb] 0 ads after %ds -> switching to explicit UUID scan (FEF5,1812,180F,FE11,FCC0,FC66)\n", midSec);
        fflush(stdout);
        [s stopScanSafely];
        [s.central scanForPeripheralsWithServices:[s explicitScanServiceUuids] options:s->_scanOpts];
        printf("[cb] uuid-scan started (isScanning=%d)\n", s.central.isScanning ? 1 : 0);
        fflush(stdout);
    });
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central
{
    if (self.done || central != self.central) return;
    NSInteger st = (NSInteger)central.state;
    double elapsed = monotonicSec() - self.waitStartTime;
    printf("[cb] state=%ld (elapsed=%.2fs)\n", (long)st, elapsed);
    fflush(stdout);
    if (st == CBManagerStateUnknown) return;
    if (st == CBManagerStateResetting) {
        if (vpen_is_infinite_hold(self.holdSec, self.daemonMode ? true : false)) {
            printf("[cb.daemon] bluetoothd resetting -> clearing state for auto-recovery\n");
            fflush(stdout);
            self.scanStarted = NO;
            self.didConnect = NO;
            self.finishScheduled = NO;
            self.reconnectPending = NO;
            self.activePeripheral = nil;
            self.pairingAgentRegistered = NO;
        }
        return;
    }
    if (st != CBManagerStatePoweredOn) {
        if (vpen_should_wait_cb_ready((int)st, self.waitReadySec, (int)elapsed)) {
            printf("[cb.wait] state=%ld elapsed=%.1fs/%ds -> retrying CBCentralManager in 3s...\n",
                   (long)st, elapsed, self.waitReadySec);
            fflush(stdout);
            self.central = nil;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                           self.cbQueue, ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s && !s.done) [s createCentralManager];
            });
            return;
        }
        printf("[cb] CoreBluetooth unavailable (state=%ld) -> falling back to MobileBluetooth/bluetoothd!\n", (long)st);
        fflush(stdout);
        self.needMobileBtFallback = YES;
        [self finishWithCode:VPEN_RC_UNAVAILABLE];
        return;
    }

    if (vpen_should_register_pairing_agent((int)st, self.pairingAgentRegistered ? true : false)) {
        self.pairingAgentRegistered = YES;
        self.pairingAgent = getPairingAgent(central);
        BOOL hasUpd = (self.pairingAgent && [self.pairingAgent respondsToSelector:NSSelectorFromString(@"updateRegistration")]);
        if (self.pairingAgent) {
            setPairingAgentDelegate(self.pairingAgent, nil);
            setPairingAgentDelegate(self.pairingAgent, self);
            pairingAgentUpdateRegistration(self.pairingAgent);
        }
        printf("[cb.pair] registered programmatic CBPairingAgent post-PoweredOn (agent=%s updReg=%d useMitm=%d)\n",
               self.pairingAgent ? "OK" : "MISSING", hasUpd ? 1 : 0, self.useMitm ? 1 : 0);
        fflush(stdout);
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(150 * NSEC_PER_MSEC)),
                       self.cbQueue, ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s && !s.done) [s beginPoweredOnWork:central];
        });
        return;
    }

    [self beginPoweredOnWork:central];
}

- (void)centralManager:(CBCentralManager *)central
 didDiscoverPeripheral:(CBPeripheral *)peripheral
     advertisementData:(NSDictionary<NSString *, id> *)adv
                  RSSI:(NSNumber *)rssi
{
    self.discoveredCount++;
    NSString *uuidStr = [peripheral.identifier UUIDString];
    NSString *name = adv[CBAdvertisementDataLocalNameKey] ?: peripheral.name;
    const char *nameC = name ? [name UTF8String] : "";

    uint8_t mac[6];
    BOOL hasMac = extractPeripheralMac(central, peripheral, adv, mac);
    char macStr[18] = "unknown";
    if (hasMac) vpen_format_mac(mac, macStr);

    NSMutableArray<NSString *> *svcList = [NSMutableArray array];
    uint32_t svcFlags = 0u;
    NSArray<NSString *> *uuidKeys = @[
        CBAdvertisementDataServiceUUIDsKey,
        CBAdvertisementDataOverflowServiceUUIDsKey,
        CBAdvertisementDataSolicitedServiceUUIDsKey,
    ];
    for (NSString *k in uuidKeys) {
        id arr = adv[k];
        if (![arr isKindOfClass:[NSArray class]]) continue;
        for (id item in (NSArray *)arr) {
            if (![item isKindOfClass:[CBUUID class]]) continue;
            NSString *us = [[(CBUUID *)item UUIDString] uppercaseString];
            if (![svcList containsObject:us]) [svcList addObject:us];
            svcFlags |= vpen_classify_service_uuid_str([us UTF8String]);
        }
    }
    NSString *svcsJoined = (svcList.count > 0) ? [svcList componentsJoinedByString:@","] : @"-";

    NSData *mfg = adv[CBAdvertisementDataManufacturerDataKey];
    char mfgHex[40];
    formatHexShort(mfg ? (const uint8_t *)mfg.bytes : NULL, mfg ? mfg.length : 0u, mfgHex, sizeof(mfgHex));

    uint32_t flags = vpen_classify_adv(nameC,
                                       (svcFlags & VPEN_CAND_MATCH_UUID_1812) != 0u,
                                       (svcFlags & VPEN_CAND_MATCH_UUID_FE11) != 0u,
                                       mfg ? (const uint8_t *)mfg.bytes : NULL,
                                       mfg ? mfg.length : 0u,
                                       hasMac ? mac : NULL,
                                       self.hasTargetMac ? _targetMac : NULL);
    flags |= (svcFlags & (VPEN_CAND_MATCH_UUID_XIAOMI | VPEN_CAND_MATCH_UUID_FEF5));
    BOOL isCand = vpen_is_auto_pair_candidate(flags) ? YES : NO;

    NSString *sig = [NSString stringWithFormat:@"%s|%s|%@|%s|0x%x", macStr, nameC, svcsJoined, mfgHex, flags];
    NSString *prevSig = self.seenSigByUuid[uuidStr];
    BOOL isNewOrChanged = (prevSig == nil || ![prevSig isEqualToString:sig]);
    if (prevSig == nil && isCand) self.candidateCount++;
    if (isNewOrChanged) self.seenSigByUuid[uuidStr] = sig;

    if (self.showAll || isNewOrChanged) {
        printf("[cb.scan] #%u rssi=%ld uuid=%s mac=%s name=\"%s\" svcs=[%s] mfg=%s flags=0x%x cand=%d\n",
               self.discoveredCount, (long)[rssi integerValue], [uuidStr UTF8String],
               macStr, nameC, [svcsJoined UTF8String], mfgHex, flags, isCand ? 1 : 0);
        fflush(stdout);
    }

    if (self.mode == VPEN_MODE_SCAN || self.activePeripheral != nil) return;

    BOOL wantConnect = NO;
    if (self.mode == VPEN_MODE_GATT_PROBE || self.mode == VPEN_MODE_CONNECT_PAIRED) {
        if (self.hasTargetMac) wantConnect = ((flags & VPEN_CAND_MATCH_EXACT_MAC) != 0u);
        else if (self.targetUuid) wantConnect = ([uuidStr caseInsensitiveCompare:self.targetUuid] == NSOrderedSame);
        else wantConnect = isCand;
    } else if (self.mode == VPEN_MODE_PAIR_MAC && (flags & VPEN_CAND_MATCH_EXACT_MAC)) wantConnect = YES;
    else if (self.mode == VPEN_MODE_PAIR_UUID && self.targetUuid &&
             [uuidStr caseInsensitiveCompare:self.targetUuid] == NSOrderedSame) wantConnect = YES;
    else if (self.mode == VPEN_MODE_PAIR_AUTO && isCand) wantConnect = YES;

    if (wantConnect) {
        [self handlePeripheralMatch:peripheral macStr:macStr nameC:nameC hasMac:hasMac mac:mac];
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral
{
    self.didConnect = YES;
    self.consecutiveFailures = 0u;
    self.reconnectPending = NO;
    BOOL isPaired = (self.pairingAgent && pairingAgentIsPaired(self.pairingAgent, peripheral));
    NSUInteger mtuWo = [peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithoutResponse];
    NSUInteger mtuW  = [peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithResponse];
    printf("[cb.pair] CONNECTED uuid=%s (paired=%d mtu_wo=%lu mtu_w=%lu mode=%d elapsed=%.2fs)\n",
           [[peripheral.identifier UUIDString] UTF8String],
           isPaired ? 1 : 0, (unsigned long)mtuWo, (unsigned long)mtuW,
           self.mode, monotonicSec() - self.startTime);
    fflush(stdout);
    if (peripheral.name && peripheral.name.length > 0) {
        self.penDisplayName = peripheral.name;
    }
    [self syncUiAndPowerSourceLocked:"ble-connect"];

    [peripheral discoverServices:nil];
    if (self.mode == VPEN_MODE_GATT_PROBE || self.mode == VPEN_MODE_CONNECT_PAIRED) {
        printf("[gatt.probe] connected (mode=%d paired=%d) -> discovering ALL services/chars/descriptors...\n",
               self.mode, isPaired ? 1 : 0);
        fflush(stdout);
        if (isPaired) self.pairedOk = YES;
        [self scheduleSuccessFinish];
        (void)central;
        return;
    }
    if (isPaired) {
        self.pairedOk = YES;
        [self scheduleSuccessFinish];
        (void)central;
        return;
    }
    if (self.pairingAgent && !self.pairingRequested && vpen_should_initiate_pairing(self.mode)) {
        self.pairingRequested = YES;
        pairingAgentPairPeer(self.pairingAgent, peripheral, self.useMitm);
    }
    (void)central;
}

- (void)centralManager:(CBCentralManager *)central
didFailToConnectPeripheral:(CBPeripheral *)peripheral
                 error:(NSError *)error
{
    printf("[cb.err] didFailToConnect uuid=%s code=%ld domain=%s err=%s\n",
           [[peripheral.identifier UUIDString] UTF8String],
           error ? (long)error.code : -1L,
           error ? [[error domain] UTF8String] : "-",
           error ? [[error localizedDescription] UTF8String] : "unknown");
    fflush(stdout);
    BOOL inf = vpen_is_infinite_hold(self.holdSec, self.daemonMode ? true : false) ? YES : NO;
    if (vpen_should_auto_reconnect(self.daemonMode ? true : false, inf ? true : false,
                                   self.shuttingDown ? true : false,
                                   self.activePeripheral != nil)) {
        self.didConnect = NO;
        self.finishScheduled = NO;
        [self scheduleReconnectLocked:"didFailToConnect"];
    } else {
        [self finishWithCode:VPEN_RC_CONNECT_FAIL];
    }
    (void)central;
}

- (void)handleDisconnect:(CBPeripheral *)peripheral
          isReconnecting:(BOOL)isReconnecting
                   error:(NSError *)error
                     tag:(const char *)tag
{
    self.didConnect = NO;
    self.finishScheduled = NO;
    self.disconnectCount += 1u;
    printf("[cb.pair] %s uuid=%s reconnecting=%d code=%ld err=%s (disc=%u)\n",
           tag ? tag : "didDisconnect",
           [[peripheral.identifier UUIDString] UTF8String],
           isReconnecting ? 1 : 0,
           error ? (long)error.code : 0L,
           error ? [[error localizedDescription] UTF8String] : "none",
           self.disconnectCount);
    fflush(stdout);
    [self syncUiAndPowerSourceLocked:"ble-disconnect"];
    if (!isReconnecting) {
        [self scheduleReconnectLocked:tag];
    }
}

- (void)centralManager:(CBCentralManager *)central
didDisconnectPeripheral:(CBPeripheral *)peripheral
                 error:(NSError *)error
{
    [self handleDisconnect:peripheral isReconnecting:NO error:error tag:"didDisconnect"];
    (void)central;
}

- (void)centralManager:(CBCentralManager *)central
didDisconnectPeripheral:(CBPeripheral *)peripheral
             timestamp:(CFAbsoluteTime)timestamp
        isReconnecting:(BOOL)isReconnecting
                 error:(NSError *)error
{
    [self handleDisconnect:peripheral isReconnecting:isReconnecting error:error tag:"didDisconnect(v2)"];
    (void)central; (void)timestamp;
}

- (void)centralManager:(CBCentralManager *)central
connectionEventDidOccur:(CBConnectionEvent)event
         forPeripheral:(CBPeripheral *)peripheral
{
    printf("[cb.pair] connectionEvent=%ld uuid=%s\n",
           (long)event, [[peripheral.identifier UUIDString] UTF8String]);
    fflush(stdout);
    (void)central;
}

- (void)handlePairingRequest:(id)agent peer:(id)peer type:(NSInteger)type passkey:(NSNumber *)passkey
{
    BOOL needsPk = vpen_pairing_response_needs_passkey((int)type) ? YES : NO;
    printf("[cb.pair] pairingRequest type=%ld needsPasskey=%d passkey=%s consentSent=%d\n",
           (long)type, needsPk ? 1 : 0,
           passkey ? [[passkey stringValue] UTF8String] : "nil",
           self.pairingConsentSent ? 1 : 0);
    fflush(stdout);
    if (!self.pairingConsentSent) {
        self.pairingConsentSent = YES;
        pairingAgentRespond(agent, peer, type, YES, passkey);
        printf("[cb.pair] responded accept=YES (dict=%s)\n", (needsPk && passkey) ? "passkey" : "nil");
        fflush(stdout);
    }
}

- (void)pairingAgent:(id)agent didRequestPairingForPeer:(id)peer type:(NSInteger)type passkey:(NSNumber *)passkey
{
    [self handlePairingRequest:agent peer:peer type:type passkey:passkey];
}

- (void)pairingAgent:(id)agent peerDidRequestPairing:(id)peer type:(NSInteger)type passkey:(NSNumber *)passkey
{
    [self handlePairingRequest:agent peer:peer type:type passkey:passkey];
}

- (void)pairingAgent:(id)agent peerDidCompletePairing:(id)peer
{
    printf("[cb.pair] SUCCESS: peerDidCompletePairing (elapsed=%.2fs)\n", monotonicSec() - self.startTime);
    fflush(stdout);
    self.pairedOk = YES;
    if (_hasActiveMac) {
        char macStr[18];
        vpen_format_mac(_activeMac, macStr);
        tryBluetoothManagerConnect(macStr);
    }
    if (self.activePeripheral) {
        if (self.activePeripheral.state != CBPeripheralStateConnected) {
            [self.central connectPeripheral:self.activePeripheral options:_connOpts];
        } else {
            [self.activePeripheral discoverServices:nil];
        }
    }
    [self scheduleSuccessFinish];
    (void)agent; (void)peer;
}

- (void)pairingAgent:(id)agent peerDidFailToCompletePairing:(id)peer error:(NSError *)error
{
    printf("[cb.err] pairing failed code=%ld err=%s\n",
           error ? (long)error.code : -1L,
           error ? [[error localizedDescription] UTF8String] : "unknown");
    fflush(stdout);
    [self finishWithCode:VPEN_RC_PAIR_FAIL];
    (void)agent; (void)peer;
}

- (void)pairingAgent:(id)agent peerDidUnpair:(id)peer
{
    printf("[cb.pair] peerDidUnpair\n");
    fflush(stdout);
    (void)agent; (void)peer;
}

/* ---------- GATT HOGP / DIS / BAS Discovery & Subscription ---------- */

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error
{
    if (error) {
        printf("[gatt] discoverServices err=%s\n", [[error localizedDescription] UTF8String]);
        fflush(stdout);
        return;
    }
    printf("[gatt] services=%lu\n", (unsigned long)peripheral.services.count);
    for (CBService *svc in peripheral.services) {
        printf("  svc=%s\n", [[svc.UUID UUIDString] UTF8String]);
        [peripheral discoverCharacteristics:nil forService:svc];
    }
    fflush(stdout);
}

- (void)peripheral:(CBPeripheral *)peripheral
didDiscoverCharacteristicsForService:(CBService *)service
                               error:(NSError *)error
{
    NSString *svcStr = [service.UUID UUIDString];
    printf("[gatt] svc=%s chars=%lu err=%s\n",
           [svcStr UTF8String], (unsigned long)service.characteristics.count,
           error ? [[error localizedDescription] UTF8String] : "none");
    if (error) { fflush(stdout); return; }

    BOOL probeAll = (self.mode == VPEN_MODE_GATT_PROBE || self.mode == VPEN_MODE_CONNECT_PAIRED);
    for (CBCharacteristic *ch in service.characteristics) {
        NSString *uStr = [[ch.UUID UUIDString] uppercaseString];
        uint32_t kind = vpen_classify_gatt_uuid_str([uStr UTF8String]);
        printf("    char=%s props=0x%lx kind=%u\n",
               [uStr UTF8String], (unsigned long)ch.properties, kind);
        if (probeAll) {
            if (ch.properties & CBCharacteristicPropertyRead) {
                [peripheral readValueForCharacteristic:ch];
            }
            if (ch.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate)) {
                [peripheral setNotifyValue:YES forCharacteristic:ch];
                self.gattNotifySubCount++;
            }
            [peripheral discoverDescriptorsForCharacteristic:ch];
        } else {
            if (kind == VPEN_GATT_CHAR_PNP_ID || kind == VPEN_GATT_CHAR_BATTERY ||
                kind == VPEN_GATT_CHAR_HID_INFO || kind == VPEN_GATT_CHAR_REPORT_MAP ||
                kind == VPEN_GATT_CHAR_DIS_INFO) {
                if (ch.properties & CBCharacteristicPropertyRead) {
                    [peripheral readValueForCharacteristic:ch];
                }
            }
            if ((kind == VPEN_GATT_CHAR_HID_REPORT || kind == VPEN_GATT_CHAR_BATTERY ||
                 kind == VPEN_GATT_CHAR_XIAOMI_NOTIFY) &&
                (ch.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate))) {
                [peripheral setNotifyValue:YES forCharacteristic:ch];
                self.gattNotifySubCount++;
            }
            if (kind == VPEN_GATT_CHAR_HID_REPORT || kind == VPEN_GATT_CHAR_XIAOMI_NOTIFY) {
                [peripheral discoverDescriptorsForCharacteristic:ch];
            }
        }
    }
    fflush(stdout);
}

- (void)peripheral:(CBPeripheral *)peripheral
didDiscoverDescriptorsForCharacteristic:(CBCharacteristic *)characteristic
                                  error:(NSError *)error
{
    if (error) {
        printf("[gatt.desc] char=%s discoverErr code=%ld err=%s\n",
               [[characteristic.UUID UUIDString] UTF8String],
               (long)error.code, [[error localizedDescription] UTF8String]);
        fflush(stdout);
        return;
    }
    BOOL probeAll = (self.mode == VPEN_MODE_GATT_PROBE || self.mode == VPEN_MODE_CONNECT_PAIRED);
    for (CBDescriptor *d in characteristic.descriptors) {
        NSString *du = [[d.UUID UUIDString] uppercaseString];
        if (probeAll) {
            printf("      desc=%s (char=%s)\n", [du UTF8String],
                   [[characteristic.UUID UUIDString] UTF8String]);
            [peripheral readValueForDescriptor:d];
        } else if (vpen_classify_gatt_uuid_str([du UTF8String]) == VPEN_GATT_DESC_REPORT_REF) {
            [peripheral readValueForDescriptor:d];
        }
    }
    if (probeAll) fflush(stdout);
}

- (void)peripheral:(CBPeripheral *)peripheral
didUpdateValueForDescriptor:(CBDescriptor *)descriptor
                      error:(NSError *)error
{
    (void)peripheral;
    NSString *du = [descriptor.UUID UUIDString];
    NSString *cu = [descriptor.characteristic.UUID UUIDString];
    if (error) {
        printf("[gatt.desc] char=%s desc=%s err code=%ld (%s)\n",
               [cu UTF8String], [du UTF8String], (long)error.code,
               [[error localizedDescription] UTF8String]);
        fflush(stdout);
        return;
    }
    if ([descriptor.value isKindOfClass:[NSData class]]) {
        NSData *v = (NSData *)descriptor.value;
        char hex[48];
        formatHexShort((const uint8_t *)v.bytes, v.length, hex, sizeof(hex));
        printf("[gatt.desc] char=%s desc=%s val=%s\n", [cu UTF8String], [du UTF8String], hex);
    } else {
        printf("[gatt.desc] char=%s desc=%s val=%s\n", [cu UTF8String], [du UTF8String],
               descriptor.value ? [[descriptor.value description] UTF8String] : "(null)");
    }
    fflush(stdout);
}

- (void)peripheral:(CBPeripheral *)peripheral
didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic
                                      error:(NSError *)error
{
    (void)peripheral;
    printf("[gatt.ntf] svc=%s char=%s notifying=%d code=%ld err=%s\n",
           [[characteristic.service.UUID UUIDString] UTF8String],
           [[characteristic.UUID UUIDString] UTF8String],
           characteristic.isNotifying ? 1 : 0,
           error ? (long)error.code : 0L,
           error ? [[error localizedDescription] UTF8String] : "none");
    fflush(stdout);
}

- (void)peripheral:(CBPeripheral *)peripheral
didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic
                          error:(NSError *)error
{
    (void)peripheral;
    NSString *cu = [characteristic.UUID UUIDString];
    NSString *su = [characteristic.service.UUID UUIDString];
    if (error) {
        printf("[gatt.val] svc=%s char=%s code=%ld err=%s\n",
               [su UTF8String], [cu UTF8String], (long)error.code,
               [[error localizedDescription] UTF8String]);
        fflush(stdout);
        return;
    }
    NSData *v = characteristic.value;
    self.gattValueUpdateCount++;
    uint32_t gattKind = vpen_classify_gatt_uuid_str([cu UTF8String]);
    if (gattKind == VPEN_GATT_CHAR_BATTERY && v && v.length >= 1u) {
        uint8_t b = ((const uint8_t *)v.bytes)[0];
        if (b <= 100u) {
            self.lastBleBattery = (int)b;
            [self syncUiAndPowerSourceLocked:"gatt-battery"];
        }
    }
    uint32_t hidSeq = 0u;
    if (gattKind == VPEN_GATT_CHAR_HID_REPORT) {
        self.hidReportUpdateCount++;
        hidSeq = self.hidReportUpdateCount;
    }
    if (!vpen_should_log_gatt_val(self.quietMode ? true : false, gattKind, hidSeq)) {
        return;
    }
    char hex[264];
    formatHexShort(v ? (const uint8_t *)v.bytes : NULL, v ? v.length : 0u, hex, sizeof(hex));
    printf("[gatt.val] #%u svc=%s char=%s len=%lu hex=%s\n",
           self.gattValueUpdateCount, [su UTF8String], [cu UTF8String],
           (unsigned long)(v ? v.length : 0u), hex);
    fflush(stdout);
}
@end

/* ---------- Synchronous Probe Helper ---------- */

@interface ViolinCbProbeDelegate : NSObject <CBCentralManagerDelegate>
@property (nonatomic, strong) dispatch_semaphore_t sem;
@property (nonatomic, assign) NSInteger state;
@end

@implementation ViolinCbProbeDelegate
- (void)centralManagerDidUpdateState:(CBCentralManager *)central
{
    self.state = (NSInteger)central.state;
    if (self.state != CBManagerStateUnknown && self.state != CBManagerStateResetting) {
        if (self.sem) dispatch_semaphore_signal(self.sem);
    }
}
@end

static int runProbeApi(void)
{
    uint32_t stPass = 0u;
    int stRc = vpen_pair_core_selftest(&stPass);
    printf("violin-pen-pair v9.1 (arm64e-apple-ios27.0) daemon-class + BannerKit + Screenshot API probe:\n");
    printf("  Core selftest                         : %s (%u/26)\n", (stRc == 0) ? "PASS" : "FAIL", stPass);
    ViolinIOKitApi *io = getIOKitApi();
    BOOL bkOk = loadBannerKitFramework();
    void *qcH = loadQuartzCoreFramework();
    BOOL caOk = (dlsym(qcH ? qcH : RTLD_DEFAULT, "CARenderServerRenderDisplay") != NULL);
    void *iomfbH = dlopen("/System/Library/PrivateFrameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY);
    BOOL iomfbOk = (iomfbH != NULL && dlsym(iomfbH, "IOMobileFramebufferGetMainDisplay") != NULL);
    KernelStylusTelemetry kt;
    readKernelStylusTelemetry(&kt);
    printf("  IOKit IOPSCreatePowerSource           : %s (set=%s rel=%s)\n",
           io->psCreate ? "OK" : "MISSING",
           io->psSetDetails ? "OK" : "MISSING",
           io->psRelease ? "OK" : "MISSING");
    printf("  BannerKit template pill (dlopen)      : %s\n", bkOk ? "OK" : "MISSING");
    printf("  Screenshot engines (CA / IOMFB)       : %s / %s (CADisplay=%s)\n",
           caOk ? "OK" : "MISSING", iomfbOk ? "OK" : "MISSING",
           NSClassFromString(@"CADisplay") ? "OK" : "MISSING");
    printf("  ViolinStylusHid IORegistry            : found=%d conn=%d dock=%d chg=%d bat=%d dockBat=%d mac=%s\n",
           kt.found ? 1 : 0, kt.stylusConnected ? 1 : 0, kt.dockAttached ? 1 : 0, kt.dockCharging ? 1 : 0,
           kt.batteryPercent, kt.dockBatteryPercent, kt.dockMac[0] ? kt.dockMac : "none");
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    const char *bidC = bid ? [bid UTF8String] : "(null)";
    printf("  CFBundleIdentifier (__info_plist)     : %s (daemonClass=%d bannerAuth=%d)\n",
           bidC,
           vpen_is_daemon_signing_id(bid ? bidC : NULL) ? 1 : 0,
           vpen_is_bannerkit_authorized_id(bid ? bidC : NULL) ? 1 : 0);
    if (bkOk) {
        ViolinBannerPillManager *probePill = [[ViolinBannerPillManager alloc] init];
        if ([probePill ensureSource]) {
            SEL sLayout = NSSelectorFromString(@"layoutDescriptionWithError:");
            NSError *lerr = nil;
            id ldesc = [probePill.bannerSource respondsToSelector:sLayout]
                ? ((id (*)(id, SEL, NSError * __autoreleasing *))objc_msgSend)(probePill.bannerSource, sLayout, &lerr)
                : nil;
            printf("  BannerKit XPC layoutDescription       : %s (req=%s err=%s)\n",
                   ldesc ? [[ldesc description] UTF8String] : "FAIL",
                   [probePill.requesterId UTF8String],
                   lerr ? [[lerr localizedDescription] UTF8String] : "none");
            [probePill invalidate];
        }
    }
    printf("  kern.hv_vmm_present                   : %d\n", probeHvVmmPresent());
    printf("  MobileGestalt bluetooth-le            : %d\n", probeMobileGestaltBool("bluetooth-le"));
    printf("  MobileGestalt bluetooth               : %d\n", probeMobileGestaltBool("bluetooth"));
    printf("  CBManager.authorization               : %ld\n", (long)[CBManager authorization]);
    printf("  CBController / CBDiscovery            : %s / %s\n",
           NSClassFromString(@"CBController") ? "OK" : "MISSING",
           NSClassFromString(@"CBDiscovery") ? "OK" : "MISSING");
    printf("  CB scan keys (priv/act/paus/sys/addr) : %d/%d/%d/%d/%d\n",
           cbDynamicConst("CBCentralManagerScanOptionIsPrivilegedDaemonKey") ? 1 : 0,
           cbDynamicConst("CBCentralManagerScanOptionActive") ? 1 : 0,
           cbDynamicConst("CBCentralManagerScanOptionAllowedInPaused") ? 1 : 0,
           cbDynamicConst("CBCentralManagerOptionReceiveSystemEvents") ? 1 : 0,
           (cbDynamicConst("CBAdvertisementDataDeviceAddress") ||
            cbDynamicConst("CBAdvertisementDataLeBluetoothDeviceAddressKey")) ? 1 : 0);
    printf("  CB conn keys (noEnc/rst/noPoll/noBr)  : %d/%d/%d/%d\n",
           cbDynamicConst("CBConnectPeripheralOptionDoNotDisconnectOnEncryptionFailure") ? 1 : 0,
           cbDynamicConst("CBConnectPeripheralOptionResetDisconnectionHistory") ? 1 : 0,
           cbDynamicConst("CBConnectPeripheralOptionConnectionCompleteAfterPoll") ? 1 : 0,
           cbDynamicConst("CBConnectPeripheralOptionEnableTransportBridgingKey") ? 1 : 0);
    printf("  CB pair keys (mitm/irk/noCtkd/pk)     : %d/%d/%d/%d\n",
           cbDynamicConst("CBPairingOptionsUseMITMAuthentication") ? 1 : 0,
           cbDynamicConst("CBPairingOptionsDistributeIRK") ? 1 : 0,
           cbDynamicConst("CBMsgArgPairingOptionsDisableCTKD") ? 1 : 0,
           cbDynamicConst("CBPairingAgentPairingDataPasskeyKey") ? 1 : 0);

    dispatch_queue_t probeQ = dispatch_queue_create("violin-pen-pair-cb-probe", DISPATCH_QUEUE_SERIAL);
    ViolinCbProbeDelegate *pdel = [[ViolinCbProbeDelegate alloc] init];
    pdel.sem = dispatch_semaphore_create(0);
    pdel.state = (NSInteger)CBManagerStateUnknown;
    NSMutableDictionary *opts = [NSMutableDictionary dictionary];
    opts[CBCentralManagerOptionShowPowerAlertKey] = @NO;
    NSString *kSys = cbDynamicConst("CBCentralManagerOptionReceiveSystemEvents");
    if (kSys) opts[kSys] = @YES;
    CBCentralManager *cm = [[CBCentralManager alloc] initWithDelegate:pdel queue:probeQ options:opts];
    (void)dispatch_semaphore_wait(pdel.sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)));
    id pa = getPairingAgent(cm);
    printf("  CBCentralManager state                : %ld (pairingAgent=%s)\n",
           (long)cm.state, pa ? "OK" : "MISSING");
    if (pa) {
        printf("  CBPairingAgent sels (pair/opt/unp/is/upd) : %d/%d/%d/%d/%d\n",
               [pa respondsToSelector:NSSelectorFromString(@"pairPeer:")] ? 1 : 0,
               [pa respondsToSelector:NSSelectorFromString(@"pairPeer:options:")] ? 1 : 0,
               [pa respondsToSelector:NSSelectorFromString(@"unpairPeer:")] ? 1 : 0,
               [pa respondsToSelector:NSSelectorFromString(@"isPeerPaired:")] ? 1 : 0,
               [pa respondsToSelector:NSSelectorFromString(@"updateRegistration")] ? 1 : 0);
    }

    probeBluetoothManagerObjc();

    static MbSessionCtx probeCtx;
    MobileBtApi mb;
    BOOL mbOk = loadMobileBtApi(&mb);
    printf("  MobileBluetooth (dlopen)              : %s (pairingAgent=%s)\n",
           mbOk ? "OK" : "MISSING", (mbOk && mb.pairCreate) ? "OK" : "MISSING");
    if (mbOk) {
        dispatch_queue_t q = dispatch_queue_create("violin-pen-pair-mb-probe", DISPATCH_QUEUE_SERIAL);
        if (mbAttach(&mb, &probeCtx, q, 4.0)) {
            char addr[64] = {0};
            int modBr = 0, modLe = 0;
            int rcBr = -1, rcLe = -1;
            if (mb.getLocalAddr) (void)mb.getLocalAddr(probeCtx.localDev, addr, sizeof(addr));
            if (mb.getModPower) {
                rcBr = mb.getModPower(probeCtx.localDev, 1, &modBr);
                rcLe = mb.getModPower(probeCtx.localDev, 2, &modLe);
            }
            printf("  MobileBluetooth BTSession live        : OK local_bd=%s br=0x%x(rc=%d) le=0x%x(rc=%d)\n",
                   addr[0] ? addr : "unknown", (unsigned)modBr, rcBr, (unsigned)modLe, rcLe);
            if (mb.detach && probeCtx.session) (void)mb.detach(&probeCtx.session);
        }
    }
    fflush(stdout);
    return (stRc == 0) ? 0 : 1;
}

static int runShowPopupAndOptionalScreenshot(NSString *nameOpt,
                                             int batteryOpt,
                                             BOOL chargingOpt,
                                             BOOL chargingExplicit,
                                             BOOL withPowerSource,
                                             int holdSec,
                                             NSString *screenshotPath,
                                             NSString *enginePref,
                                             uint32_t maxWidth,
                                             int delayMs)
{
    KernelStylusTelemetry kt;
    readKernelStylusTelemetry(&kt);

    int useBat = batteryOpt;
    if (useBat < 0) {
        if (kt.batteryPercent >= 0) useBat = kt.batteryPercent;
        else if (kt.dockBatteryPercent >= 0) useBat = kt.dockBatteryPercent;
    }
    BOOL useChg = chargingExplicit ? chargingOpt : (kt.dockCharging ? YES : NO);
    NSString *useName = (nameOpt && nameOpt.length > 0) ? nameOpt : @"Xiaomi Focus Pen Pro";
    NSString *useMac  = (kt.dockMac[0] != '\0') ? [NSString stringWithUTF8String:kt.dockMac] : @"28:CE:15:1C:28:0C";

    ViolinPowerSourceManager *psMgr = nil;
    if (withPowerSource) {
        psMgr = [[ViolinPowerSourceManager alloc] init];
        [psMgr updateWithName:useName mac:useMac battery:useBat charging:useChg];
    }

    ViolinBannerPillManager *pillMgr = [[ViolinBannerPillManager alloc] init];
    BOOL posted = [pillMgr postPillWithTitle:useName battery:useBat charging:useChg reason:"cli-show-popup"];
    int shotRc = VPEN_RC_OK;

    if (screenshotPath && screenshotPath.length > 0) {
        int waitMs = (delayMs >= 0) ? delayMs : 1200;
        pumpRunLoopMs(waitMs);
        shotRc = captureScreenToPng(screenshotPath, enginePref, maxWidth);
    }

    int remMs = (holdSec > 0) ? (holdSec * 1000) : 0;
    if (screenshotPath && screenshotPath.length > 0) {
        int usedMs = (delayMs >= 0) ? delayMs : 1200;
        remMs = (remMs > usedMs) ? (remMs - usedMs) : 0;
    }
    if (remMs > 0) {
        pumpRunLoopMs(remMs);
    }

    [pillMgr invalidate];
    if (psMgr) [psMgr releasePowerSource];
    if (!posted) return VPEN_RC_UNAVAILABLE;
    return shotRc;
}

static void printUsage(void)
{
    printf("Usage: violin-pen-pair <mode> [options]\n"
           "  --probe-api                  Probe MobileGestalt/CoreBluetooth/IOKit/BannerKit/Screenshot APIs\n"
           "  --selftest                   Run pure-C core selftest (26/26) and exit\n"
           "  --power-on                   Ensure bluetoothd BR/EDR + LE power ON via MobileBluetooth\n"
           "  --list-paired                List paired devices (CoreBluetooth + MobileBluetooth fallback)\n"
           "  --scan [sec] [--all] [--uuids]\n"
           "                               Scan BLE/BT devices (default 12s; midpoint UUID fallback)\n"
           "  --pair-mac <AA:BB:CC:DD:EE:FF> [--timeout sec] [--hold sec] [--pair-agent-first] [--unpair-first]\n"
           "  --pair-uuid <UUID> [--timeout sec] [--hold sec] [--pair-agent-first] [--unpair-first]\n"
           "  --pair-auto [--timeout sec] [--hold sec] [--pair-agent-first] [--unpair-first]\n"
           "  --gatt-probe [--pair-mac <MAC> | --pair-uuid <UUID>] [--timeout sec] [--hold sec]\n"
           "                               Connect WITHOUT pairPeer: and dump all GATT services/chars/descriptors\n"
           "  --connect-paired [--pair-mac <MAC> | --pair-uuid <UUID>] [--timeout sec] [--hold sec]\n"
           "                               Persistent-bond direct GATT reconnect + HOGP/BAS/FE12 subscribe & hold (--hold 0 = unlimited)\n"
           "  --daemon [--pair-mac <MAC> | --pair-uuid <UUID>] [--wait-ready sec] [--verbose]\n"
           "                               Resident auto-reconnecting HOGP keeper + live IOPowerSources + native BannerKit top pill\n"
           "  --show-popup [--charging] [--battery <0-100>] [--name \"...\"] [--hold sec] [--no-power-source]\n"
           "                               Post native iPadOS 27 BannerKit Pencil connection/charging pill (combinable with --screenshot)\n"
           "  --screenshot <path.png> [--engine auto|ca|iomfb] [--max-width px] [--delay-ms ms]\n"
           "                               Capture live iPadOS 27 screen to PNG via CARenderServer / IOMobileFramebuffer\n"
           "  --quiet                      Throttle 2A4D HID notification stdout (default in --daemon)\n"
           "  --verbose                    Print every 2A4D HID notification even in --daemon\n"
           "  --wait-ready <sec>           Retry CBCentralManager every 3s until state=5 PoweredOn (0..300s)\n"
           "  --mitm                       Request MITM in pairPeer:options: (default: NO for Legacy Just Works)\n"
           "  --uuids                      Start immediately with explicit service UUIDs\n"
           "  --mb-only                    Skip CoreBluetooth and use MobileBluetooth/bluetoothd directly\n");
}

static BOOL vpenIsQemuBootArgs(void)
{
    char ba[1024];
    size_t sz = sizeof(ba) - 1;
    memset(ba, 0, sizeof(ba));
    if (sysctlbyname("kern.bootargs", ba, &sz, NULL, 0) != 0) {
        return NO;
    }
    ba[sizeof(ba) - 1] = '\0';
    return strstr(ba, "violin_qemu=1") != NULL;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2) {
            printUsage();
            return VPEN_RC_USAGE;
        }
        int mode = VPEN_MODE_PROBE_API;
        BOOL showAll = NO;
        BOOL explicitUuidFirst = NO;
        BOOL pairAgentFirst = NO;
        BOOL unpairFirst = NO;
        BOOL useMitm = NO;
        BOOL mbOnly = NO;
        BOOL gattProbe = NO;
        BOOL connectPaired = NO;
        BOOL daemonMode = NO;
        BOOL quietMode = NO;
        BOOL verboseMode = NO;
        BOOL holdExplicit = NO;
        BOOL showPopup = NO;
        BOOL popupCharging = NO;
        BOOL popupChargingExplicit = NO;
        BOOL popupWithPowerSource = YES;
        int popupBattery = -1;
        NSString *popupName = nil;
        NSString *screenshotPath = nil;
        NSString *screenshotEngine = @"auto";
        uint32_t screenshotMaxWidth = 0u;
        int screenshotDelayMs = -1;
        int timeoutSec = 15;
        int holdSec = 4;
        int waitReadySec = 0;
        uint8_t targetMac[6];
        BOOL hasMac = NO;
        NSString *targetUuid = nil;

        for (int i = 1; i < argc; ++i) {
            if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
                printUsage();
                return VPEN_RC_OK;
            } else if (strcmp(argv[i], "--selftest") == 0) {
                uint32_t stPass = 0u;
                int stRc = vpen_pair_core_selftest(&stPass);
                printf("Core selftest %s (%u/26)\n", (stRc == 0) ? "PASS" : "FAIL", stPass);
                fflush(stdout);
                return (stRc == 0) ? VPEN_RC_OK : VPEN_RC_UNAVAILABLE;
            } else if (strcmp(argv[i], "--probe-api") == 0) {
                return runProbeApi();
            } else if (strcmp(argv[i], "--show-popup") == 0) {
                showPopup = YES;
                if (mode == VPEN_MODE_PROBE_API) mode = VPEN_MODE_SHOW_POPUP;
            } else if (strcmp(argv[i], "--charging") == 0) {
                popupCharging = YES;
                popupChargingExplicit = YES;
            } else if (strcmp(argv[i], "--no-charging") == 0) {
                popupCharging = NO;
                popupChargingExplicit = YES;
            } else if (strcmp(argv[i], "--no-power-source") == 0) {
                popupWithPowerSource = NO;
            } else if (strcmp(argv[i], "--with-power-source") == 0) {
                popupWithPowerSource = YES;
            } else if (strcmp(argv[i], "--battery") == 0 && i + 1 < argc) {
                popupBattery = vpen_clamp_battery_pct(atoi(argv[++i]));
            } else if (strcmp(argv[i], "--name") == 0 && i + 1 < argc) {
                popupName = [NSString stringWithUTF8String:argv[++i]];
            } else if (strcmp(argv[i], "--screenshot") == 0 && i + 1 < argc) {
                screenshotPath = [NSString stringWithUTF8String:argv[++i]];
                if (mode == VPEN_MODE_PROBE_API) mode = VPEN_MODE_SCREENSHOT;
            } else if (strcmp(argv[i], "--engine") == 0 && i + 1 < argc) {
                screenshotEngine = [NSString stringWithUTF8String:argv[++i]];
            } else if (strcmp(argv[i], "--max-width") == 0 && i + 1 < argc) {
                int mw = atoi(argv[++i]);
                if (mw > 0 && mw <= 16384) screenshotMaxWidth = (uint32_t)mw;
            } else if (strcmp(argv[i], "--delay-ms") == 0 && i + 1 < argc) {
                screenshotDelayMs = atoi(argv[++i]);
            } else if (strcmp(argv[i], "--power-on") == 0) {
                mode = VPEN_MODE_POWER_ON;
                mbOnly = YES;
            } else if (strcmp(argv[i], "--list-paired") == 0) {
                mode = VPEN_MODE_LIST_PAIRED;
                timeoutSec = 8;
            } else if (strcmp(argv[i], "--scan") == 0) {
                mode = VPEN_MODE_SCAN;
                timeoutSec = 12;
                if (i + 1 < argc && argv[i + 1][0] != '-') timeoutSec = atoi(argv[++i]);
            } else if (strcmp(argv[i], "--all") == 0) {
                showAll = YES;
            } else if (strcmp(argv[i], "--uuids") == 0) {
                explicitUuidFirst = YES;
            } else if (strcmp(argv[i], "--pair-agent-first") == 0) {
                pairAgentFirst = YES;
            } else if (strcmp(argv[i], "--unpair-first") == 0) {
                unpairFirst = YES;
            } else if (strcmp(argv[i], "--mitm") == 0) {
                useMitm = YES;
            } else if (strcmp(argv[i], "--wait-ready") == 0 && i + 1 < argc) {
                waitReadySec = atoi(argv[++i]);
            } else if (strcmp(argv[i], "--mb-only") == 0) {
                mbOnly = YES;
            } else if (strcmp(argv[i], "--pair-mac") == 0 && i + 1 < argc) {
                mode = VPEN_MODE_PAIR_MAC;
                if (!vpen_parse_mac_str(argv[++i], targetMac)) {
                    fprintf(stderr, "Invalid MAC address: %s\n", argv[i]);
                    return VPEN_RC_USAGE;
                }
                hasMac = YES;
                timeoutSec = 20;
            } else if (strcmp(argv[i], "--pair-uuid") == 0 && i + 1 < argc) {
                mode = VPEN_MODE_PAIR_UUID;
                targetUuid = [NSString stringWithUTF8String:argv[++i]];
                timeoutSec = 20;
            } else if (strcmp(argv[i], "--pair-auto") == 0) {
                mode = VPEN_MODE_PAIR_AUTO;
                timeoutSec = 20;
            } else if (strcmp(argv[i], "--gatt-probe") == 0) {
                gattProbe = YES;
                if (mode == VPEN_MODE_PROBE_API) mode = VPEN_MODE_GATT_PROBE;
                if (timeoutSec < 20) timeoutSec = 20;
            } else if (strcmp(argv[i], "--connect-paired") == 0) {
                connectPaired = YES;
                if (mode == VPEN_MODE_PROBE_API) mode = VPEN_MODE_CONNECT_PAIRED;
                if (timeoutSec < 20) timeoutSec = 20;
            } else if (strcmp(argv[i], "--daemon") == 0) {
                daemonMode = YES;
                connectPaired = YES;
                if (mode == VPEN_MODE_PROBE_API) mode = VPEN_MODE_CONNECT_PAIRED;
                if (timeoutSec < 20) timeoutSec = 20;
            } else if (strcmp(argv[i], "--quiet") == 0) {
                quietMode = YES;
            } else if (strcmp(argv[i], "--verbose") == 0) {
                verboseMode = YES;
            } else if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
                timeoutSec = atoi(argv[++i]);
            } else if (strcmp(argv[i], "--hold") == 0 && i + 1 < argc) {
                holdSec = atoi(argv[++i]);
                holdExplicit = YES;
            } else {
                fprintf(stderr, "Unknown argument: %s\n", argv[i]);
                printUsage();
                return VPEN_RC_USAGE;
            }
        }
        if (daemonMode && vpenIsQemuBootArgs()) {
            fprintf(stdout, "[pen-pair] qemu detected (violin_qemu=1) -> clean exit(0)\n");
            fflush(stdout);
            return 0;
        }
        if (showPopup) {
            int popHold = holdExplicit ? holdSec : (screenshotPath ? 2 : 5);
            return runShowPopupAndOptionalScreenshot(popupName, popupBattery, popupCharging,
                                                     popupChargingExplicit, popupWithPowerSource,
                                                     popHold, screenshotPath, screenshotEngine,
                                                     screenshotMaxWidth, screenshotDelayMs);
        }
        if (screenshotPath && !connectPaired && !daemonMode && !gattProbe) {
            if (screenshotDelayMs > 0) pumpRunLoopMs(screenshotDelayMs);
            return captureScreenToPng(screenshotPath, screenshotEngine, screenshotMaxWidth);
        }
        if (connectPaired) {
            mode = VPEN_MODE_CONNECT_PAIRED;
        } else if (gattProbe) {
            mode = VPEN_MODE_GATT_PROBE;
        }
        if (timeoutSec < 2) timeoutSec = 2;
        if (timeoutSec > 120) timeoutSec = 120;
        holdSec = vpen_normalize_hold_sec(holdSec, holdExplicit ? true : false, mode, daemonMode ? true : false);
        if (waitReadySec < 0) waitReadySec = 0;
        if (waitReadySec > 300) waitReadySec = 300;

        if (mbOnly) {
            return runMobileBtAction(mode, hasMac ? targetMac : NULL, timeoutSec);
        }

        ViolinPenPairController *ctrl = [[ViolinPenPairController alloc] init];
        ctrl.mode = mode;
        ctrl.timeoutSec = timeoutSec;
        ctrl.holdSec = holdSec;
        ctrl.daemonMode = daemonMode;
        ctrl.quietMode = verboseMode ? NO : (quietMode || daemonMode);
        ctrl.showAll = showAll;
        ctrl.explicitUuidFirst = explicitUuidFirst;
        ctrl.pairAgentFirst = pairAgentFirst;
        ctrl.unpairFirst = unpairFirst;
        ctrl.useMitm = useMitm;
        ctrl.waitReadySec = waitReadySec;
        ctrl.targetUuid = targetUuid;
        if (hasMac) [ctrl setTargetMacBytes:targetMac];

        signal(SIGINT, SIG_IGN);
        signal(SIGTERM, SIG_IGN);
        dispatch_source_t sigIntSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0,
                                                             dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0));
        dispatch_source_t sigTermSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0,
                                                              dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0));
        if (sigIntSrc) {
            dispatch_source_set_event_handler(sigIntSrc, ^{ [ctrl requestShutdown:SIGINT]; });
            dispatch_resume(sigIntSrc);
        }
        if (sigTermSrc) {
            dispatch_source_set_event_handler(sigTermSrc, ^{ [ctrl requestShutdown:SIGTERM]; });
            dispatch_resume(sigTermSrc);
        }

        [ctrl start];

        BOOL infHold = vpen_is_infinite_hold(holdSec, daemonMode ? true : false) ? YES : NO;
        dispatch_time_t deadline = DISPATCH_TIME_FOREVER;
        if (!infHold) {
            int totalWait = waitReadySec + timeoutSec +
                ((mode == VPEN_MODE_PAIR_MAC || mode == VPEN_MODE_PAIR_UUID ||
                  mode == VPEN_MODE_PAIR_AUTO || mode == VPEN_MODE_GATT_PROBE ||
                  mode == VPEN_MODE_CONNECT_PAIRED) ? holdSec : 0);
            deadline = dispatch_time(DISPATCH_TIME_NOW, (int64_t)totalWait * (int64_t)NSEC_PER_SEC);
        }
        (void)dispatch_semaphore_wait(ctrl.doneSem, deadline);
        if (sigIntSrc) dispatch_source_cancel(sigIntSrc);
        if (sigTermSrc) dispatch_source_cancel(sigTermSrc);

        __block BOOL needFallback = NO;
        __block BOOL completed = NO;
        __block int compRc = 0;
        __block uint32_t discCount = 0u, uniqCount = 0u, candCount = 0u, ntfSub = 0u, gattVals = 0u;
        __block BOOL didConn = NO, pairedOk = NO;
        __block double elapsed = 0.0;
        dispatch_sync(ctrl.cbQueue, ^{
            [ctrl stopScanSafely];
            needFallback = ctrl.needMobileBtFallback;
            completed = ctrl.done;
            compRc = ctrl.exitCode;
            discCount = ctrl.discoveredCount;
            uniqCount = (uint32_t)ctrl.seenSigByUuid.count;
            candCount = ctrl.candidateCount;
            ntfSub = ctrl.gattNotifySubCount;
            gattVals = ctrl.gattValueUpdateCount;
            didConn = ctrl.didConnect;
            pairedOk = ctrl.pairedOk;
            elapsed = monotonicSec() - ctrl.startTime;
        });

        if (needFallback) {
            return runMobileBtAction(mode, hasMac ? targetMac : NULL, timeoutSec);
        }

        int finalRc = vpen_compute_exit_code(mode, completed ? true : false, compRc);
        printf("[cb] finished elapsed=%.2fs discovered=%u unique=%u candidates=%u connected=%d paired=%d gatt_sub=%u gatt_val=%u done=%d rc=%d\n",
               elapsed, discCount, uniqCount, candCount,
               didConn ? 1 : 0, pairedOk ? 1 : 0, ntfSub, gattVals, completed ? 1 : 0, finalRc);
        fflush(stdout);
        return finalRc;
    }
}
