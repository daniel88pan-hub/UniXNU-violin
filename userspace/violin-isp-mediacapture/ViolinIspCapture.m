// SPDX-License-Identifier: BSD-2-Clause-Patent
/*
 * ViolinIspCapture.m — Native iPadOS 27.0.1 (24A446) J820 /System/Library/MediaCapture/ISP.mediacapture
 * HAL plugin for Xiaomi Pad 7S Pro (violin / O81A / XRING O1).
 *
 * Loaded natively by /usr/libexec/cameracaptured (CMCapture.framework!ProbeCameraDriverService:
 * "AppleCamera" -> "/System/Library/MediaCapture/ISP.mediacapture" -> "ISPCaptureDeviceCreate").
 *
 * Architecture & Hard Invariants:
 *   1. ZERO static PrivateFrameworks links (CoreMedia, CMCaptureDevice, CMImaging, IOKit,
 *      VideoToolbox, VCPHEVC.videocodec are resolved via dlopen/dlsym at runtime).
 *   2. Exact 24A446 arm64e CoreMedia & CMCapture PAC discriminators (15/15 binary-verified).
 *   3. Exact J820 2-stream layout:
 *        - Stream 0: PortTypeBack           (DefaultSensorID 0x0405, Rear S5KJN1)
 *        - Stream 1: PortTypeFrontSuperWide (DefaultSensorID 0x0814, Front OV32D)
 *   4. Connects to IOKit "AppleCamera" / "AppleCameraUserClient" (stock-entitled in 24A446
 *      cameracaptured — ZERO kernel sandbox bypass!) and maps the 'XRC3' 4-slot shared NV12 ring.
 *   5. STRICTLY FAIL-CLOSED / ZERO FAKE CAMERA: delivers ONLY real hardware XRING O1 ISP NV12
 *      frames (write_seq > 0) passing odd/even seqlock verification. If write_seq == 0 or hardware
 *      is unavailable, returns NULL (never synthesizes color bars or fake frames!).
 */
#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <IOSurface/IOSurfaceRef.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include <os/log.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>
#if __has_include(<ptrauth.h>)
#include <ptrauth.h>
#endif

#include "XringCameraRingAbi.h"
#include "XringCameraXferCore.h"

/* Wave 3.42 diagnostic trace selector on AppleCameraUserClient (applecam@1.1) */
#ifndef XRING_CAM_SEL_LOG_TRACE
#define XRING_CAM_SEL_LOG_TRACE 4u
#endif
#ifndef XRING_CAM_TRACE_MAX_BYTES
#define XRING_CAM_TRACE_MAX_BYTES 128u
#endif

#if __has_feature(ptrauth_calls)
#define VCAM_PA_DATA(disc) __ptrauth(ptrauth_key_process_independent_data, 1, disc)
#define VCAM_PA_FUNC(disc) __ptrauth(ptrauth_key_function_pointer, 1, disc)
#else
#define VCAM_PA_DATA(disc)
#define VCAM_PA_FUNC(disc)
#endif

/* ============================================================================
 * Exact iPadOS 27.0.1 (24A446) CoreMedia / CMCapture arm64e vtable ABI
 * Independently verified against 24A446 DSC (CoreMedia 0x18ee1b000, CMCapture 0x1b0404000):
 *   CMBaseVTable.baseClass       : DA, addrDiv=1, disc=0xb911
 *   CMBaseClass.invalidate (+18) : IA, addrDiv=1, disc=0x3af8
 *   CMBaseClass.finalize   (+20) : IA, addrDiv=1, disc=0x5680
 *   CMBaseClass.copyDebug  (+28) : IA, addrDiv=1, disc=0xf18e
 *   CMBaseClass.copyProp   (+30) : IA, addrDiv=1, disc=0x9725
 *   CMBaseClass.setProp    (+38) : IA, addrDiv=1, disc=0x2724
 *   FigCaptureDeviceVTable       : DA, addrDiv=1, disc=0xe0cc
 *     +0x08 copySyncGroup        : IA, addrDiv=1, disc=0x14b9
 *     +0x10 requestControl       : IA, addrDiv=1, disc=0x0d64
 *     +0x18 relinquishControl    : IA, addrDiv=1, disc=0x8abf
 *   FigCaptureStreamVTable       : DA, addrDiv=1, disc=0x49c6
 *     +0x08 start                : IA, addrDiv=1, disc=0x0d9f
 *     +0x10 stop                 : IA, addrDiv=1, disc=0x82f5
 *     +0x18 addAttachments       : IA, addrDiv=1, disc=0xd980
 *     +0x20 v3Prepare            : IA, addrDiv=1, disc=0x1c5f
 * ============================================================================ */

typedef CFTypeRef VCamBaseObjectRef;

typedef struct {
    uint64_t version;
    size_t derivedStorageSize;
    void *reserved;
    void (* VCAM_PA_FUNC(0x3af8) invalidate)(VCamBaseObjectRef obj);
    void (* VCAM_PA_FUNC(0x5680) finalize)(VCamBaseObjectRef obj);
    CFStringRef (* VCAM_PA_FUNC(0xf18e) copyDebugDescription)(VCamBaseObjectRef obj);
    OSStatus (* VCAM_PA_FUNC(0x9725) copyProperty)(VCamBaseObjectRef obj, CFStringRef key, CFAllocatorRef alloc, void *valueOut);
    OSStatus (* VCAM_PA_FUNC(0x2724) setProperty)(VCamBaseObjectRef obj, CFStringRef key, CFTypeRef value);
} VCamCMBaseClass;

typedef struct {
    uint64_t version;
    OSStatus (* VCAM_PA_FUNC(0x14b9) copySynchronizedStreamsGroupForStreams)(VCamBaseObjectRef dev, CFArrayRef streams, CFTypeRef *groupOut);
    OSStatus (* VCAM_PA_FUNC(0x0d64) requestControlOfStreams)(VCamBaseObjectRef dev, CFArrayRef streams, CFDictionaryRef options);
    OSStatus (* VCAM_PA_FUNC(0x8abf) relinquishControlOfStreams)(VCamBaseObjectRef dev, CFArrayRef streams, CFDictionaryRef options);
} VCamFigCaptureDeviceClass;

typedef struct {
    uint64_t version;
    const VCamCMBaseClass * VCAM_PA_DATA(0xb911) baseClass;
    const VCamFigCaptureDeviceClass * VCAM_PA_DATA(0xe0cc) device;
} VCamFigCaptureDeviceVTable;

typedef struct {
    uint64_t version;
    OSStatus (* VCAM_PA_FUNC(0x0d9f) start)(VCamBaseObjectRef stream);
    OSStatus (* VCAM_PA_FUNC(0x82f5) stop)(VCamBaseObjectRef stream);
    OSStatus (* VCAM_PA_FUNC(0xd980) addAttachments)(VCamBaseObjectRef stream, CMSampleBufferRef sampleBuffer, CFDictionaryRef options);
    OSStatus (* VCAM_PA_FUNC(0x1c5f) v3Prepare)(VCamBaseObjectRef stream);
} VCamFigCaptureStreamClass;

typedef struct {
    uint64_t version;
    const VCamCMBaseClass * VCAM_PA_DATA(0xb911) baseClass;
    const VCamFigCaptureStreamClass * VCAM_PA_DATA(0x49c6) stream;
} VCamFigCaptureStreamVTable;

/* Exact block signatures verified from 24A446 CMCapture.framework */
typedef void (^VCamPixelBufferHandler)(CVPixelBufferRef pixelBuffer, CMTime pts);
typedef void (^VCamSampleBufferHandler)(CMSampleBufferRef sampleBuffer);

enum {
    kVCamErrNotSupported = -12782, /* kFigBaseObjectError_PropertyNotSupported */
    kVCamErrParam        = -12780, /* kFigBaseObjectError_ParamErr */
    kVCamErrInvalidated  = -12785, /* kFigBaseObjectError_Invalidated */
};

/* ============================================================================
 * Runtime Logging & Dynamic Framework Resolution (0 static PrivateFrameworks)
 * ============================================================================ */
typedef OSStatus (*fn_CMDerivedObjectCreate)(CFAllocatorRef, const void *, CFTypeID, CFTypeRef *);
typedef void *(*fn_CMBaseObjectGetDerivedStorage)(CFTypeRef);
typedef CFTypeRef (*fn_CMNotificationCenterGetDefaultLocalCenter)(void);
typedef OSStatus (*fn_CMNotificationCenterPostNotification)(CFTypeRef, CFStringRef, const void *, CFDictionaryRef);
typedef CFTypeID (*fn_GetClassID)(void);
typedef int (*fn_IOConnectCallScalarMethod)(uint32_t, uint32_t, const uint64_t *, uint32_t, uint64_t *, uint32_t *);
typedef int (*fn_IOConnectCallStructMethod)(uint32_t, uint32_t, const void *, size_t, void *, size_t *);

static fn_CMDerivedObjectCreate gCMDerivedObjectCreate;
static fn_CMBaseObjectGetDerivedStorage gCMBaseObjectGetDerivedStorage;
static fn_CMNotificationCenterGetDefaultLocalCenter gCMNotifCenter;
static fn_CMNotificationCenterPostNotification gCMNotifPost;
static fn_GetClassID gDeviceClassID;
static fn_GetClassID gStreamClassID;

static os_log_t gLog;
static os_unfair_lock gUnknownKeyLock = OS_UNFAIR_LOCK_INIT;
static NSMutableSet<NSString *> *gLoggedUnknownKeys;

/* Lock-free atomic COM4 trace bridge + early startup FIFO (flushed once AppleCamera opens) */
static uint32_t gTraceConn = 0u;
static fn_IOConnectCallStructMethod gTraceCallStruct = NULL;
static os_unfair_lock gEarlyTraceLock = OS_UNFAIR_LOCK_INIT;
#define VCAM_EARLY_TRACE_CAP 24u
static char gEarlyTraces[VCAM_EARLY_TRACE_CAP][XRING_CAM_TRACE_MAX_BYTES];
static uint32_t gEarlyTraceCount = 0u;
static bool gEarlyTraceFlushed = false;
static uint32_t gFileLogBytes = 0u;

static void vcam_send_kernel_trace(const char *msg)
{
    if (!msg || msg[0] == '\0') return;
    static _Thread_local bool sInTrace = false;
    if (sInTrace) return;
    uint32_t conn = __atomic_load_n(&gTraceConn, __ATOMIC_ACQUIRE);
    if (conn == 0u) return;
    fn_IOConnectCallStructMethod fn = __atomic_load_n(&gTraceCallStruct, __ATOMIC_ACQUIRE);
    if (!fn) return;
    char wire[XRING_CAM_TRACE_MAX_BYTES];
    size_t len = strnlen(msg, XRING_CAM_TRACE_MAX_BYTES - 1u);
    memcpy(wire, msg, len);
    wire[len] = '\0';
    sInTrace = true;
    (void)fn(conn, XRING_CAM_SEL_LOG_TRACE, wire, len + 1u, NULL, NULL);
    sInTrace = false;
}

static void vcam_flush_early_traces(void)
{
    char local[VCAM_EARLY_TRACE_CAP][XRING_CAM_TRACE_MAX_BYTES];
    uint32_t n = 0u;
    os_unfair_lock_lock(&gEarlyTraceLock);
    if (!gEarlyTraceFlushed && gEarlyTraceCount > 0u) {
        n = gEarlyTraceCount;
        if (n > VCAM_EARLY_TRACE_CAP) n = VCAM_EARLY_TRACE_CAP;
        memcpy(local, gEarlyTraces, (size_t)n * XRING_CAM_TRACE_MAX_BYTES);
        gEarlyTraceCount = 0u;
        gEarlyTraceFlushed = true;
    } else {
        gEarlyTraceFlushed = true;
    }
    os_unfair_lock_unlock(&gEarlyTraceLock);
    for (uint32_t i = 0u; i < n; ++i) {
        vcam_send_kernel_trace(local[i]);
    }
}

static void vcam_append_tmp_log(const char *msg)
{
    if (!msg || msg[0] == '\0') return;
    if (__atomic_load_n(&gFileLogBytes, __ATOMIC_RELAXED) >= (256u * 1024u)) return;
    int fd = open("/tmp/violin-isp-stage3.log", O_CREAT | O_WRONLY | O_APPEND, 0644);
    if (fd < 0) return;
    char line[256];
    int n = snprintf(line, sizeof(line), "[violin-isp-v2] %.220s\n", msg);
    if (n > 0) {
        size_t wn = (size_t)n < sizeof(line) ? (size_t)n : (sizeof(line) - 1u);
        ssize_t wrote = write(fd, line, wn);
        if (wrote > 0) {
            (void)__atomic_add_fetch(&gFileLogBytes, (uint32_t)wrote, __ATOMIC_RELAXED);
        }
    }
    (void)close(fd);
}

static void vcam_log(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void vcam_log(const char *fmt, ...)
{
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (gLog) {
        os_log_error(gLog, "[violin-camera-hal] %{public}s", buf);
    }
    vcam_append_tmp_log(buf);
    if (__atomic_load_n(&gTraceConn, __ATOMIC_ACQUIRE) != 0u) {
        vcam_send_kernel_trace(buf);
    } else {
        os_unfair_lock_lock(&gEarlyTraceLock);
        if (!gEarlyTraceFlushed && gEarlyTraceCount < VCAM_EARLY_TRACE_CAP) {
            size_t len = strnlen(buf, XRING_CAM_TRACE_MAX_BYTES - 1u);
            memcpy(gEarlyTraces[gEarlyTraceCount], buf, len);
            gEarlyTraces[gEarlyTraceCount][len] = '\0';
            gEarlyTraceCount++;
        }
        os_unfair_lock_unlock(&gEarlyTraceLock);
    }
}

static void vcam_log_unknown_prop(const char *who, const char *op, CFStringRef key)
{
    if (!key) return;
    NSString *tag = [NSString stringWithFormat:@"%s.%s.%@", who, op, (__bridge NSString *)key];
    bool first = false;
    os_unfair_lock_lock(&gUnknownKeyLock);
    if (!gLoggedUnknownKeys) {
        gLoggedUnknownKeys = [NSMutableSet set];
    }
    if (![gLoggedUnknownKeys containsObject:tag]) {
        [gLoggedUnknownKeys addObject:tag];
        first = true;
    }
    os_unfair_lock_unlock(&gUnknownKeyLock);
    if (first) {
        vcam_log("%s %s unhandled key=%s", who, op, ((__bridge NSString *)key).UTF8String ?: "?");
    }
}

/* Compact deduped trace for first N distinct queried keys (proves exact property traffic after ISPCaptureDeviceCreate) */
static bool vcam_dedup_tag(NSString *tag, uint32_t *catCount, uint32_t maxCat)
{
    if (!tag || !catCount) return false;
    static os_unfair_lock sTagLock = OS_UNFAIR_LOCK_INIT;
    static NSMutableSet<NSString *> *sTags = nil;
    bool fresh = false;
    os_unfair_lock_lock(&sTagLock);
    if (!sTags) sTags = [NSMutableSet set];
    if (*catCount < maxCat && ![sTags containsObject:tag]) {
        [sTags addObject:tag];
        (*catCount)++;
        fresh = true;
    }
    os_unfair_lock_unlock(&sTagLock);
    return fresh;
}

static bool vcam_resolve_symbols(void)
{
    static dispatch_once_t once;
    static bool ok = false;
    dispatch_once(&once, ^{
        gLog = os_log_create("org.unixnu.violin.camera", "isp");
        void *cm = dlopen("/System/Library/Frameworks/CoreMedia.framework/CoreMedia", RTLD_LAZY | RTLD_LOCAL);
        void *cd = dlopen("/System/Library/PrivateFrameworks/CMCaptureDevice.framework/CMCaptureDevice", RTLD_LAZY | RTLD_LOCAL);
        gCMDerivedObjectCreate = (fn_CMDerivedObjectCreate)dlsym(cm ? cm : RTLD_DEFAULT, "CMDerivedObjectCreate");
        gCMBaseObjectGetDerivedStorage = (fn_CMBaseObjectGetDerivedStorage)dlsym(cm ? cm : RTLD_DEFAULT, "CMBaseObjectGetDerivedStorage");
        gCMNotifCenter = (fn_CMNotificationCenterGetDefaultLocalCenter)dlsym(cm ? cm : RTLD_DEFAULT, "CMNotificationCenterGetDefaultLocalCenter");
        gCMNotifPost = (fn_CMNotificationCenterPostNotification)dlsym(cm ? cm : RTLD_DEFAULT, "CMNotificationCenterPostNotification");
        gDeviceClassID = (fn_GetClassID)dlsym(cd ? cd : RTLD_DEFAULT, "FigCaptureDeviceGetClassID");
        gStreamClassID = (fn_GetClassID)dlsym(cd ? cd : RTLD_DEFAULT, "FigCaptureStreamGetClassID");
        ok = (gCMDerivedObjectCreate && gCMBaseObjectGetDerivedStorage && gDeviceClassID && gStreamClassID);
        vcam_log("resolve_symbols ok=%d cm=%d cd=%d create=%d storage=%d devID=%d strmID=%d",
                 ok ? 1 : 0, cm != NULL, cd != NULL,
                 gCMDerivedObjectCreate != NULL, gCMBaseObjectGetDerivedStorage != NULL,
                 gDeviceClassID != NULL, gStreamClassID != NULL);
    });
    return ok;
}

static NSDictionary *vcam_prop_desc(NSString *type, NSString *rw)
{
    return @{ @"PropertyType": type, @"ReadWriteStatus": rw };
}

/* ============================================================================
 * Live AppleCamera / AppleCameraUserClient + XRC3 Shared NV12 Ring Bridge
 * STRICTLY FAIL-CLOSED: zero fake frames when kernel service or write_seq==0!
 * ============================================================================ */
static os_unfair_lock gHwLock = OS_UNFAIR_LOCK_INIT;
static void *gHwOwner = NULL;
static uint32_t gHwConn = 0u;
static const uint8_t *gHwRingBase = NULL;
static size_t gHwRingSize = 0u;
static uint32_t gHwSensor = UINT32_MAX;
static fn_IOConnectCallScalarMethod gHwCallScalar = NULL;
static uint64_t gHwNoFrameDrops = 0ULL;
static uint64_t gHwTornDrops = 0ULL;

static bool vcam_hw_ensure_open_locked(void)
{
    if (gHwConn != 0u && gHwRingBase != NULL && gHwCallScalar != NULL) return true;
    void *h = RTLD_DEFAULT;
    if (!dlsym(h, "IOServiceOpen")) {
        h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (!h) {
            static unsigned sErr = 0u;
            if (sErr++ < 3u) vcam_log("hw: IOKit unavailable");
            return false;
        }
    }
    typedef CFMutableDictionaryRef (*fn_match)(const char *);
    typedef uint32_t (*fn_getsvc)(uint32_t, CFDictionaryRef);
    typedef int (*fn_open)(uint32_t, uint32_t, uint32_t, uint32_t *);
    typedef int (*fn_close)(uint32_t);
    typedef int (*fn_release)(uint32_t);
    typedef int (*fn_map)(uint32_t, uint32_t, uint32_t, uintptr_t *, size_t *, uint32_t);
    fn_match pMatch = (fn_match)dlsym(h, "IOServiceMatching");
    fn_getsvc pGet = (fn_getsvc)dlsym(h, "IOServiceGetMatchingService");
    fn_open pOpen = (fn_open)dlsym(h, "IOServiceOpen");
    fn_close pClose = (fn_close)dlsym(h, "IOServiceClose");
    fn_release pRelease = (fn_release)dlsym(h, "IOObjectRelease");
    fn_map pMap = (fn_map)dlsym(h, "IOConnectMapMemory");
    gHwCallScalar = (fn_IOConnectCallScalarMethod)dlsym(h, "IOConnectCallScalarMethod");
    fn_IOConnectCallStructMethod pCallStruct = (fn_IOConnectCallStructMethod)dlsym(h, "IOConnectCallStructMethod");
    if (!pMatch || !pGet || !pOpen || !pClose || !pRelease || !pMap || !gHwCallScalar) {
        vcam_log("hw: missing IOKit symbols");
        return false;
    }
    uint32_t svc = pGet(0u, pMatch(XRING_CAM_IOKIT_SERVICE_NAME));
    if (!svc) {
        static unsigned sNoSvc = 0u;
        if (sNoSvc++ < 4u) vcam_log("hw: IOKit service '%s' not published", XRING_CAM_IOKIT_SERVICE_NAME);
        return false;
    }
    uint32_t conn = 0u;
    int err = pOpen(svc, mach_task_self(), 0u, &conn);
    (void)pRelease(svc);
    if (err != 0 || conn == 0u) {
        static unsigned sOpenErr = 0u;
        if (sOpenErr++ < 4u) vcam_log("hw: IOServiceOpen('%s') failed rc=0x%x", XRING_CAM_IOKIT_SERVICE_NAME, (unsigned)err);
        return false;
    }
    uintptr_t addr = 0;
    size_t sz = 0;
    err = pMap(conn, 0u, mach_task_self(), &addr, &sz, 1u /* kIOMapAnywhere */);
    if (err != 0 || addr == 0 || sz < (size_t)XRING_CAM_RING_HEADER_BYTES) {
        vcam_log("hw: IOConnectMapMemory(0) failed rc=0x%x sz=%zu", (unsigned)err, sz);
        (void)pClose(conn);
        return false;
    }
    gHwConn = conn;
    gHwRingBase = (const uint8_t *)addr;
    gHwRingSize = sz;
    if (pCallStruct) {
        __atomic_store_n(&gTraceCallStruct, pCallStruct, __ATOMIC_RELEASE);
        __atomic_store_n(&gTraceConn, conn, __ATOMIC_RELEASE);
    }
    vcam_log("hw: connected '%s' -> '%s' ring=%p sz=%zu trace=%d",
             XRING_CAM_IOKIT_SERVICE_NAME, XRING_CAM_IOKIT_USERCLIENT_NAME,
             gHwRingBase, gHwRingSize, pCallStruct ? 1 : 0);
    return true;
}

/* Fail-closed eager open+map probe at ISPCaptureDeviceCreate time:
 * Connects AppleCameraUserClient + maps XRC3 WITHOUT calling StartStream
 * (hardware stays idle, write_seq remains 0, zero fake frames). */
static void vcam_hw_probe_open_once(void)
{
    os_unfair_lock_lock(&gHwLock);
    bool ok = vcam_hw_ensure_open_locked();
    os_unfair_lock_unlock(&gHwLock);
    if (ok) {
        vcam_flush_early_traces();
    }
}

static bool vcam_hw_ensure_started_locked(void *owner, uint32_t sensorId, uint32_t reqW, uint32_t reqH, uint32_t reqFps)
{
    if (!vcam_hw_ensure_open_locked()) return false;
    /* Key active hardware streaming on sensorId + valid XRC3 header (NOT per-output reqW/reqH):
     * xring_cam_ring_read_latest_nv12() scales any ring geometry to any Primary/Secondary/Still output
     * without thrashing XRING_CAM_SEL_START_STREAM across outputs or shutter ticks. */
    if (gHwSensor == sensorId &&
        xring_cam_ring_header_valid((const XringCamSharedRingHeader *)gHwRingBase, gHwRingSize)) {
        gHwOwner = owner;
        return true;
    }
    if (gHwSensor != UINT32_MAX && gHwSensor != sensorId) {
        /* Cleanly stop previous sensor before switching Rear <-> Front */
        (void)gHwCallScalar(gHwConn, XRING_CAM_SEL_STOP_STREAM, NULL, 0u, NULL, NULL);
        gHwSensor = UINT32_MAX;
        gHwOwner = NULL;
    }
    uint64_t inArgs[4] = { (uint64_t)sensorId, (uint64_t)reqW, (uint64_t)reqH, (uint64_t)reqFps };
    uint64_t outArgs[6] = {0};
    uint32_t outCnt = 6u;
    int err = gHwCallScalar(gHwConn, XRING_CAM_SEL_START_STREAM, inArgs, 4u, outArgs, &outCnt);
    if (err != 0) {
        static unsigned sStartErr = 0u;
        if (sStartErr++ < 8u) {
            vcam_log("hw: StartStream(sensor=%u %ux%u@%u) failed rc=0x%x (fail-closed)",
                     sensorId, reqW, reqH, reqFps, (unsigned)err);
        }
        gHwSensor = UINT32_MAX;
        return false;
    }
    if (!xring_cam_ring_header_valid((const XringCamSharedRingHeader *)gHwRingBase, gHwRingSize)) {
        vcam_log("hw: XRC3 header invalid after StartStream (fail-closed)");
        (void)gHwCallScalar(gHwConn, XRING_CAM_SEL_STOP_STREAM, NULL, 0u, NULL, NULL);
        gHwSensor = UINT32_MAX;
        return false;
    }
    gHwSensor = sensorId;
    gHwOwner = owner;
    vcam_log("hw: StartStream OK sensor=%u actual=%llux%llu y_stride=%llu uv_off=%llu slots=%llu",
             sensorId,
             (unsigned long long)outArgs[0], (unsigned long long)outArgs[1],
             (unsigned long long)outArgs[2], (unsigned long long)outArgs[4],
             (unsigned long long)outArgs[5]);
    return true;
}

static void vcam_hw_release_owner(void *owner)
{
    os_unfair_lock_lock(&gHwLock);
    if (gHwOwner == owner && gHwConn != 0u && gHwCallScalar != NULL) {
        (void)gHwCallScalar(gHwConn, XRING_CAM_SEL_STOP_STREAM, NULL, 0u, NULL, NULL);
        gHwOwner = NULL;
        gHwSensor = UINT32_MAX;
        vcam_log("hw: StopStream completed");
    }
    os_unfair_lock_unlock(&gHwLock);
}

/* ============================================================================
 * Exact 24A446 J820 FigCaptureStream Format Tables
 * Extracted directly from /System/Library/PrivateFrameworks/CMCapture.framework/J820/AVCaptureSession.plist
 * ============================================================================ */
typedef struct {
    int32_t sensorW;
    int32_t sensorH;
    int32_t maxFps;
    uint8_t binned;
    uint8_t sifr;
    uint8_t sifrBin;
    uint8_t afSystem;
} VCamJ820FormatSpec;

/* Rear (PortTypeBack, DefaultSensorID 0x0405, S5KJN1) — 7 exact J820 formats */
static const VCamJ820FormatSpec kViolinBackFormats[] = {
    /* Photo */               { 4224, 3168,  30, 0, 1, 1, 2 },
    /* Video-4by3-30 */       { 4224, 3168,  30, 0, 1, 2, 2 },
    /* Video-FullSensor-30 */ { 4224, 3168,  30, 0, 1, 2, 2 },
    /* Video-4by3-60 */       { 4224, 3176,  60, 0, 0, 0, 2 },
    /* Video-60 */            { 4224, 2376,  60, 0, 0, 0, 2 },
    /* Video-Binned-120 */    { 2112, 1588, 120, 1, 0, 0, 2 },
    /* Video-Binned-240 */    { 2112, 1188, 240, 1, 0, 0, 2 },
};

/* Front (PortTypeFrontSuperWide, DefaultSensorID 0x0814, OV32D) — 5 exact J820 tuples */
static const VCamJ820FormatSpec kViolinFrontFormats[] = {
    /* Photo / Video-FullFOV-30 / Video-FullSensor-30 */ { 3744, 3024, 30, 0, 1, 1, 0 },
    /* Video-4by3-Medium-Resolution (SIFR bin=2) */      { 3744, 3024, 30, 0, 1, 2, 0 },
    /* 1920x1440-60 / Video-4by3-Low / FullSensor-60 */  { 3744, 3024, 60, 0, 0, 0, 0 },
    /* LowPower-Binned-1440x1080 */                      { 1856, 1512, 30, 1, 0, 0, 0 },
    /* Video-60-Binned */                                { 1856, 1512, 60, 1, 0, 0, 0 },
};

static NSDictionary *vcam_make_format_entry(const VCamJ820FormatSpec *spec, bool isFront)
{
    const int32_t outW = spec->sensorW;
    const int32_t outH = spec->sensorH;
    CMVideoFormatDescriptionRef desc = NULL;
    OSStatus err = CMVideoFormatDescriptionCreate(kCFAllocatorDefault, XRING_CAM_PIXFMT_420F, outW, outH, NULL, &desc);
    if (err != noErr || !desc) return nil;

    NSArray<NSNumber *> *videoPixfmts = @[
        @(XRING_CAM_PIXFMT_420F),
        @(XRING_CAM_PIXFMT_420V),
        @(XRING_CAM_PIXFMT_BGRA),
    ];
    if (!isFront && spec->maxFps <= 60) {
        videoPixfmts = [videoPixfmts arrayByAddingObject:@(XRING_CAM_PIXFMT_X420)];
    }
    NSArray<NSNumber *> *rawPixfmts = @[
        @(XRING_CAM_PIXFMT_BXC8),
        @(XRING_CAM_PIXFMT_BGG4),
        @(XRING_CAM_PIXFMT_RGG4),
        @(XRING_CAM_PIXFMT_GRB4),
        @(XRING_CAM_PIXFMT_GBR4),
        @(XRING_CAM_PIXFMT_BP10),
        @(XRING_CAM_PIXFMT_BP12),
        @(XRING_CAM_PIXFMT_BP14),
        @(XRING_CAM_PIXFMT_RGGB),
    ];
    NSDictionary *outCaps = @{
        @"NativeWidth": @(outW),
        @"NativeHeight": @(outH),
        @"NativeWidthPostGeometricDistortionCorrection": @(outW),
        @"NativeHeightPostGeometricDistortionCorrection": @(outH),
        @"OutputWidthMinimum": @160,
        @"OutputWidthMaximum": @(outW),
        @"OutputHeightMinimum": @120,
        @"OutputHeightMaximum": @(outH),
        @"MaxOutputDimensions": @{
            @"Width": @(outW), @"Height": @(outH),
            @"width": @(outW), @"height": @(outH),
        },
        @"MinScaleFactor": @1.0,
        @"MaxScaleFactor": @16.0,
        @"MaxDownscaleFactor": @16.0,
        @"SupportedPixelFormats": videoPixfmts,
        @"StabilizationSupported": @NO,
        @"GeometricDistortionCorrectionSupported": @NO,
        @"StyleEngineSupported": @NO,
        @"CompressedStillImageCaptureSupported": @YES,
        @"FaceTrackingSupported": @YES,
        @"StreamingForegroundSegmentationSupported": @YES,
        @"VisionDataConfigurationSupported": @YES,
        @"BufferPoolBytesPerRowAlignmentRequirement": @64,
        @"BufferPoolPlaneAlignmentRequirement": @4096,
    };
    NSMutableDictionary *rawCapsMut = [outCaps mutableCopy];
    rawCapsMut[@"SupportedPixelFormats"] = rawPixfmts;
    NSDictionary *rawCaps = [rawCapsMut copy];

    NSDictionary *maskCaps = @{
        @"Supported": @YES,
        @"MaxOutputDimensions": @{ @"width": @1024, @"height": @1024, @"Width": @1024, @"Height": @1024 },
        @"SupportedPixelFormats": @[ @(XRING_CAM_PIXFMT_L008), @(XRING_CAM_PIXFMT_BGRA), @(XRING_CAM_PIXFMT_420F) ],
        @"BufferPoolBytesPerRowAlignmentRequirement": @64,
        @"BufferPoolPlaneAlignmentRequirement": @4096,
    };
    NSDictionary *ltmCaps = @{
        @"Supported": @YES,
        @"PostLTMThumbnailSupported": @YES,
        @"MaxOutputDimensions": @{ @"width": @512, @"height": @512, @"Width": @512, @"Height": @512 },
        @"SupportedPixelFormats": @[ @(XRING_CAM_PIXFMT_BGRA), @(XRING_CAM_PIXFMT_420F), @(XRING_CAM_PIXFMT_L008) ],
        @"BufferPoolBytesPerRowAlignmentRequirement": @64,
        @"BufferPoolPlaneAlignmentRequirement": @4096,
    };
    NSDictionary *metadataCaps = @{
        @"HumanFullBodiesMask": maskCaps,
        @"HumanSkinsMask": maskCaps,
        @"HumanHairMask": maskCaps,
        @"SkyMask": maskCaps,
        @"FocusSegmentationMask": maskCaps,
        @"LightSourceMask": maskCaps,
        @"KeypointDescriptorData": maskCaps,
        @"WeightSegmentMap": maskCaps,
        @"LTMThumbnail": ltmCaps,
        @"PreLTMThumbnail": ltmCaps,
        @"PostColorProcessingThumbnail": ltmCaps,
        @"BufferPoolBytesPerRowAlignmentRequirement": @64,
        @"BufferPoolPlaneAlignmentRequirement": @4096,
    };

    NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:@{
        @"FormatDescription": (__bridge id)desc,
        @"PixelFormat": @(XRING_CAM_PIXFMT_420F),
        @"Experimental": @NO,
        @"VideoMinFrameRate": @1.0,
        @"VideoMaxFrameRate": @((double)spec->maxFps),
        @"VideoFieldOfView": isFront ? @112.0 : @77.0,
        @"VideoMinIntegrationTime": @0.00001,
        @"VideoMaxIntegrationTime": @1.0,
        @"ISOBase": @50.0,
        @"DefaultAEMaxGain": @16.0,
        @"VideoScaleFactor": @1.0,
        @"VideoIsBinned": spec->binned ? @YES : @NO,
        @"VideoBinningFactorHorizontal": spec->binned ? @2 : @1,
        @"VideoBinningFactorVertical": spec->binned ? @2 : @1,
        @"SensorWidth": @(spec->sensorW),
        @"SensorHeight": @(spec->sensorH),
        @"SensorHDRMode": @0,
        @"QuadraBinningFactor": @0,
        @"SubBandSplitEnabled": @NO,
        @"FocusPixelDataSupported": (spec->afSystem == 2) ? @YES : @NO,
        @"AutoFocusSystem": @(spec->afSystem),
        @"SIFREnabled": spec->sifr ? @YES : @NO,
        @"OptimizedForMidFrameSynchronization": @NO,
        @"SensorSigningEnabled": @NO,
        @"SupportedOutputs": @{
            @"PrimaryScaler": outCaps,
            @"SecondaryScaler": outCaps,
            @"IntermediateTap": outCaps,
            @"StillImage": outCaps,
            @"StillImageIntermediateTap": outCaps,
            @"StillImageRaw": rawCaps,
            @"Raw": rawCaps,
            @"ProResRaw": rawCaps,
            @"HueMap": outCaps,
            @"SynthRefFusMap": outCaps,
            @"SensorInterfaceRaw": rawCaps,
            @"SashimiRaw": rawCaps,
            @"SushiRaw": rawCaps,
            @"FocusPixelData": rawCaps,
            @"Metadata": metadataCaps,
        },
    }];
    if (spec->sifr && spec->sifrBin > 0) {
        entry[@"SIFRBinningFactor"] = @(spec->sifrBin);
    }
    CFRelease(desc);
    return [entry copy];
}

/* ============================================================================
 * FigCaptureStream Implementation (2 streams: Rear S5KJN1 + Front OV32D)
 * ============================================================================ */
typedef struct {
    VCamBaseObjectRef selfRef;
    os_unfair_lock lock;
    bool isFront;
    bool invalidated;
    bool running;
    int32_t formatIndex;
    double minFps;
    double maxFps;
    double maxAllowedFps;
    bool recordingInProgress;
    bool multiOutputEnabled;
    uint64_t framesSent;
    uint64_t lastHwSeq;
    uint64_t poolDrops;
    uint64_t noPoolDrops;
    CFTypeRef portType;
    CFTypeRef supportedProps;
    CFTypeRef supportedFormats;
    CFTypeRef moduleInfo;
    CFTypeRef outputsEnabled;
    CFTypeRef outputConfigs;
    CFTypeRef outputHandlers;
    CFTypeRef bufferPools;
    CFTypeRef stillBufferQueue;
    CFTypeRef extraProps;
    void *queue;
    void *timer;
} VCamStreamStorage;

static NSDictionary *vcam_stream_supported_properties(void)
{
    return @{
        @"PortType": vcam_prop_desc(@"String", @"ReadOnly"),
        @"UniqueID": vcam_prop_desc(@"String", @"ReadOnly"),
        @"SupportedPropertiesDictionary": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"SupportedFormatsArray": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"FormatIndex": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"MinimumFrameRate": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"MaximumFrameRate": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"MaximumAllowedFrameRate": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"ModuleInfo": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"SensorID": vcam_prop_desc(@"Number", @"ReadOnly"),
        @"VideoOutputsEnabled": vcam_prop_desc(@"Collection", @"ReadWrite"),
        @"VideoOutputConfigurations": vcam_prop_desc(@"Collection", @"ReadWrite"),
        @"VideoOutputHandlers": vcam_prop_desc(@"Collection", @"ReadWrite"),
        @"BufferPoolsByOutput": vcam_prop_desc(@"Collection", @"ReadWrite"),
        @"StillImageCaptureNow": vcam_prop_desc(@"Collection", @"WriteOnly"),
        @"StillImageCaptureNowAfterAutofocusTimeout": vcam_prop_desc(@"Collection", @"WriteOnly"),
        @"StillImageBufferQueue": vcam_prop_desc(@"BufferQueue", @"ReadWrite"),
        @"VideoRecordingInProgress": vcam_prop_desc(@"Boolean", @"ReadWrite"),
        @"MultipleOutputSupportEnabled": vcam_prop_desc(@"Boolean", @"ReadWrite"),
        @"FocalLength": vcam_prop_desc(@"Number", @"ReadOnly"),
        @"LensFNumber": vcam_prop_desc(@"Number", @"ReadOnly"),
        @"PixelSize": vcam_prop_desc(@"Number", @"ReadOnly"),
        @"SensorDimensions": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"AEMaxGain": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"MemoryPoolID": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"WhiteBalanceGain": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"SupportedColorSpaces": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"VideoOutputsColorInfo": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"GeometricDistortionCorrectedRects": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"StyleEngineConfigurations": vcam_prop_desc(@"Collection", @"ReadWrite"),
        @"SensorRawOutputBufferPoolRequirements": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"ActiveNondisruptiveSwitchingFormatsSensorRawOutputBufferPoolRequirements": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"SensorRawOutputBufferPool": vcam_prop_desc(@"BufferPool", @"ReadWrite"),
        @"SensorRawOutputBufferPools": vcam_prop_desc(@"Collection", @"ReadWrite"),
        @"SensorRawOutputRetainedBufferCount": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"SensorRawOutputRetainedBufferCounts": vcam_prop_desc(@"Collection", @"ReadWrite"),
        @"MaximumFrameRateForSensorRawOutputBufferPoolRequirements": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"SceneClassifierVersion": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"ColorSpace": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"Streaming_YCbCrMatrix": vcam_prop_desc(@"String", @"ReadWrite"),
        @"ZoomFactor": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"MaxZoomFactor": vcam_prop_desc(@"Number", @"ReadOnly"),
        @"MaxExposureDuration": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"ExposureMode": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"FocusMode": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"WhiteBalanceMode": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"FlashMode": vcam_prop_desc(@"String", @"ReadWrite"),
        @"AEStability": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"AEConvergenceSpeed": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"ExposureBias": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"HistogramParams": vcam_prop_desc(@"Collection", @"ReadWrite"),
        @"VideoStabilizationStrength": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"FrameMetadataEnabled": vcam_prop_desc(@"Boolean", @"ReadWrite"),
        @"CameraChannelIndex": vcam_prop_desc(@"Number", @"ReadOnly"),
        @"ClientPriority": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"VibeMitigationEnabled": vcam_prop_desc(@"Boolean", @"ReadWrite"),
        @"TemporalNoiseReductionEnabled": vcam_prop_desc(@"Boolean", @"ReadWrite"),
        @"AutoFocusPositionSensorMode": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"Clock": vcam_prop_desc(@"Clock", @"ReadOnly"),
    };
}

static NSDictionary *vcam_color_info_for_params(NSString *outID, uint32_t pixfmt,
                                                int32_t width, int32_t height, int32_t colorSpace)
{
    const bool isWideColor = (colorSpace == 1 || colorSpace == 2 || colorSpace == 5);
    const bool isStillOut = ([outID isEqualToString:@"StillImage"] ||
                             [outID isEqualToString:@"StillImageIntermediateTap"]);
    CFStringRef primaries = kCVImageBufferColorPrimaries_ITU_R_709_2;
    CFStringRef matrix = kCVImageBufferYCbCrMatrix_ITU_R_601_4;
    CFStringRef transfer = kCVImageBufferTransferFunction_ITU_R_709_2;

    if (pixfmt == XRING_CAM_PIXFMT_420V) {
        int32_t maxDim = (width > height) ? width : height;
        if (maxDim >= 960) {
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2;
            if (isWideColor) primaries = kCVImageBufferColorPrimaries_P3_D65;
        }
    } else if (pixfmt == XRING_CAM_PIXFMT_420F) {
        matrix = kCVImageBufferYCbCrMatrix_ITU_R_601_4;
        if (isWideColor) primaries = kCVImageBufferColorPrimaries_P3_D65;
    } else if (pixfmt == XRING_CAM_PIXFMT_XF20) {
        if (isStillOut) {
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_601_4;
            if (isWideColor) primaries = kCVImageBufferColorPrimaries_P3_D65;
        } else if (colorSpace == 3) {
            primaries = kCVImageBufferColorPrimaries_ITU_R_2020;
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_2020;
            transfer = kCVImageBufferTransferFunction_ITU_R_2100_HLG;
        } else if (isWideColor) {
            primaries = kCVImageBufferColorPrimaries_P3_D65;
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2;
            transfer = kCVImageBufferTransferFunction_ITU_R_2100_HLG;
        }
    } else if (pixfmt == XRING_CAM_PIXFMT_X420 || pixfmt == XRING_CAM_PIXFMT_X422) {
        if (colorSpace == 3) {
            primaries = kCVImageBufferColorPrimaries_ITU_R_2020;
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_2020;
            transfer = kCVImageBufferTransferFunction_ITU_R_2100_HLG;
        } else if (isWideColor) {
            primaries = kCVImageBufferColorPrimaries_P3_D65;
            matrix = isStillOut ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2;
            transfer = kCVImageBufferTransferFunction_ITU_R_2100_HLG;
        } else if (pixfmt == XRING_CAM_PIXFMT_X422) {
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2;
        }
    }
    return @{
        (__bridge NSString *)kCVImageBufferColorPrimariesKey: (__bridge NSString *)primaries,
        (__bridge NSString *)kCVImageBufferYCbCrMatrixKey: (__bridge NSString *)matrix,
        (__bridge NSString *)kCVImageBufferTransferFunctionKey: (__bridge NSString *)transfer,
    };
}

static NSDictionary *vcam_color_info_for_output(const VCamStreamStorage *st, NSString *outID)
{
    uint32_t pixfmt = XRING_CAM_PIXFMT_420F;
    int32_t width = 1280, height = 720, colorSpace = 0;
    if (st->extraProps && CFDictionaryContainsKey((CFDictionaryRef)st->extraProps, CFSTR("ColorSpace"))) {
        CFTypeRef csVal = CFDictionaryGetValue((CFDictionaryRef)st->extraProps, CFSTR("ColorSpace"));
        if (csVal && [(__bridge id)csVal respondsToSelector:@selector(intValue)]) {
            colorSpace = [(__bridge id)csVal intValue];
        }
    }
    if (st->outputConfigs) {
        NSDictionary *allCfgs = (__bridge NSDictionary *)st->outputConfigs;
        id rawCfg = [allCfgs isKindOfClass:NSDictionary.class] ? allCfgs[outID] : nil;
        if ([rawCfg isKindOfClass:NSDictionary.class]) {
            NSDictionary *cfg = (NSDictionary *)rawCfg;
            id fObj = cfg[@"PixelFormat"] ?: cfg[@"OutputPixelFormat"];
            id wObj = cfg[@"Width"] ?: cfg[@"OutputWidth"];
            id hObj = cfg[@"Height"] ?: cfg[@"OutputHeight"];
            id csObj = cfg[@"ColorSpace"];
            if ([fObj respondsToSelector:@selector(unsignedIntValue)]) pixfmt = [fObj unsignedIntValue];
            if ([wObj respondsToSelector:@selector(intValue)]) width = [wObj intValue];
            if ([hObj respondsToSelector:@selector(intValue)]) height = [hObj intValue];
            if ([csObj respondsToSelector:@selector(intValue)]) colorSpace = [csObj intValue];
        }
    }
    return vcam_color_info_for_params(outID, pixfmt, width, height, colorSpace);
}

static NSDictionary *vcam_sensor_raw_pool_requirements(const VCamStreamStorage *st)
{
    const VCamJ820FormatSpec *table = st->isFront ? kViolinFrontFormats : kViolinBackFormats;
    const size_t count = st->isFront ? (sizeof(kViolinFrontFormats) / sizeof(kViolinFrontFormats[0]))
                                     : (sizeof(kViolinBackFormats) / sizeof(kViolinBackFormats[0]));
    size_t idx = (st->formatIndex >= 0 && (size_t)st->formatIndex < count) ? (size_t)st->formatIndex : 0u;
    const VCamJ820FormatSpec *spec = &table[idx];
    return @{
        @"MinimumBufferCount": @4,
        @"Width": @(spec->sensorW),
        @"Height": @(spec->sensorH),
        @"BytesPerRowAlignment": @64,
        @"PlaneAlignment": @4096,
        @"PixelFormatType": @(XRING_CAM_PIXFMT_BXC8),
    };
}

static NSMutableDictionary *vcam_make_frame_metadata(const VCamStreamStorage *st, int32_t fmtIdx,
                                                     double maxFps, CMTime pts, uint64_t frameNum,
                                                     CVPixelBufferRef pb)
{
    const VCamJ820FormatSpec *table = st->isFront ? kViolinFrontFormats : kViolinBackFormats;
    const size_t count = st->isFront ? (sizeof(kViolinFrontFormats) / sizeof(kViolinFrontFormats[0]))
                                     : (sizeof(kViolinBackFormats) / sizeof(kViolinBackFormats[0]));
    size_t idx = (fmtIdx >= 0 && (size_t)fmtIdx < count) ? (size_t)fmtIdx : 0u;
    const VCamJ820FormatSpec *spec = &table[idx];
    int64_t tsNs = (pts.timescale > 0) ? (int64_t)(((__int128)pts.value * 1000000000LL) / pts.timescale) : 0;
    size_t width = pb ? CVPixelBufferGetWidth(pb) : (size_t)spec->sensorW;
    size_t height = pb ? CVPixelBufferGetHeight(pb) : (size_t)spec->sensorH;
    NSDictionary *unitRect = @{ @"X": @0.0, @"Y": @0.0, @"Width": @1.0, @"Height": @1.0 };
    return [NSMutableDictionary dictionaryWithDictionary:@{
        @"PortType": (__bridge NSString *)st->portType,
        @"SensorID": st->isFront ? @(XRING_CAM_J820_SENSOR_ID_FRONT) : @(XRING_CAM_J820_SENSOR_ID_BACK),
        @"RawSensorWidth": @(spec->sensorW),
        @"RawSensorHeight": @(spec->sensorH),
        @"QuadraBinningFactor": @1,
        @"FinalCropRect": [NSMutableDictionary dictionaryWithDictionary:unitRect],
        @"TotalSensorCropRect": [NSMutableDictionary dictionaryWithDictionary:unitRect],
        @"ValidBufferRect": [@{ @"X": @0, @"Y": @0, @"Width": @(width), @"Height": @(height) } mutableCopy],
        @"ExposureTime": @(1.0 / 30.0),
        @"CurrentFrameRate": @(maxFps > 0.0 ? maxFps : 30.0),
        @"Gain": @1.0,
        @"NormalizedSNR": @25.0,
        @"LuxLevel": @500,
        @"FocalLenIn35mmFilm": st->isFront ? @23 : @26,
        @"Timestamp": @(tsNs),
        @"FrameCount": @(frameNum),
        @"FocusPosition": @128,
        @"CurrentFocusPosition": @128,
        @"AEStable": @YES,
        @"AFStable": @YES,
        @"AWBStable": @YES,
    }];
}

static NSDictionary *vcam_default_meta_cfg(uint32_t pixfmt, bool isLtm, bool isDataBuf)
{
    const uint32_t bpp = (pixfmt == XRING_CAM_PIXFMT_BGRA) ? 4u : 1u;
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:@{
        @"Width": @256,
        @"Height": @256,
        @"PixelFormat": @(pixfmt),
        @"BytesPerRow": @(256u * bpp),
        @"BufferPoolCountForCaptureStream": @4,
        @"BufferPoolBytesPerRowAlignmentRequirement": @64,
        @"BufferPoolPlaneAlignmentRequirement": @4096,
    }];
    if (isLtm) {
        d[@"PreLTMThumbnailEnabled"] = @NO;
        d[@"PostLTMThumbnailEnabled"] = @YES;
    }
    if (isDataBuf) d[@"DataBufferSize"] = @65536;
    return [d copy];
}

static NSDictionary *vcam_default_output_configs(void)
{
    NSDictionary *alignOnly = @{
        @"BufferPoolBytesPerRowAlignmentRequirement": @64,
        @"BufferPoolPlaneAlignmentRequirement": @4096,
    };
    NSDictionary *maskCfg = vcam_default_meta_cfg(XRING_CAM_PIXFMT_L008, false, false);
    NSDictionary *kpCfg = vcam_default_meta_cfg(XRING_CAM_PIXFMT_L008, false, true);
    NSDictionary *thumbCfg = vcam_default_meta_cfg(XRING_CAM_PIXFMT_BGRA, false, false);
    NSDictionary *ltmCfg = vcam_default_meta_cfg(XRING_CAM_PIXFMT_BGRA, true, false);
    return @{
        @"PrimaryScaler": alignOnly,
        @"SecondaryScaler": alignOnly,
        @"IntermediateTap": alignOnly,
        @"StillImage": alignOnly,
        @"StillImageIntermediateTap": alignOnly,
        @"StillImageRaw": alignOnly,
        @"Raw": alignOnly,
        @"ProResRaw": alignOnly,
        @"HueMap": alignOnly,
        @"Depth": alignOnly,
        @"PointCloud": alignOnly,
        @"SynthRefFusMap": alignOnly,
        @"SensorInterfaceRaw": alignOnly,
        @"SashimiRaw": alignOnly,
        @"SushiRaw": alignOnly,
        @"FocusPixelData": alignOnly,
        @"Metadata": @{
            @"HumanFullBodiesMaskConfiguration": maskCfg,
            @"HumanSkinsMaskConfiguration": maskCfg,
            @"HumanHairMaskConfiguration": maskCfg,
            @"SkyMaskConfiguration": maskCfg,
            @"FocusSegmentationMaskConfiguration": maskCfg,
            @"LightSourceMaskConfiguration": maskCfg,
            @"KeypointDescriptorDataConfiguration": kpCfg,
            @"WeightSegmentMapConfiguration": maskCfg,
            @"LTMThumbnailConfiguration": ltmCfg,
            @"PreLTMThumbnailConfiguration": thumbCfg,
            @"PostColorProcessingThumbnailConfiguration": thumbCfg,
            @"BufferPoolBytesPerRowAlignmentRequirement": @64,
            @"BufferPoolPlaneAlignmentRequirement": @4096,
        },
    };
}

static NSDictionary *vcam_merge_output_configs(CFTypeRef existingRef, CFTypeRef incomingRef)
{
    NSMutableDictionary *merged = (existingRef && [(__bridge id)existingRef isKindOfClass:NSDictionary.class])
        ? [(__bridge NSDictionary *)existingRef mutableCopy]
        : [vcam_default_output_configs() mutableCopy];
    if (!incomingRef || ![(__bridge id)incomingRef isKindOfClass:NSDictionary.class]) return [merged copy];
    NSDictionary *incoming = (__bridge NSDictionary *)incomingRef;
    for (id rawOutID in incoming) {
        if (![rawOutID isKindOfClass:NSString.class]) continue;
        NSString *outID = (NSString *)rawOutID;
        id newVal = incoming[outID];
        if (newVal == [NSNull null]) {
            NSDictionary *defs = vcam_default_output_configs();
            merged[outID] = defs[outID] ?: @{
                @"BufferPoolBytesPerRowAlignmentRequirement": @64,
                @"BufferPoolPlaneAlignmentRequirement": @4096,
            };
            continue;
        }
        if ([newVal isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *outDict = [merged[outID] isKindOfClass:NSDictionary.class]
                ? [merged[outID] mutableCopy]
                : [NSMutableDictionary dictionary];
            NSDictionary *inDict = (NSDictionary *)newVal;
            const bool isMetadata = [outID isEqualToString:@"Metadata"];
            if (!isMetadata && !inDict[@"BufferPool"]) {
                bool geomChanged = (inDict[@"Width"] && ![inDict[@"Width"] isEqual:outDict[@"Width"]]) ||
                                   (inDict[@"Height"] && ![inDict[@"Height"] isEqual:outDict[@"Height"]]) ||
                                   (inDict[@"PixelFormat"] && ![inDict[@"PixelFormat"] isEqual:outDict[@"PixelFormat"]]);
                if (geomChanged) [outDict removeObjectForKey:@"BufferPool"];
            }
            for (id rawSubKey in inDict) {
                if (![rawSubKey isKindOfClass:NSString.class]) continue;
                NSString *subKey = (NSString *)rawSubKey;
                id subVal = inDict[subKey];
                if (subVal == [NSNull null]) {
                    [outDict removeObjectForKey:subKey];
                    continue;
                }
                if (isMetadata && [subKey hasSuffix:@"Configuration"] && [subVal isKindOfClass:NSDictionary.class]) {
                    NSMutableDictionary *cfg = [outDict[subKey] isKindOfClass:NSDictionary.class]
                        ? [outDict[subKey] mutableCopy]
                        : [NSMutableDictionary dictionary];
                    [cfg addEntriesFromDictionary:(NSDictionary *)subVal];
                    if (!cfg[@"BufferPoolCountForCaptureStream"]) cfg[@"BufferPoolCountForCaptureStream"] = @4;
                    if (!cfg[@"BufferPoolBytesPerRowAlignmentRequirement"]) cfg[@"BufferPoolBytesPerRowAlignmentRequirement"] = @64;
                    if (!cfg[@"BufferPoolPlaneAlignmentRequirement"]) cfg[@"BufferPoolPlaneAlignmentRequirement"] = @4096;
                    if (!cfg[@"Width"]) cfg[@"Width"] = @256;
                    if (!cfg[@"Height"]) cfg[@"Height"] = @256;
                    if (!cfg[@"PixelFormat"]) {
                        cfg[@"PixelFormat"] = @([subKey containsString:@"Thumbnail"] ? XRING_CAM_PIXFMT_BGRA : XRING_CAM_PIXFMT_L008);
                    }
                    if ([subKey isEqualToString:@"KeypointDescriptorDataConfiguration"] && !cfg[@"DataBufferSize"]) {
                        cfg[@"DataBufferSize"] = @65536;
                    }
                    outDict[subKey] = [cfg copy];
                } else {
                    outDict[subKey] = subVal;
                }
            }
            if (!outDict[@"BufferPoolBytesPerRowAlignmentRequirement"]) outDict[@"BufferPoolBytesPerRowAlignmentRequirement"] = @64;
            if (!outDict[@"BufferPoolPlaneAlignmentRequirement"]) outDict[@"BufferPoolPlaneAlignmentRequirement"] = @4096;
            merged[outID] = [outDict copy];
        } else {
            merged[outID] = newVal;
        }
    }
    return [merged copy];
}

typedef struct {
    uint8_t minY;
    uint8_t maxY;
    uint8_t meanY;
    bool valid;
} VCamLumaStats;

static int64_t gLastStillSettingsID = 0;
static int32_t gLastStillCaptureType = 0;

static VCamLumaStats vcam_sample_luma_stats(const uint8_t *p0, size_t s0,
                                            uint32_t w, uint32_t h, OSType fmt)
{
    VCamLumaStats st = { 0u, 0u, 0u, false };
    if (!p0 || s0 == 0u || w == 0u || h == 0u) return st;
    uint32_t dy = (h >= 12u) ? (h / 12u) : 1u;
    uint32_t dx = (w >= 16u) ? (w / 16u) : 1u;
    uint8_t mn = 255u, mx = 0u;
    uint32_t sum = 0u, cnt = 0u;
    const bool is10 = (fmt == XRING_CAM_PIXFMT_X420 || fmt == XRING_CAM_PIXFMT_XF20 || fmt == XRING_CAM_PIXFMT_X422);
    const bool isBgra = (fmt == XRING_CAM_PIXFMT_BGRA);
    for (uint32_t r = dy / 2u; r < h; r += dy) {
        const uint8_t *row = p0 + (size_t)r * s0;
        for (uint32_t c = dx / 2u; c < w; c += dx) {
            uint8_t yv = 0u;
            if (isBgra) {
                yv = row[(size_t)c * 4u + 1u];
            } else if (is10) {
                yv = (uint8_t)(((const uint16_t *)(const void *)row)[c] >> 8);
            } else {
                yv = row[c];
            }
            if (yv < mn) mn = yv;
            if (yv > mx) mx = yv;
            sum += yv;
            cnt++;
        }
    }
    if (cnt > 0u) {
        st.minY = mn;
        st.maxY = mx;
        st.meanY = (uint8_t)(sum / cnt);
        st.valid = true;
    }
    return st;
}

static CVPixelBufferRef vcam_acquire_real_hw_frame(VCamStreamStorage *st, NSString *outputID,
                                                   NSDictionary *cfg, CVPixelBufferPoolRef pool,
                                                   bool stillOnly, bool allowWait,
                                                   XringCamReadInfo *outInfo,
                                                   bool wantStats, VCamLumaStats *outStats)
{
    if (outInfo) memset(outInfo, 0, sizeof(*outInfo));
    if (outStats) memset(outStats, 0, sizeof(*outStats));
    uint32_t width = 1280u, height = 960u, pixfmt = XRING_CAM_PIXFMT_420F;
    if ([cfg isKindOfClass:NSDictionary.class]) {
        id wObj = cfg[@"Width"] ?: cfg[@"OutputWidth"];
        id hObj = cfg[@"Height"] ?: cfg[@"OutputHeight"];
        id fObj = cfg[@"PixelFormat"] ?: cfg[@"OutputPixelFormat"];
        if ([wObj isKindOfClass:NSNumber.class]) {
            uint32_t w = [wObj unsignedIntValue];
            if (w >= 64u && w <= 4224u) width = w;
        }
        if ([hObj isKindOfClass:NSNumber.class]) {
            uint32_t h = [hObj unsignedIntValue];
            if (h >= 64u && h <= 3176u) height = h;
        }
        if ([fObj isKindOfClass:NSNumber.class]) {
            uint32_t f = [fObj unsignedIntValue];
            if (f != 0u) pixfmt = f;
        }
    }

    /* Fail-closed hardware check BEFORE allocating any pool buffer */
    os_unfair_lock_lock(&gHwLock);
    os_unfair_lock_lock(&st->lock);
    bool active = !st->invalidated && (stillOnly || st->running);
    double rate = (st->maxFps < st->maxAllowedFps) ? st->maxFps : st->maxAllowedFps;
    uint32_t sensorId = st->isFront ? XRING_CAM_SENSOR_FRONT_OV32D : XRING_CAM_SENSOR_REAR_S5KJN1;
    uint64_t lastSeq = st->lastHwSeq;
    os_unfair_lock_unlock(&st->lock);

    if (!active || !vcam_hw_ensure_started_locked(st, sensorId, width, height, (uint32_t)(rate > 1.0 ? rate : 30.0))) {
        os_unfair_lock_unlock(&gHwLock);
        return NULL;
    }

    const XringCamSharedRingHeader *hdr = (const XringCamSharedRingHeader *)gHwRingBase;
    uint64_t curSeq = __atomic_load_n(&hdr->write_seq, __ATOMIC_ACQUIRE);
    if (allowWait && (curSeq == 0ULL || (!stillOnly && curSeq == lastSeq))) {
        /* Briefly wait for a fresh hardware ISP_NOTIFY_REQUEST_DONE frame (first output in tick only) */
        uint64_t inW[2] = { lastSeq, stillOnly ? 200ULL : 40ULL };
        uint64_t outW[5] = {0};
        uint32_t outCnt = 5u;
        (void)gHwCallScalar(gHwConn, XRING_CAM_SEL_WAIT_FRAME, inW, 2u, outW, &outCnt);
        curSeq = __atomic_load_n(&hdr->write_seq, __ATOMIC_ACQUIRE);
    }
    if (curSeq == 0ULL) {
        /* STRICT FAIL-CLOSED INVARIANT: zero fake frames! */
        uint64_t drops = __atomic_add_fetch(&gHwNoFrameDrops, 1ULL, __ATOMIC_RELAXED);
        if (drops == 1ULL || (drops % 120ULL) == 0ULL) {
            vcam_log("hw: write_seq==0 fail-closed drop #%llu (sensor=%u)", (unsigned long long)drops, sensorId);
        }
        os_unfair_lock_unlock(&gHwLock);
        return NULL;
    }

    CVPixelBufferRef pb = NULL;
    CVReturn cr = kCVReturnError;
    if (pool) {
        if (stillOnly) {
            cr = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb);
        } else {
            NSUInteger maxBufs = 6u;
            CFDictionaryRef poolAttrs = CVPixelBufferPoolGetAttributes(pool);
            if (poolAttrs) {
                id minObj = ((__bridge NSDictionary *)poolAttrs)[(__bridge NSString *)kCVPixelBufferPoolMinimumBufferCountKey];
                if ([minObj respondsToSelector:@selector(unsignedIntegerValue)]) {
                    NSUInteger mc = [minObj unsignedIntegerValue];
                    if (mc > maxBufs) maxBufs = mc;
                }
            }
            if (maxBufs > 16u) maxBufs = 16u;
            NSDictionary *aux = @{ (__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @(maxBufs) };
            cr = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, (__bridge CFDictionaryRef)aux, &pb);
            if (cr != kCVReturnSuccess || !pb) {
                uint64_t pd = __atomic_add_fetch(&st->poolDrops, 1ULL, __ATOMIC_RELAXED);
                if (pd == 1ULL || (pd % 60ULL) == 0ULL) {
                    vcam_log("stream(%s) poolDrop #%llu cr=%d maxBufs=%lu out=%s",
                             st->isFront ? "Front" : "Back", (unsigned long long)pd,
                             (int)cr, (unsigned long)maxBufs, outputID.UTF8String ?: "?");
                }
                os_unfair_lock_unlock(&gHwLock);
                return NULL;
            }
        }
    } else if (!stillOnly) {
        uint64_t npd = __atomic_add_fetch(&st->noPoolDrops, 1ULL, __ATOMIC_RELAXED);
        if (npd == 1ULL || (npd % 60ULL) == 0ULL) {
            vcam_log("stream(%s) noPoolDrop #%llu out=%s (w=%u h=%u fmt=0x%08x)",
                     st->isFront ? "Front" : "Back", (unsigned long long)npd,
                     outputID.UTF8String ?: "?", width, height, (unsigned)pixfmt);
        }
        os_unfair_lock_unlock(&gHwLock);
        return NULL;
    }
    if ((cr != kCVReturnSuccess || !pb) && stillOnly) {
        NSDictionary *attrs = @{
            (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
        };
        cr = CVPixelBufferCreate(kCFAllocatorDefault, width, height, pixfmt, (__bridge CFDictionaryRef)attrs, &pb);
        if (cr != kCVReturnSuccess || !pb) {
            pixfmt = XRING_CAM_PIXFMT_420F;
            cr = CVPixelBufferCreate(kCFAllocatorDefault, width, height, pixfmt, (__bridge CFDictionaryRef)attrs, &pb);
        }
    }
    if (cr != kCVReturnSuccess || !pb) {
        os_unfair_lock_unlock(&gHwLock);
        return NULL;
    }

    const OSType actualFmt = CVPixelBufferGetPixelFormatType(pb);
    const uint32_t actualW = (uint32_t)CVPixelBufferGetWidth(pb);
    const uint32_t actualH = (uint32_t)CVPixelBufferGetHeight(pb);
    XringCamReadInfo rinfo = {0};
    int rrc = XRING_CAM_READ_ERR_FMT;

    if (CVPixelBufferLockBaseAddress(pb, 0) == kCVReturnSuccess) {
        uint8_t *p0 = NULL, *p1 = NULL;
        size_t s0 = 0u, s1 = 0u;
        if (CVPixelBufferGetPlaneCount(pb) >= 2u) {
            p0 = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, 0);
            p1 = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, 1);
            s0 = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
            s1 = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
        } else {
            p0 = (uint8_t *)CVPixelBufferGetBaseAddress(pb);
            s0 = CVPixelBufferGetBytesPerRow(pb);
        }
        for (int attempt = 0; attempt < 2; ++attempt) {
            rrc = xring_cam_ring_read_latest_nv12(hdr, gHwRingBase, gHwRingSize,
                                                  (uint32_t)actualFmt, actualW, actualH,
                                                  p0, s0, p1, s1, &rinfo);
            if (rrc != XRING_CAM_READ_ERR_TORN) break;
        }
        if (rrc == XRING_CAM_READ_OK && wantStats && outStats) {
            *outStats = vcam_sample_luma_stats(p0, s0, actualW, actualH, actualFmt);
        }
        CVPixelBufferUnlockBaseAddress(pb, 0);
    }
    os_unfair_lock_unlock(&gHwLock);

    if (rrc != XRING_CAM_READ_OK) {
        if (rrc == XRING_CAM_READ_ERR_TORN) {
            (void)__atomic_add_fetch(&gHwTornDrops, 1ULL, __ATOMIC_RELAXED);
        } else {
            static unsigned sReadErrs = 0u;
            if (__atomic_fetch_add(&sReadErrs, 1u, __ATOMIC_RELAXED) < 6u) {
                vcam_log("stream(%s) read_latest_nv12 err=%d dst=%ux%u fmt=0x%08x out=%s",
                         st->isFront ? "Front" : "Back", rrc, actualW, actualH,
                         (unsigned)actualFmt, outputID.UTF8String ?: "?");
            }
        }
        CFRelease(pb);
        return NULL;
    }

    if (outInfo) *outInfo = rinfo;

    int32_t cs = 0;
    if ([cfg isKindOfClass:NSDictionary.class] && [cfg[@"ColorSpace"] respondsToSelector:@selector(intValue)]) {
        cs = [cfg[@"ColorSpace"] intValue];
    }
    NSDictionary *colorInfo = vcam_color_info_for_params(outputID ?: @"PrimaryScaler", actualFmt,
                                                         (int32_t)actualW, (int32_t)actualH, cs);
    CVBufferSetAttachments(pb, (__bridge CFDictionaryRef)colorInfo, kCVAttachmentMode_ShouldPropagate);
    return pb;
}

static void vcam_deliver_frame(VCamStreamStorage *st, bool stillOnly, NSDictionary *stillOpts)
{
    @autoreleasepool {
        NSDictionary *enabled = nil, *configs = nil, *handlers = nil, *pools = nil;
        CMBufferQueueRef stillQ = NULL;
        int32_t fmtIdx = 0;
        double maxFps = 30.0;

        os_unfair_lock_lock(&st->lock);
        if (st->invalidated || (!stillOnly && !st->running)) {
            os_unfair_lock_unlock(&st->lock);
            return;
        }
        fmtIdx = st->formatIndex;
        maxFps = (st->maxFps < st->maxAllowedFps) ? st->maxFps : st->maxAllowedFps;
        if (st->isFront && maxFps > 30.0) maxFps = 30.0;
        enabled = st->outputsEnabled ? [(__bridge NSDictionary *)st->outputsEnabled copy] : nil;
        configs = st->outputConfigs ? [(__bridge NSDictionary *)st->outputConfigs copy] : nil;
        handlers = st->outputHandlers ? [(__bridge NSDictionary *)st->outputHandlers copy] : nil;
        pools = st->bufferPools ? [(__bridge NSDictionary *)st->bufferPools copy] : nil;
        if (stillOnly && st->stillBufferQueue) stillQ = (CMBufferQueueRef)CFRetain(st->stillBufferQueue);
        os_unfair_lock_unlock(&st->lock);

        CMTime pts = CMClockGetTime(CMClockGetHostTimeClock());
        bool delivered = false;
        bool firstOutput = true;
        uint64_t tickSeqRead = 0ULL;
        if (handlers && handlers.count > 0) {
            for (NSString *outID in handlers) {
                if (stillOnly) {
                    if (![outID isEqualToString:@"StillImage"]) continue;
                } else if (![outID isEqualToString:@"PrimaryScaler"] &&
                           ![outID isEqualToString:@"SecondaryScaler"] &&
                           ![outID isEqualToString:@"IntermediateTap"]) {
                    continue;
                }
                if (!stillOnly && enabled && enabled.count > 0) {
                    id enObj = enabled[outID];
                    if (!enObj || ([enObj respondsToSelector:@selector(boolValue)] && ![enObj boolValue])) continue;
                }
                NSDictionary *outHandlers = handlers[outID];
                if (![outHandlers isKindOfClass:NSDictionary.class]) continue;
                id pbBlockObj = outHandlers[@"PixelBufferHandler"];
                id sbBlockObj = outHandlers[@"SampleBufferHandler"] ?: outHandlers[@"DataBufferHandler"];
                if (!pbBlockObj && !sbBlockObj) continue;

                NSDictionary *cfg = [configs isKindOfClass:NSDictionary.class] ? configs[outID] : nil;
                CVPixelBufferPoolRef pool = NULL;
                if ([pools isKindOfClass:NSDictionary.class]) {
                    id pObj = pools[outID];
                    if (pObj && CFGetTypeID((__bridge CFTypeRef)pObj) == CVPixelBufferPoolGetTypeID()) {
                        pool = (__bridge CVPixelBufferPoolRef)pObj;
                    }
                }
                if (!pool && [cfg isKindOfClass:NSDictionary.class]) {
                    id pObj = cfg[@"BufferPool"];
                    if (pObj && CFGetTypeID((__bridge CFTypeRef)pObj) == CVPixelBufferPoolGetTypeID()) {
                        pool = (__bridge CVPixelBufferPoolRef)pObj;
                    }
                }

                XringCamReadInfo rinfo = {0};
                VCamLumaStats luma = {0};
                uint64_t nextSent = __atomic_load_n(&st->framesSent, __ATOMIC_RELAXED) + 1ULL;
                bool wantStats = stillOnly || (nextSent == 1ULL || nextSent == 30ULL || (nextSent % 300ULL) == 0ULL);
                CVPixelBufferRef pb = vcam_acquire_real_hw_frame(st, outID, cfg, pool, stillOnly, firstOutput, &rinfo, wantStats, &luma);
                firstOutput = false;
                if (!pb) continue;
                uint64_t seqRead = rinfo.seq_read;
                if (seqRead > tickSeqRead) tickSeqRead = seqRead;
                uint32_t outW = (uint32_t)CVPixelBufferGetWidth(pb);
                uint32_t outH = (uint32_t)CVPixelBufferGetHeight(pb);
                OSType outFmt = CVPixelBufferGetPixelFormatType(pb);

                uint64_t seq = nextSent;
                NSMutableDictionary *meta = vcam_make_frame_metadata(st, fmtIdx, maxFps, pts, seq, pb);
                if (stillOnly) {
                    if ([stillOpts isKindOfClass:NSDictionary.class]) {
                        for (NSString *sk in @[ @"SettingsID", @"CaptureSettingsID", @"StillImageCaptureType",
                                                @"CaptureType", @"BracketedCaptureSequenceNumber",
                                                @"StillImageProcessingFlags", @"PreBracketedEV0" ]) {
                            if (stillOpts[sk]) meta[sk] = stillOpts[sk];
                        }
                    }
                    if (!meta[@"SettingsID"]) {
                        int64_t fsid = __atomic_load_n(&gLastStillSettingsID, __ATOMIC_ACQUIRE);
                        if (fsid > 0) {
                            meta[@"SettingsID"] = @(fsid);
                            if (!meta[@"CaptureSettingsID"]) meta[@"CaptureSettingsID"] = @(fsid);
                        }
                    }
                    if (!meta[@"StillImageCaptureType"]) {
                        int32_t fctype = __atomic_load_n(&gLastStillCaptureType, __ATOMIC_ACQUIRE);
                        if (fctype > 0) meta[@"StillImageCaptureType"] = @(fctype);
                    }
                }
                CVBufferSetAttachment(pb, CFSTR("MetadataDictionary"), (__bridge CFDictionaryRef)meta,
                                      kCVAttachmentMode_ShouldPropagate);

                bool sent = false;
                const char *sentVia = "none";
                if (pbBlockObj) {
                    ((VCamPixelBufferHandler)pbBlockObj)(pb, pts);
                    sent = true;
                    sentVia = "PB";
                } else if (sbBlockObj) {
                    CMVideoFormatDescriptionRef fdesc = NULL;
                    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pb, &fdesc) == noErr && fdesc) {
                        CMSampleTimingInfo timing = {
                            .duration = CMTimeMakeWithSeconds(1.0 / (maxFps > 0.0 ? maxFps : 30.0), 60000),
                            .presentationTimeStamp = pts,
                            .decodeTimeStamp = kCMTimeInvalid,
                        };
                        CMSampleBufferRef sbuf = NULL;
                        if (CMSampleBufferCreateForImageBuffer(kCFAllocatorDefault, pb, true, NULL, NULL, fdesc, &timing, &sbuf) == noErr && sbuf) {
                            CMSetAttachment(sbuf, CFSTR("MetadataDictionary"), (__bridge CFDictionaryRef)meta,
                                            kCMAttachmentMode_ShouldPropagate);
                            ((VCamSampleBufferHandler)sbBlockObj)(sbuf);
                            CFRelease(sbuf);
                            sent = true;
                            sentVia = "SB";
                        }
                        CFRelease(fdesc);
                    }
                }
                CFRelease(pb);
                if (sent) {
                    delivered = true;
                    uint64_t totalSent = __atomic_add_fetch(&st->framesSent, 1ULL, __ATOMIC_RELAXED);
                    if (stillOnly) {
                        uint8_t f0 = (uint8_t)((outFmt >> 24) & 0xffu);
                        uint8_t f1 = (uint8_t)((outFmt >> 16) & 0xffu);
                        uint8_t f2 = (uint8_t)((outFmt >> 8) & 0xffu);
                        uint8_t f3 = (uint8_t)(outFmt & 0xffu);
                        vcam_log("STILL DELIVERED (%s) out=%s via=%s hw=%ux%u->out=%ux%u fmt=%c%c%c%c seq=%llu y=%u/%u/%u",
                                 st->isFront ? "Front" : "Back",
                                 outID.UTF8String ?: "?", sentVia,
                                 rinfo.src_w, rinfo.src_h, outW, outH,
                                 (f0 >= 32 && f0 < 127) ? (char)f0 : '?',
                                 (f1 >= 32 && f1 < 127) ? (char)f1 : '?',
                                 (f2 >= 32 && f2 < 127) ? (char)f2 : '?',
                                 (f3 >= 32 && f3 < 127) ? (char)f3 : '?',
                                 (unsigned long long)seqRead,
                                 (unsigned)luma.minY, (unsigned)luma.maxY, (unsigned)luma.meanY);
                    } else if (totalSent == 1ULL || totalSent == 30ULL || (totalSent % 300ULL) == 0ULL) {
                        vcam_log("stream(%s) REAL FRAME #%llu out=%s %ux%u->%ux%u fmt=0x%08x seq=%llu y=%u/%u/%u",
                                 st->isFront ? "Front" : "Back",
                                 (unsigned long long)totalSent,
                                 outID.UTF8String ?: "?",
                                 rinfo.src_w, rinfo.src_h, outW, outH, (unsigned)outFmt,
                                 (unsigned long long)seqRead,
                                 (unsigned)luma.minY, (unsigned)luma.maxY, (unsigned)luma.meanY);
                    }
                    if (stillOnly && pool) {
                        CVPixelBufferPoolFlush(pool, kCVPixelBufferPoolFlushExcessBuffers);
                    }
                }
            }
        }
        if (stillOnly && stillQ) {
            if (!delivered) {
                XringCamReadInfo rinfo = {0};
                VCamLumaStats luma = {0};
                NSDictionary *siCfg = [configs isKindOfClass:NSDictionary.class] ? configs[@"StillImage"] : nil;
                CVPixelBufferRef pb = vcam_acquire_real_hw_frame(st, @"StillImage", siCfg, NULL, true, true, &rinfo, true, &luma);
                if (pb) {
                    if (rinfo.seq_read > tickSeqRead) tickSeqRead = rinfo.seq_read;
                    uint64_t seq = __atomic_load_n(&st->framesSent, __ATOMIC_RELAXED) + 1ULL;
                    NSMutableDictionary *meta = vcam_make_frame_metadata(st, fmtIdx, maxFps, pts, seq, pb);
                    if ([stillOpts isKindOfClass:NSDictionary.class]) {
                        for (NSString *sk in @[ @"SettingsID", @"CaptureSettingsID", @"StillImageCaptureType",
                                                @"CaptureType", @"BracketedCaptureSequenceNumber",
                                                @"StillImageProcessingFlags", @"PreBracketedEV0" ]) {
                            if (stillOpts[sk]) meta[sk] = stillOpts[sk];
                        }
                    }
                    if (!meta[@"SettingsID"]) {
                        int64_t fsid = __atomic_load_n(&gLastStillSettingsID, __ATOMIC_ACQUIRE);
                        if (fsid > 0) {
                            meta[@"SettingsID"] = @(fsid);
                            if (!meta[@"CaptureSettingsID"]) meta[@"CaptureSettingsID"] = @(fsid);
                        }
                    }
                    if (!meta[@"StillImageCaptureType"]) {
                        int32_t fctype = __atomic_load_n(&gLastStillCaptureType, __ATOMIC_ACQUIRE);
                        if (fctype > 0) meta[@"StillImageCaptureType"] = @(fctype);
                    }
                    CVBufferSetAttachment(pb, CFSTR("MetadataDictionary"), (__bridge CFDictionaryRef)meta,
                                          kCVAttachmentMode_ShouldPropagate);
                    CMVideoFormatDescriptionRef fdesc = NULL;
                    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pb, &fdesc) == noErr && fdesc) {
                        CMSampleTimingInfo timing = {
                            .duration = CMTimeMakeWithSeconds(1.0 / (maxFps > 0.0 ? maxFps : 30.0), 60000),
                            .presentationTimeStamp = pts,
                            .decodeTimeStamp = kCMTimeInvalid,
                        };
                        CMSampleBufferRef sbuf = NULL;
                        if (CMSampleBufferCreateForImageBuffer(kCFAllocatorDefault, pb, true, NULL, NULL, fdesc, &timing, &sbuf) == noErr && sbuf) {
                            CMSetAttachment(sbuf, CFSTR("MetadataDictionary"), (__bridge CFDictionaryRef)meta,
                                            kCMAttachmentMode_ShouldPropagate);
                            if (CMBufferQueueEnqueue(stillQ, sbuf) == noErr) {
                                delivered = true;
                                vcam_log("STILL ENQUEUED (%s) via=StillQ hw=%ux%u->out=%lux%lu seq=%llu y=%u/%u/%u",
                                         st->isFront ? "Front" : "Back", rinfo.src_w, rinfo.src_h,
                                         (unsigned long)CVPixelBufferGetWidth(pb),
                                         (unsigned long)CVPixelBufferGetHeight(pb),
                                         (unsigned long long)rinfo.seq_read,
                                         (unsigned)luma.minY, (unsigned)luma.maxY, (unsigned)luma.meanY);
                            }
                            CFRelease(sbuf);
                        }
                        CFRelease(fdesc);
                    }
                    CFRelease(pb);
                }
            }
            CFRelease(stillQ);
        }
        if (stillOnly && !delivered) {
            id siH = [handlers isKindOfClass:NSDictionary.class] ? handlers[@"StillImage"] : nil;
            vcam_log("STILL FAILED (%s) hasHandler=%d hasStillQ=%d hw_seq=%llu",
                     st->isFront ? "Front" : "Back", siH ? 1 : 0, stillQ ? 1 : 0,
                     (unsigned long long)tickSeqRead);
        }
        if (tickSeqRead > 0ULL) {
            os_unfair_lock_lock(&st->lock);
            if (tickSeqRead > st->lastHwSeq) st->lastHwSeq = tickSeqRead;
            os_unfair_lock_unlock(&st->lock);
        }
    }
}

static void vcam_stream_stop_timer_locked(VCamStreamStorage *st)
{
    if (st->timer) {
        dispatch_source_t t = (dispatch_source_t)CFBridgingRelease(st->timer);
        st->timer = NULL;
        dispatch_source_cancel(t);
    }
    st->running = false;
}

static void vcam_retime_locked(VCamStreamStorage *st)
{
    if (!st->running || !st->timer) return;
    double rate = (st->maxFps < st->maxAllowedFps) ? st->maxFps : st->maxAllowedFps;
    if (st->isFront && rate > 30.0) rate = 30.0;
    if (rate < 1.0) rate = 30.0;
    uint64_t ns = (uint64_t)(1000000000.0 / rate);
    dispatch_source_set_timer((__bridge dispatch_source_t)st->timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)ns), ns, ns / 10u);
}

static void vcam_stream_invalidate(VCamBaseObjectRef obj)
{
    VCamStreamStorage *st = (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return;
    os_unfair_lock_lock(&st->lock);
    st->invalidated = true;
    vcam_stream_stop_timer_locked(st);
    os_unfair_lock_unlock(&st->lock);
    vcam_hw_release_owner(st);
}

static void vcam_stream_finalize(VCamBaseObjectRef obj)
{
    VCamStreamStorage *st = (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return;
    vcam_stream_invalidate(obj);
    /* Drain any in-flight vcam_deliver_frame on st->queue BEFORE releasing st->portType / dictionaries! */
    if (st->queue) {
        dispatch_queue_t q = (dispatch_queue_t)CFBridgingRelease(st->queue);
        st->queue = NULL;
        dispatch_sync(q, ^{});
    }
    if (st->portType) { CFRelease(st->portType); st->portType = NULL; }
    if (st->supportedProps) { CFRelease(st->supportedProps); st->supportedProps = NULL; }
    if (st->supportedFormats) { CFRelease(st->supportedFormats); st->supportedFormats = NULL; }
    if (st->moduleInfo) { CFRelease(st->moduleInfo); st->moduleInfo = NULL; }
    if (st->outputsEnabled) { CFRelease(st->outputsEnabled); st->outputsEnabled = NULL; }
    if (st->outputConfigs) { CFRelease(st->outputConfigs); st->outputConfigs = NULL; }
    if (st->outputHandlers) { CFRelease(st->outputHandlers); st->outputHandlers = NULL; }
    if (st->bufferPools) { CFRelease(st->bufferPools); st->bufferPools = NULL; }
    if (st->stillBufferQueue) { CFRelease(st->stillBufferQueue); st->stillBufferQueue = NULL; }
    if (st->extraProps) { CFRelease(st->extraProps); st->extraProps = NULL; }
}

static CFStringRef vcam_stream_copy_debug(VCamBaseObjectRef obj)
{
    VCamStreamStorage *st = (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(obj);
    return CFStringCreateWithFormat(kCFAllocatorDefault, NULL, CFSTR("<ViolinCaptureStream %p %s>"),
                                    obj, (st && st->isFront) ? "Front-OV32D" : "Back-S5KJN1");
}

static void vcam_cf_replace(CFTypeRef *slot, CFTypeRef value)
{
    if (*slot) CFRelease(*slot);
    *slot = value ? CFRetain(value) : NULL;
}

static CFTypeRef vcam_extra_or_obj(CFTypeRef extraProps, CFStringRef key, id defaultObj)
{
    if (extraProps && CFDictionaryContainsKey((CFDictionaryRef)extraProps, key)) {
        CFTypeRef found = CFDictionaryGetValue((CFDictionaryRef)extraProps, key);
        if (found) return CFRetain(found);
    }
    return defaultObj ? CFBridgingRetain(defaultObj) : NULL;
}

static CFTypeRef vcam_extra_or_cf(CFTypeRef extraProps, CFStringRef key, CFTypeRef defaultCF)
{
    if (extraProps && CFDictionaryContainsKey((CFDictionaryRef)extraProps, key)) {
        CFTypeRef found = CFDictionaryGetValue((CFDictionaryRef)extraProps, key);
        if (found) return CFRetain(found);
    }
    return defaultCF ? CFRetain(defaultCF) : NULL;
}

static OSStatus vcam_stream_copy_property(VCamBaseObjectRef obj, CFStringRef key, CFAllocatorRef alloc, void *valueOut)
{
    (void)alloc;
    if (!obj || !key || !valueOut) return kVCamErrParam;
    VCamStreamStorage *st = (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return kVCamErrParam;

    os_unfair_lock_lock(&st->lock);
    if (st->invalidated) {
        os_unfair_lock_unlock(&st->lock);
        return kVCamErrInvalidated;
    }

    CFTypeRef val = NULL;
    OSStatus err = noErr;
    NSString *k = (__bridge NSString *)key;

    if ([k isEqualToString:@"PortType"]) {
        val = st->portType ? CFRetain(st->portType) : NULL;
    } else if ([k isEqualToString:@"UniqueID"]) {
        val = CFRetain(st->isFront ? CFSTR("ViolinFrontOV32D") : CFSTR("ViolinBackS5KJN1"));
    } else if ([k isEqualToString:@"SupportedPropertiesDictionary"]) {
        val = st->supportedProps ? CFRetain(st->supportedProps) : NULL;
    } else if ([k isEqualToString:@"SupportedFormatsArray"]) {
        val = st->supportedFormats ? CFRetain(st->supportedFormats) : NULL;
    } else if ([k isEqualToString:@"FormatIndex"]) {
        val = CFBridgingRetain(@(st->formatIndex));
    } else if ([k isEqualToString:@"MinimumFrameRate"]) {
        val = CFBridgingRetain(@(st->minFps));
    } else if ([k isEqualToString:@"MaximumFrameRate"]) {
        val = CFBridgingRetain(@(st->maxFps));
    } else if ([k isEqualToString:@"MaximumAllowedFrameRate"]) {
        val = CFBridgingRetain(@(st->maxAllowedFps));
    } else if ([k isEqualToString:@"ModuleInfo"]) {
        val = st->moduleInfo ? CFRetain(st->moduleInfo) : NULL;
    } else if ([k isEqualToString:@"SensorID"]) {
        val = CFBridgingRetain(st->isFront ? @(XRING_CAM_J820_SENSOR_ID_FRONT) : @(XRING_CAM_J820_SENSOR_ID_BACK));
    } else if ([k isEqualToString:@"FocalLength"]) {
        val = CFBridgingRetain(st->isFront ? @(2.22f) : @(3.55f));
    } else if ([k isEqualToString:@"LensFNumber"]) {
        val = CFBridgingRetain(st->isFront ? @(2.0f) : @(1.8f));
    } else if ([k isEqualToString:@"PixelSize"]) {
        val = CFBridgingRetain(st->isFront ? @(1.0f) : @(1.22f));
    } else if ([k isEqualToString:@"SensorDimensions"]) {
        val = CFBridgingRetain(st->isFront ? @{ @"width": @3744, @"height": @3024 }
                                           : @{ @"width": @4224, @"height": @3168 });
    } else if ([k isEqualToString:@"WhiteBalanceGain"]) {
        val = CFBridgingRetain(@{ @"Red": @1.0f, @"Green": @1.0f, @"Blue": @1.0f });
    } else if ([k isEqualToString:@"SupportedColorSpaces"]) {
        val = CFBridgingRetain(@[ @0 ]);
    } else if ([k isEqualToString:@"VideoOutputsColorInfo"]) {
        NSArray<NSString *> *outs = @[ @"PrimaryScaler", @"SecondaryScaler", @"IntermediateTap",
                                       @"StillImage", @"StillImageIntermediateTap", @"StillImageRaw",
                                       @"Raw", @"ProResRaw", @"HueMap" ];
        NSMutableDictionary *colorMap = [NSMutableDictionary dictionaryWithCapacity:outs.count];
        for (NSString *outID in outs) colorMap[outID] = vcam_color_info_for_output(st, outID);
        val = CFBridgingRetain([colorMap copy]);
    } else if ([k isEqualToString:@"GeometricDistortionCorrectedRects"]) {
        const VCamJ820FormatSpec *table = st->isFront ? kViolinFrontFormats : kViolinBackFormats;
        const size_t count = st->isFront ? (sizeof(kViolinFrontFormats) / sizeof(kViolinFrontFormats[0]))
                                         : (sizeof(kViolinBackFormats) / sizeof(kViolinBackFormats[0]));
        size_t idx = (st->formatIndex >= 0 && (size_t)st->formatIndex < count) ? (size_t)st->formatIndex : 0u;
        int32_t outW = table[idx].sensorW, outH = table[idx].sensorH;
        if (st->outputConfigs && [(__bridge id)st->outputConfigs isKindOfClass:NSDictionary.class]) {
            id psRaw = ((__bridge NSDictionary *)st->outputConfigs)[@"PrimaryScaler"];
            if ([psRaw isKindOfClass:NSDictionary.class]) {
                int32_t cw = [psRaw[@"Width"] respondsToSelector:@selector(intValue)] ? [psRaw[@"Width"] intValue] : 0;
                int32_t ch = [psRaw[@"Height"] respondsToSelector:@selector(intValue)] ? [psRaw[@"Height"] intValue] : 0;
                if (cw > 0 && ch > 0) { outW = cw; outH = ch; }
            }
        }
        NSDictionary *rect = @{ @"X": @0.0, @"Y": @0.0, @"Width": @((double)outW), @"Height": @((double)outH) };
        val = CFBridgingRetain(@{ @"PrimaryScaler": rect, @"SecondaryScaler": rect,
                                  @"StillImage": rect, @"IntermediateTap": rect });
    } else if ([k isEqualToString:@"StyleEngineConfigurations"] ||
               [k isEqualToString:@"HistogramParams"] ||
               [k isEqualToString:@"SensorRawOutputBufferPools"] ||
               [k isEqualToString:@"SensorRawOutputRetainedBufferCounts"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @{});
    } else if ([k isEqualToString:@"SensorRawOutputBufferPoolRequirements"]) {
        val = CFBridgingRetain(vcam_sensor_raw_pool_requirements(st));
    } else if ([k isEqualToString:@"ActiveNondisruptiveSwitchingFormatsSensorRawOutputBufferPoolRequirements"]) {
        val = CFBridgingRetain(@[ vcam_sensor_raw_pool_requirements(st) ]);
    } else if ([k isEqualToString:@"SensorRawOutputBufferPool"]) {
        val = vcam_extra_or_cf(st->extraProps, key, NULL);
    } else if ([k isEqualToString:@"SensorRawOutputRetainedBufferCount"] ||
               [k isEqualToString:@"SceneClassifierVersion"] ||
               [k isEqualToString:@"MemoryPoolID"] ||
               [k isEqualToString:@"ColorSpace"] ||
               [k isEqualToString:@"VideoStabilizationStrength"] ||
               [k isEqualToString:@"AEStability"] ||
               [k isEqualToString:@"AEConvergenceSpeed"] ||
               [k isEqualToString:@"ExposureBias"] ||
               [k isEqualToString:@"ClientPriority"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @0);
    } else if ([k isEqualToString:@"MaximumFrameRateForSensorRawOutputBufferPoolRequirements"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @(st->maxFps));
    } else if ([k isEqualToString:@"MaxExposureDuration"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @(1.0 / 30.0));
    } else if ([k isEqualToString:@"ExposureMode"] ||
               [k isEqualToString:@"FocusMode"] ||
               [k isEqualToString:@"WhiteBalanceMode"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @2);
    } else if ([k isEqualToString:@"FrameMetadataEnabled"]) {
        val = vcam_extra_or_cf(st->extraProps, key, kCFBooleanTrue);
    } else if ([k isEqualToString:@"VibeMitigationEnabled"] ||
               [k isEqualToString:@"TemporalNoiseReductionEnabled"]) {
        val = vcam_extra_or_cf(st->extraProps, key, kCFBooleanFalse);
    } else if ([k isEqualToString:@"AutoFocusPositionSensorMode"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @0);
    } else if ([k isEqualToString:@"MaxZoomFactor"]) {
        val = CFBridgingRetain(@16.0);
    } else if ([k isEqualToString:@"CameraChannelIndex"]) {
        val = CFBridgingRetain(st->isFront ? @1 : @0);
    } else if ([k isEqualToString:@"VideoOutputsEnabled"]) {
        val = st->outputsEnabled ? CFRetain(st->outputsEnabled) : CFBridgingRetain(@{});
    } else if ([k isEqualToString:@"VideoOutputConfigurations"]) {
        val = st->outputConfigs ? CFRetain(st->outputConfigs) : CFBridgingRetain(vcam_default_output_configs());
    } else if ([k isEqualToString:@"VideoOutputHandlers"]) {
        val = st->outputHandlers ? CFRetain(st->outputHandlers) : CFBridgingRetain(@{});
    } else if ([k isEqualToString:@"BufferPoolsByOutput"]) {
        val = st->bufferPools ? CFRetain(st->bufferPools) : CFBridgingRetain(@{});
    } else if ([k isEqualToString:@"StillImageBufferQueue"]) {
        val = st->stillBufferQueue ? CFRetain(st->stillBufferQueue) : NULL;
    } else if ([k isEqualToString:@"VideoRecordingInProgress"]) {
        val = CFRetain(st->recordingInProgress ? kCFBooleanTrue : kCFBooleanFalse);
    } else if ([k isEqualToString:@"MultipleOutputSupportEnabled"]) {
        val = CFRetain(st->multiOutputEnabled ? kCFBooleanTrue : kCFBooleanFalse);
    } else if ([k isEqualToString:@"Clock"]) {
        val = CFRetain(CMClockGetHostTimeClock());
    } else if ([k isEqualToString:@"AEMaxGain"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @(16.0f));
    } else if ([k isEqualToString:@"Streaming_YCbCrMatrix"]) {
        val = vcam_extra_or_cf(st->extraProps, key, kCVImageBufferYCbCrMatrix_ITU_R_709_2);
    } else if ([k isEqualToString:@"ZoomFactor"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @1.0);
    } else if ([k isEqualToString:@"FlashMode"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @"ForceFlashOff");
    } else if (st->extraProps && CFDictionaryContainsKey((CFDictionaryRef)st->extraProps, key)) {
        CFTypeRef found = CFDictionaryGetValue((CFDictionaryRef)st->extraProps, key);
        val = found ? CFRetain(found) : NULL;
    } else {
        err = kVCamErrNotSupported;
    }
    os_unfair_lock_unlock(&st->lock);

    if (err == noErr) {
        *(CFTypeRef *)valueOut = val;
        static uint32_t sNullStrmCnt = 0u;
        if (!val && vcam_dedup_tag([NSString stringWithFormat:@"sn.%d.%@", st->isFront ? 1 : 0, k], &sNullStrmCnt, 8u)) {
            vcam_log("strm(%s) copyProp NULL key=%s", st->isFront ? "F" : "B", k.UTF8String ?: "?");
        }
        /* Compact 1-line summary of first 4 distinct Stream copyProp keys */
        static os_unfair_lock sStrmSeenLock = OS_UNFAIR_LOCK_INIT;
        static NSMutableArray<NSString *> *sStrmSeen = nil;
        static bool sStrmSeenLogged = false;
        NSString *sSummary = nil;
        os_unfair_lock_lock(&sStrmSeenLock);
        if (!sStrmSeenLogged) {
            if (!sStrmSeen) sStrmSeen = [NSMutableArray arrayWithCapacity:4u];
            if (![sStrmSeen containsObject:k]) {
                [sStrmSeen addObject:k];
                if (sStrmSeen.count >= 4u) {
                    sSummary = [sStrmSeen componentsJoinedByString:@","];
                    sStrmSeenLogged = true;
                }
            }
        }
        os_unfair_lock_unlock(&sStrmSeenLock);
        if (sSummary) vcam_log("strm copyProp keys=[%s]", sSummary.UTF8String ?: "?");
    } else {
        vcam_log_unknown_prop(st->isFront ? "StreamFront" : "StreamBack", "copyProp", key);
    }
    return err;
}

static OSStatus vcam_stream_set_property(VCamBaseObjectRef obj, CFStringRef key, CFTypeRef value)
{
    if (!obj || !key) return kVCamErrParam;
    VCamStreamStorage *st = (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return kVCamErrParam;
    NSString *k = (__bridge NSString *)key;
    bool triggerStill = false;
    NSDictionary *stillOpts = nil;

    os_unfair_lock_lock(&st->lock);
    if (st->invalidated) {
        os_unfair_lock_unlock(&st->lock);
        return kVCamErrInvalidated;
    }
    if ([k isEqualToString:@"FormatIndex"]) {
        if (value && [(__bridge id)value isKindOfClass:NSNumber.class]) st->formatIndex = [(__bridge NSNumber *)value intValue];
    } else if ([k isEqualToString:@"MinimumFrameRate"]) {
        if (value && [(__bridge id)value isKindOfClass:NSNumber.class]) {
            double v = [(__bridge NSNumber *)value doubleValue];
            if (v >= 1.0 && v <= 60.0) st->minFps = v;
        }
    } else if ([k isEqualToString:@"MaximumFrameRate"]) {
        if (value && [(__bridge id)value isKindOfClass:NSNumber.class]) {
            double v = [(__bridge NSNumber *)value doubleValue];
            if (v >= 1.0 && v <= 60.0 && st->maxFps != v) { st->maxFps = v; vcam_retime_locked(st); }
        }
    } else if ([k isEqualToString:@"MaximumAllowedFrameRate"]) {
        if (value && [(__bridge id)value isKindOfClass:NSNumber.class]) {
            double v = [(__bridge NSNumber *)value doubleValue];
            if (v >= 1.0 && v <= 60.0 && st->maxAllowedFps != v) { st->maxAllowedFps = v; vcam_retime_locked(st); }
        }
    } else if ([k isEqualToString:@"VideoOutputsEnabled"]) {
        vcam_cf_replace(&st->outputsEnabled, value);
    } else if ([k isEqualToString:@"VideoOutputConfigurations"]) {
        if (!value) {
            vcam_cf_replace(&st->outputConfigs, (__bridge CFTypeRef)vcam_default_output_configs());
        } else {
            NSDictionary *merged = vcam_merge_output_configs(st->outputConfigs, value);
            if (st->outputConfigs) CFRelease(st->outputConfigs);
            st->outputConfigs = CFBridgingRetain(merged);
        }
    } else if ([k isEqualToString:@"VideoOutputHandlers"]) {
        vcam_cf_replace(&st->outputHandlers, value);
    } else if ([k isEqualToString:@"BufferPoolsByOutput"]) {
        vcam_cf_replace(&st->bufferPools, value);
    } else if ([k isEqualToString:@"StillImageBufferQueue"]) {
        vcam_cf_replace(&st->stillBufferQueue, value);
    } else if ([k isEqualToString:@"StillImageCaptureNow"] ||
               [k isEqualToString:@"StillImageCaptureNowAfterAutofocusTimeout"]) {
        triggerStill = true;
        if (value && [(__bridge id)value isKindOfClass:NSDictionary.class]) {
            stillOpts = [(__bridge NSDictionary *)value copy];
        }
    } else if ([k isEqualToString:@"VideoRecordingInProgress"]) {
        if (value && [(__bridge id)value respondsToSelector:@selector(boolValue)]) {
            st->recordingInProgress = [(__bridge id)value boolValue];
        }
    } else if ([k isEqualToString:@"MultipleOutputSupportEnabled"]) {
        if (value && [(__bridge id)value respondsToSelector:@selector(boolValue)]) {
            st->multiOutputEnabled = [(__bridge id)value boolValue];
        }
    } else {
        if (!st->extraProps) {
            st->extraProps = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
                                                       &kCFTypeDictionaryKeyCallBacks,
                                                       &kCFTypeDictionaryValueCallBacks);
        }
        if (st->extraProps) {
            if (value) CFDictionarySetValue((CFMutableDictionaryRef)st->extraProps, key, value);
            else CFDictionaryRemoveValue((CFMutableDictionaryRef)st->extraProps, key);
        }
        bool isKnownExtra = ([k isEqualToString:@"SensorRawOutputBufferPool"] ||
                             [k isEqualToString:@"SensorRawOutputBufferPools"] ||
                             [k isEqualToString:@"SensorRawOutputRetainedBufferCount"] ||
                             [k isEqualToString:@"SensorRawOutputRetainedBufferCounts"] ||
                             [k isEqualToString:@"MaximumFrameRateForSensorRawOutputBufferPoolRequirements"] ||
                             [k isEqualToString:@"SceneClassifierVersion"] ||
                             [k isEqualToString:@"AEMaxGain"] ||
                             [k isEqualToString:@"MemoryPoolID"] ||
                             [k isEqualToString:@"ColorSpace"] ||
                             [k isEqualToString:@"Streaming_YCbCrMatrix"] ||
                             [k isEqualToString:@"ZoomFactor"] ||
                             [k isEqualToString:@"MaxExposureDuration"] ||
                             [k isEqualToString:@"ExposureMode"] ||
                             [k isEqualToString:@"FocusMode"] ||
                             [k isEqualToString:@"WhiteBalanceMode"] ||
                             [k isEqualToString:@"FlashMode"] ||
                             [k isEqualToString:@"AEStability"] ||
                             [k isEqualToString:@"AEConvergenceSpeed"] ||
                             [k isEqualToString:@"ExposureBias"] ||
                             [k isEqualToString:@"HistogramParams"] ||
                             [k isEqualToString:@"VideoStabilizationStrength"] ||
                             [k isEqualToString:@"FrameMetadataEnabled"] ||
                             [k isEqualToString:@"ClientPriority"] ||
                             [k isEqualToString:@"VibeMitigationEnabled"] ||
                             [k isEqualToString:@"TemporalNoiseReductionEnabled"] ||
                             [k isEqualToString:@"AutoFocusPositionSensorMode"] ||
                             [k isEqualToString:@"StyleEngineConfigurations"]);
        if (!isKnownExtra && [k containsString:@"Still"]) {
            vcam_log_unknown_prop(st->isFront ? "StreamFront" : "StreamBack", "setProp", key);
        }
    }
    os_unfair_lock_unlock(&st->lock);

    if (triggerStill) {
        NSString *okeys = stillOpts ? [[stillOpts allKeys] componentsJoinedByString:@","] : @"-";
        id sid = stillOpts ? (stillOpts[@"SettingsID"] ?: stillOpts[@"CaptureSettingsID"]) : nil;
        id ctype = stillOpts ? (stillOpts[@"StillImageCaptureType"] ?: stillOpts[@"CaptureType"]) : nil;
        vcam_log("STILL trigger(%s) %s sid=%s type=%s keys=[%.64s]",
                 st->isFront ? "Front" : "Back", k.UTF8String ?: "?",
                 sid ? ([sid description].UTF8String ?: "?") : "-",
                 ctype ? ([ctype description].UTF8String ?: "?") : "-",
                 okeys.UTF8String ?: "-");
    }

    /* Compact rate-limited lifecycle breadcrumbs for live silicon bring-up */
    static unsigned sSetPropLogs = 0u;
    if ([k isEqualToString:@"VideoOutputsEnabled"] ||
        [k isEqualToString:@"VideoOutputConfigurations"] ||
        [k isEqualToString:@"VideoOutputHandlers"] ||
        [k isEqualToString:@"FormatIndex"]) {
        if (__atomic_fetch_add(&sSetPropLogs, 1u, __ATOMIC_RELAXED) < 18u) {
            if ([k isEqualToString:@"FormatIndex"] && value && [(__bridge id)value isKindOfClass:NSNumber.class]) {
                vcam_log("stream(%s) set FormatIndex=%d", st->isFront ? "Front" : "Back",
                         [(__bridge NSNumber *)value intValue]);
            } else if (value && [(__bridge id)value isKindOfClass:NSDictionary.class]) {
                NSDictionary *d = (__bridge NSDictionary *)value;
                NSString *keys = [[d allKeys] componentsJoinedByString:@","];
                if ([k isEqualToString:@"VideoOutputConfigurations"]) {
                    NSDictionary *ps = [d[@"PrimaryScaler"] isKindOfClass:NSDictionary.class] ? d[@"PrimaryScaler"] : nil;
                    NSDictionary *si = [d[@"StillImage"] isKindOfClass:NSDictionary.class] ? d[@"StillImage"] : nil;
                    id pw = ps ? (ps[@"Width"] ?: ps[@"OutputWidth"]) : nil;
                    id ph = ps ? (ps[@"Height"] ?: ps[@"OutputHeight"]) : nil;
                    id pf = ps ? (ps[@"PixelFormat"] ?: ps[@"OutputPixelFormat"]) : nil;
                    id sw = si ? (si[@"Width"] ?: si[@"OutputWidth"]) : nil;
                    id sh = si ? (si[@"Height"] ?: si[@"OutputHeight"]) : nil;
                    id sf = si ? (si[@"PixelFormat"] ?: si[@"OutputPixelFormat"]) : nil;
                    vcam_log("stream(%s) set Voc PS=%ux%u/0x%x(p=%d) SI=%ux%u/0x%x(p=%d)",
                             st->isFront ? "Front" : "Back",
                             [pw respondsToSelector:@selector(unsignedIntValue)] ? [pw unsignedIntValue] : 0u,
                             [ph respondsToSelector:@selector(unsignedIntValue)] ? [ph unsignedIntValue] : 0u,
                             [pf respondsToSelector:@selector(unsignedIntValue)] ? [pf unsignedIntValue] : 0u,
                             (ps && ps[@"BufferPool"]) ? 1 : 0,
                             [sw respondsToSelector:@selector(unsignedIntValue)] ? [sw unsignedIntValue] : 0u,
                             [sh respondsToSelector:@selector(unsignedIntValue)] ? [sh unsignedIntValue] : 0u,
                             [sf respondsToSelector:@selector(unsignedIntValue)] ? [sf unsignedIntValue] : 0u,
                             (si && si[@"BufferPool"]) ? 1 : 0);
                } else if ([k isEqualToString:@"VideoOutputHandlers"]) {
                    NSDictionary *psh = [d[@"PrimaryScaler"] isKindOfClass:NSDictionary.class] ? d[@"PrimaryScaler"] : nil;
                    NSDictionary *sih = [d[@"StillImage"] isKindOfClass:NSDictionary.class] ? d[@"StillImage"] : nil;
                    vcam_log("stream(%s) set Voh n=%lu PS(PB=%d,SB=%d) SI(PB=%d,SB=%d)",
                             st->isFront ? "Front" : "Back", (unsigned long)d.count,
                             (psh && psh[@"PixelBufferHandler"]) ? 1 : 0,
                             (psh && (psh[@"SampleBufferHandler"] || psh[@"DataBufferHandler"])) ? 1 : 0,
                             (sih && sih[@"PixelBufferHandler"]) ? 1 : 0,
                             (sih && (sih[@"SampleBufferHandler"] || sih[@"DataBufferHandler"])) ? 1 : 0);
                } else {
                    vcam_log("stream(%s) set %s keys=[%s]", st->isFront ? "Front" : "Back",
                             k.UTF8String ?: "?", keys.UTF8String ?: "");
                }
            } else {
                vcam_log("stream(%s) set %s val=%s", st->isFront ? "Front" : "Back",
                         k.UTF8String ?: "?", value ? "obj" : "nil");
            }
        }
    }

    if (triggerStill && st->queue) {
        dispatch_queue_t q = (__bridge dispatch_queue_t)st->queue;
        CFRetain(obj);
        dispatch_async(q, ^{
            vcam_deliver_frame(st, true, stillOpts);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ CFRelease(obj); });
        });
    }
    return noErr;
}

static OSStatus vcam_stream_start(VCamBaseObjectRef obj)
{
    if (!obj) return kVCamErrParam;
    VCamStreamStorage *st = (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return kVCamErrParam;

    os_unfair_lock_lock(&st->lock);
    if (st->invalidated) { os_unfair_lock_unlock(&st->lock); return kVCamErrInvalidated; }
    if (st->running) { os_unfair_lock_unlock(&st->lock); return noErr; }
    double fps = (st->maxFps > 0.0) ? st->maxFps : 30.0;
    if (fps > st->maxAllowedFps) fps = st->maxAllowedFps;
    if (st->isFront && fps > 30.0) fps = 30.0;
    if (fps < 1.0) fps = 30.0;
    uint64_t intervalNs = (uint64_t)(1000000000.0 / fps);
    st->lastHwSeq = 0ULL;
    st->running = true;
    dispatch_queue_t q = (__bridge dispatch_queue_t)st->queue;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, intervalNs, intervalNs / 10u);
    dispatch_source_set_event_handler(timer, ^{ vcam_deliver_frame(st, false, nil); });
    st->timer = (void *)CFBridgingRetain(timer);
    dispatch_resume(timer);
    os_unfair_lock_unlock(&st->lock);

    vcam_log("stream(%s) START fps=%.1f", st->isFront ? "Front-OV32D" : "Back-S5KJN1", fps);
    if (gCMNotifCenter && gCMNotifPost) {
        gCMNotifPost(gCMNotifCenter(), CFSTR("StreamStarted"), obj, NULL);
    }
    return noErr;
}

static OSStatus vcam_stream_stop(VCamBaseObjectRef obj)
{
    if (!obj) return kVCamErrParam;
    VCamStreamStorage *st = (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return kVCamErrParam;

    os_unfair_lock_lock(&st->lock);
    bool wasRunning = st->running;
    vcam_stream_stop_timer_locked(st);
    os_unfair_lock_unlock(&st->lock);

    if (wasRunning) {
        vcam_hw_release_owner(st);
        vcam_log("stream(%s) STOP frames=%llu poolDrops=%llu noPoolDrops=%llu tornDrops=%llu",
                 st->isFront ? "Front-OV32D" : "Back-S5KJN1",
                 (unsigned long long)__atomic_load_n(&st->framesSent, __ATOMIC_RELAXED),
                 (unsigned long long)__atomic_load_n(&st->poolDrops, __ATOMIC_RELAXED),
                 (unsigned long long)__atomic_load_n(&st->noPoolDrops, __ATOMIC_RELAXED),
                 (unsigned long long)__atomic_load_n(&gHwTornDrops, __ATOMIC_RELAXED));
        if (gCMNotifCenter && gCMNotifPost) {
            gCMNotifPost(gCMNotifCenter(), CFSTR("StreamStopped"), obj, NULL);
        }
    }
    return noErr;
}

static OSStatus vcam_stream_add_attachments(VCamBaseObjectRef obj, CMSampleBufferRef sampleBuffer, CFDictionaryRef options)
{
    (void)options;
    if (!obj || !sampleBuffer) return noErr;
    VCamStreamStorage *st = (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return noErr;
    if (!CMGetAttachment(sampleBuffer, CFSTR("MetadataDictionary"), NULL)) {
        os_unfair_lock_lock(&st->lock);
        int32_t fmtIdx = st->formatIndex;
        double maxFps = st->maxFps;
        os_unfair_lock_unlock(&st->lock);
        CMTime pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer);
        if (!CMTIME_IS_VALID(pts)) pts = CMClockGetTime(CMClockGetHostTimeClock());
        uint64_t seq = __atomic_load_n(&st->framesSent, __ATOMIC_RELAXED);
        NSMutableDictionary *meta = vcam_make_frame_metadata(st, fmtIdx, maxFps, pts, seq, CMSampleBufferGetImageBuffer(sampleBuffer));
        CMSetAttachment(sampleBuffer, CFSTR("MetadataDictionary"), (__bridge CFDictionaryRef)meta,
                        kCMAttachmentMode_ShouldPropagate);
    }
    return noErr;
}

static OSStatus vcam_stream_v3_prepare(VCamBaseObjectRef obj)
{
    VCamStreamStorage *st = obj ? (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(obj) : NULL;
    static unsigned sPrepLogs = 0u;
    if (__atomic_fetch_add(&sPrepLogs, 1u, __ATOMIC_RELAXED) < 8u) {
        vcam_log("stream(%s) v3Prepare -> 0", (st && st->isFront) ? "Front" : "Back");
    }
    return noErr;
}

static const VCamCMBaseClass kViolinStreamBaseClass = {
    .version = 1,
    .derivedStorageSize = sizeof(VCamStreamStorage),
    .reserved = NULL,
    .invalidate = vcam_stream_invalidate,
    .finalize = vcam_stream_finalize,
    .copyDebugDescription = vcam_stream_copy_debug,
    .copyProperty = vcam_stream_copy_property,
    .setProperty = vcam_stream_set_property,
};

static const VCamFigCaptureStreamClass kViolinStreamClass = {
    .version = 3,
    .start = vcam_stream_start,
    .stop = vcam_stream_stop,
    .addAttachments = vcam_stream_add_attachments,
    .v3Prepare = vcam_stream_v3_prepare,
};

static const VCamFigCaptureStreamVTable kViolinStreamVTable = {
    .version = 0,
    .baseClass = &kViolinStreamBaseClass,
    .stream = &kViolinStreamClass,
};

static OSStatus vcam_create_stream(CFAllocatorRef allocator, bool isFront, VCamBaseObjectRef *outStream)
{
    VCamBaseObjectRef stream = NULL;
    OSStatus err = gCMDerivedObjectCreate(allocator, &kViolinStreamVTable, gStreamClassID(), &stream);
    if (err != noErr || !stream) return err ? err : kVCamErrParam;

    VCamStreamStorage *st = (VCamStreamStorage *)gCMBaseObjectGetDerivedStorage(stream);
    memset(st, 0, sizeof(*st));
    st->selfRef = stream;
    st->lock = OS_UNFAIR_LOCK_INIT;
    st->isFront = isFront;
    st->formatIndex = 0;
    st->minFps = 15.0;
    st->maxFps = 30.0;
    st->maxAllowedFps = isFront ? 30.0 : 60.0;
    st->multiOutputEnabled = true;
    st->portType = CFRetain(isFront ? CFSTR("PortTypeFrontSuperWide") : CFSTR("PortTypeBack"));
    st->supportedProps = CFBridgingRetain(vcam_stream_supported_properties());
    st->outputConfigs = CFBridgingRetain(vcam_default_output_configs());

    const VCamJ820FormatSpec *table = isFront ? kViolinFrontFormats : kViolinBackFormats;
    const size_t count = isFront ? (sizeof(kViolinFrontFormats) / sizeof(kViolinFrontFormats[0]))
                                 : (sizeof(kViolinBackFormats) / sizeof(kViolinBackFormats[0]));
    NSMutableArray *fmts = [NSMutableArray arrayWithCapacity:count];
    for (size_t i = 0u; i < count; ++i) {
        NSDictionary *entry = vcam_make_format_entry(&table[i], isFront);
        if (entry) [fmts addObject:entry];
    }
    st->supportedFormats = CFBridgingRetain([fmts copy]);
    st->moduleInfo = CFBridgingRetain(@{
        @"ModuleManufacturer": @"Xiaomi-Violin",
        @"sensorID": isFront ? @(XRING_CAM_J820_SENSOR_ID_FRONT) : @(XRING_CAM_J820_SENSOR_ID_BACK),
        @"SensorID": isFront ? @(XRING_CAM_J820_SENSOR_ID_FRONT) : @(XRING_CAM_J820_SENSOR_ID_BACK),
        @"ModuleActuatorID": @0,
        @"ModuleLensID": @0,
        @"ModuleIntegratorID": @0,
        @"ModuleFocusID": @0,
        @"ModuleIRFilterID": @0,
        @"ModuleSerialNumberString": isFront ? @"VIOLINOV32D001" : @"VIOLINS5KJN1001",
        @"SensorSerialNumberString": isFront ? @"VIOLINFS0001" : @"VIOLINBS0001",
        @"SensorDieSerialNumberString": isFront ? @"VIOLINFD0001" : @"VIOLINBD0001",
        @"ModuleBuildNumberString": @"1",
        @"SensorWidth": isFront ? @3744 : @4224,
        @"SensorHeight": isFront ? @3024 : @3168,
    });
    dispatch_queue_t q = dispatch_queue_create(isFront ? "org.unixnu.violin.camera.front" : "org.unixnu.violin.camera.back",
                                               DISPATCH_QUEUE_SERIAL);
    st->queue = (void *)CFBridgingRetain(q);
    *outStream = stream;
    return noErr;
}

/* ============================================================================
 * FigCaptureDevice Implementation
 * ============================================================================ */
typedef struct {
    os_unfair_lock lock;
    bool invalidated;
    int32_t clientPriority;
    CFTypeRef streamArray;    /* CFArrayRef of [Back (0x0405), FrontSuperWide (0x0814)] */
    CFTypeRef supportedProps;
    CFTypeRef extraProps;
} VCamDeviceStorage;

static NSDictionary *vcam_device_supported_properties(void)
{
    return @{
        @"SupportedPropertiesDictionary": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"StreamArray": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"Clock": vcam_prop_desc(@"Clock", @"ReadOnly"),
        @"FirmwareLoaded": vcam_prop_desc(@"Boolean", @"ReadOnly"),
        @"Hidden": vcam_prop_desc(@"Boolean", @"ReadOnly"),
        @"UniqueID": vcam_prop_desc(@"String", @"ReadOnly"),
        @"Manufacturer": vcam_prop_desc(@"String", @"ReadOnly"),
        @"LocalizedName": vcam_prop_desc(@"String", @"ReadOnly"),
        @"NonLocalizedName": vcam_prop_desc(@"String", @"ReadOnly"),
        @"SupportedISPProcessionSessionTypes": vcam_prop_desc(@"Collection", @"ReadOnly"),
        @"MemoryPoolID": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"ClientPriority": vcam_prop_desc(@"Number", @"ReadWrite"),
        @"ClientIsActive": vcam_prop_desc(@"Boolean", @"ReadWrite"),
        @"ActiveClientAuditToken": vcam_prop_desc(@"Data", @"ReadWrite"),
        @"ClientApplicationIDType": vcam_prop_desc(@"Number", @"ReadWrite"),
    };
}

static void vcam_device_invalidate(VCamBaseObjectRef obj)
{
    VCamDeviceStorage *st = (VCamDeviceStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return;
    bool first = false;
    os_unfair_lock_lock(&st->lock);
    if (!st->invalidated) {
        st->invalidated = true;
        first = true;
    }
    os_unfair_lock_unlock(&st->lock);
    static unsigned sInvLogs = 0u;
    if (first && __atomic_fetch_add(&sInvLogs, 1u, __ATOMIC_RELAXED) < 6u) {
        vcam_log("dev(%p) invalidate", obj);
    }
}

static void vcam_device_finalize(VCamBaseObjectRef obj)
{
    VCamDeviceStorage *st = (VCamDeviceStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return;
    vcam_device_invalidate(obj);
    if (st->streamArray) { CFRelease(st->streamArray); st->streamArray = NULL; }
    if (st->supportedProps) { CFRelease(st->supportedProps); st->supportedProps = NULL; }
    if (st->extraProps) { CFRelease(st->extraProps); st->extraProps = NULL; }
}

static CFStringRef vcam_device_copy_debug(VCamBaseObjectRef obj)
{
    return CFStringCreateWithFormat(kCFAllocatorDefault, NULL, CFSTR("<ViolinISPCaptureDevice %p>"), obj);
}

static OSStatus vcam_device_copy_property(VCamBaseObjectRef obj, CFStringRef key, CFAllocatorRef alloc, void *valueOut)
{
    (void)alloc;
    if (!obj || !key || !valueOut) return kVCamErrParam;
    VCamDeviceStorage *st = (VCamDeviceStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return kVCamErrParam;

    os_unfair_lock_lock(&st->lock);
    if (st->invalidated) { os_unfair_lock_unlock(&st->lock); return kVCamErrInvalidated; }
    CFTypeRef val = NULL;
    OSStatus err = noErr;
    NSString *k = (__bridge NSString *)key;

    if ([k isEqualToString:@"SupportedPropertiesDictionary"]) {
        val = st->supportedProps ? CFRetain(st->supportedProps) : NULL;
    } else if ([k isEqualToString:@"StreamArray"]) {
        val = st->streamArray ? CFRetain(st->streamArray) : NULL;
    } else if ([k isEqualToString:@"Clock"]) {
        val = CFRetain(CMClockGetHostTimeClock());
    } else if ([k isEqualToString:@"FirmwareLoaded"]) {
        val = CFRetain(kCFBooleanTrue);
    } else if ([k isEqualToString:@"Hidden"]) {
        val = CFRetain(kCFBooleanFalse);
    } else if ([k isEqualToString:@"UniqueID"]) {
        val = CFRetain(CFSTR("ViolinXringO1ISPCameraDevice"));
    } else if ([k isEqualToString:@"Manufacturer"]) {
        val = CFRetain(CFSTR("Xiaomi"));
    } else if ([k isEqualToString:@"LocalizedName"] || [k isEqualToString:@"NonLocalizedName"]) {
        val = CFRetain(CFSTR("Xiaomi Pad 7S Pro Camera"));
    } else if ([k isEqualToString:@"SupportedISPProcessionSessionTypes"]) {
        val = CFBridgingRetain(@[]);
    } else if ([k isEqualToString:@"ClientPriority"]) {
        val = CFBridgingRetain(@(st->clientPriority));
    } else if ([k isEqualToString:@"ClientIsActive"]) {
        val = vcam_extra_or_cf(st->extraProps, key, kCFBooleanFalse);
    } else if ([k isEqualToString:@"ActiveClientAuditToken"]) {
        val = vcam_extra_or_cf(st->extraProps, key, NULL);
    } else if ([k isEqualToString:@"ClientApplicationIDType"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @0);
    } else if ([k isEqualToString:@"MemoryPoolID"]) {
        val = vcam_extra_or_obj(st->extraProps, key, @0);
    } else if (st->extraProps && CFDictionaryContainsKey((CFDictionaryRef)st->extraProps, key)) {
        CFTypeRef found = CFDictionaryGetValue((CFDictionaryRef)st->extraProps, key);
        val = found ? CFRetain(found) : NULL;
    } else {
        err = kVCamErrNotSupported;
    }
    os_unfair_lock_unlock(&st->lock);

    if (err == noErr) {
        *(CFTypeRef *)valueOut = val;
        static uint32_t sNullDevCnt = 0u;
        if (!val && vcam_dedup_tag([NSString stringWithFormat:@"dn.%@", k], &sNullDevCnt, 8u)) {
            vcam_log("dev copyProp NULL key=%s", k.UTF8String ?: "?");
        }
        /* Compact 1-line summary of first 4 distinct Device copyProp keys */
        static os_unfair_lock sDevSeenLock = OS_UNFAIR_LOCK_INIT;
        static NSMutableArray<NSString *> *sDevSeen = nil;
        static bool sDevSeenLogged = false;
        NSString *summary = nil;
        os_unfair_lock_lock(&sDevSeenLock);
        if (!sDevSeenLogged) {
            if (!sDevSeen) sDevSeen = [NSMutableArray arrayWithCapacity:4u];
            if (![sDevSeen containsObject:k]) {
                [sDevSeen addObject:k];
                if (sDevSeen.count >= 4u) {
                    summary = [sDevSeen componentsJoinedByString:@","];
                    sDevSeenLogged = true;
                }
            }
        }
        os_unfair_lock_unlock(&sDevSeenLock);
        if (summary) vcam_log("dev copyProp keys=[%s]", summary.UTF8String ?: "?");
    } else {
        vcam_log_unknown_prop("Device", "copyProp", key);
    }
    return err;
}

static OSStatus vcam_device_set_property(VCamBaseObjectRef obj, CFStringRef key, CFTypeRef value)
{
    if (!obj || !key) return kVCamErrParam;
    VCamDeviceStorage *st = (VCamDeviceStorage *)gCMBaseObjectGetDerivedStorage(obj);
    if (!st) return kVCamErrParam;
    NSString *k = (__bridge NSString *)key;

    os_unfair_lock_lock(&st->lock);
    if (st->invalidated) { os_unfair_lock_unlock(&st->lock); return kVCamErrInvalidated; }
    if ([k isEqualToString:@"ClientPriority"]) {
        if (value && [(__bridge id)value isKindOfClass:NSNumber.class]) {
            st->clientPriority = [(__bridge NSNumber *)value intValue];
        }
    } else {
        if (!st->extraProps) {
            st->extraProps = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
                                                       &kCFTypeDictionaryKeyCallBacks,
                                                       &kCFTypeDictionaryValueCallBacks);
        }
        if (st->extraProps) {
            if (value) CFDictionarySetValue((CFMutableDictionaryRef)st->extraProps, key, value);
            else CFDictionaryRemoveValue((CFMutableDictionaryRef)st->extraProps, key);
        }
    }
    os_unfair_lock_unlock(&st->lock);
    static uint32_t sDevSetCnt = 0u;
    if (vcam_dedup_tag([NSString stringWithFormat:@"ds.%@", k], &sDevSetCnt, 10u)) {
        vcam_log("dev setProp key=%s val=%s", k.UTF8String ?: "?", value ? "set" : "nil");
    }
    return noErr;
}

static OSStatus vcam_device_copy_sync_group(VCamBaseObjectRef dev, CFArrayRef streams, CFTypeRef *groupOut)
{
    (void)dev;
    if (groupOut) *groupOut = NULL;
    static unsigned sSyncLogs = 0u;
    if (__atomic_fetch_add(&sSyncLogs, 1u, __ATOMIC_RELAXED) < 6u) {
        vcam_log("dev copySyncGroup n=%ld -> -12782", streams ? (long)CFArrayGetCount(streams) : 0L);
    }
    return kVCamErrNotSupported;
}

static OSStatus vcam_device_request_control(VCamBaseObjectRef dev, CFArrayRef streams, CFDictionaryRef options)
{
    (void)options;
    static unsigned sReqLogs = 0u;
    if (__atomic_fetch_add(&sReqLogs, 1u, __ATOMIC_RELAXED) < 8u) {
        vcam_log("dev(%p) requestControl n=%ld -> 0", dev, streams ? (long)CFArrayGetCount(streams) : 0L);
    }
    return noErr;
}

static OSStatus vcam_device_relinquish_control(VCamBaseObjectRef dev, CFArrayRef streams, CFDictionaryRef options)
{
    (void)options;
    static unsigned sRelLogs = 0u;
    if (__atomic_fetch_add(&sRelLogs, 1u, __ATOMIC_RELAXED) < 6u) {
        vcam_log("dev(%p) relinquishControl n=%ld -> 0", dev, streams ? (long)CFArrayGetCount(streams) : 0L);
    }
    return noErr;
}

/* ============================================================================
 * Wave 3.50 Software NV12 Fallback for BWPixelTransferNode & Landscape Orientation
 * ============================================================================ */
typedef struct {
    uint8_t mirrored;
    uint8_t _pad[3];
    int32_t rotationDegrees;
    int32_t width;
    int32_t height;
} VCamVideoTransform;

static bool vcam_read_ivar_bool(id obj, const char *name, bool defVal)
{
    if (!obj || !name) return defVal;
    Ivar iv = class_getInstanceVariable(object_getClass(obj), name);
    if (!iv) return defVal;
    return (*(const uint8_t *)((const char *)(__bridge void *)obj + ivar_getOffset(iv))) != 0u;
}

static int32_t vcam_read_ivar_i32(id obj, const char *name, int32_t defVal)
{
    if (!obj || !name) return defVal;
    Ivar iv = class_getInstanceVariable(object_getClass(obj), name);
    if (!iv) return defVal;
    return *(const int32_t *)((const char *)(__bridge void *)obj + ivar_getOffset(iv));
}

static uint64_t vcam_read_ivar_u64(id obj, const char *name, uint64_t defVal)
{
    if (!obj || !name) return defVal;
    Ivar iv = class_getInstanceVariable(object_getClass(obj), name);
    if (!iv) return defVal;
    return *(const uint64_t *)((const char *)(__bridge void *)obj + ivar_getOffset(iv));
}

/* Wave 3.54: Normalize J820 portrait-panel preview BWPixelTransferNode configuration BEFORE
 * format negotiation (didSelectFormat:forInput:) and live start (prepareForCurrentConfigurationToBecomeLive)
 * so BWImageQueueSinkNode and AVCaptureVideoPreviewLayer see true 4:3 landscape (2232x1674 Rear /
 * 2736x2052 Front) instead of 3:4 portrait (eliminating the 1.78x ResizeAspectFill preview zoom!). */
static void vcam_xfer_normalize_landscape_cfg(id o, const char *phase)
{
    if (!o) return;
    uint64_t ow = vcam_read_ivar_u64(o, "_outputWidth", 0ULL);
    uint64_t oh = vcam_read_ivar_u64(o, "_outputHeight", 0ULL);
    int rot = vcam_read_ivar_i32(o, "_rotationDegrees", 0);
    bool fh = vcam_read_ivar_bool(o, "_flipHorizontal", false);
    bool fv = vcam_read_ivar_bool(o, "_flipVertical", false);
    const int crop = vcam_read_ivar_i32(o, "_cropMode", 0);
    const uint64_t origOw = ow, origOh = oh;
    const int origRot = rot;
    const bool origFh = fh, origFv = fv;
    if (!xring_cam_landscape_normalize_xfer_cfg(&ow, &oh, &rot, &fh, &fv, crop)) {
        return;
    }
    SEL sOw = sel_registerName("setOutputWidth:");
    SEL sOh = sel_registerName("setOutputHeight:");
    SEL sRot = sel_registerName("setRotationDegrees:");
    SEL sFh = sel_registerName("setFlipHorizontal:");
    SEL sFv = sel_registerName("setFlipVertical:");
    if ([o respondsToSelector:sOw]) ((void (*)(id, SEL, uint64_t))objc_msgSend)(o, sOw, ow);
    if ([o respondsToSelector:sOh]) ((void (*)(id, SEL, uint64_t))objc_msgSend)(o, sOh, oh);
    if ([o respondsToSelector:sRot]) ((void (*)(id, SEL, int))objc_msgSend)(o, sRot, rot);
    if ([o respondsToSelector:sFh]) ((void (*)(id, SEL, BOOL))objc_msgSend)(o, sFh, fh ? YES : NO);
    if ([o respondsToSelector:sFv]) ((void (*)(id, SEL, BOOL))objc_msgSend)(o, sFv, fv ? YES : NO);
    Ivar ivVod = class_getInstanceVariable(object_getClass(o), "_validOutputDimensions");
    if (ivVod) {
        int32_t *vod = (int32_t *)((char *)(__bridge void *)o + ivar_getOffset(ivVod));
        if (vod[0] > 0 && vod[1] > 0 && vod[0] < vod[1]) {
            int32_t tmp = vod[0]; vod[0] = vod[1]; vod[1] = tmp;
        }
    }
    static unsigned sNormLogs = 0u;
    if (__atomic_fetch_add(&sNormLogs, 1u, __ATOMIC_RELAXED) < 16u) {
        vcam_log("Xfer LANDSCAPE-CFG(%s) out=%llux%llu->%llux%llu rot=%d->%d fH=%d->%d fV=%d->%d",
                 phase ?: "?",
                 (unsigned long long)origOw, (unsigned long long)origOh,
                 (unsigned long long)ow, (unsigned long long)oh,
                 origRot, rot,
                 origFh ? 1 : 0, fh ? 1 : 0,
                 origFv ? 1 : 0, fv ? 1 : 0);
    }
}

/* Wave 3.54: Subtract J820 portrait-panel +90 deg CW offset on FigCaptureStillImageSettings
 * at BWStillImageCoordinatorNode entry (once per settingsID) so main image, preview, thumbnail,
 * and HEIC EXIF/irot are 100% consistent upright landscape (EXIF 1, no irot, zero -16990). */
static int64_t gLastStillOrientAdjSid = 0;

static void vcam_still_unrotate_settings(id sObj, int64_t sid)
{
    if (!sObj) return;
    if (sid > 0) {
        int64_t prev = __atomic_exchange_n(&gLastStillOrientAdjSid, sid, __ATOMIC_ACQ_REL);
        if (prev == sid) return;
    }
    SEL gOutRot = sel_registerName("outputRotationDegrees");
    SEL reqSel = sel_registerName("requestedSettings");
    if (![sObj respondsToSelector:gOutRot] && [sObj respondsToSelector:reqSel]) {
        id inner = ((id (*)(id, SEL))objc_msgSend)(sObj, reqSel);
        if (inner) sObj = inner;
    }
    SEL sOutRot = sel_registerName("setOutputRotationDegrees:");
    SEL gPrevRot = sel_registerName("previewRotationDegrees");
    SEL sPrevRot = sel_registerName("setPreviewRotationDegrees:");
    SEL gOw = sel_registerName("outputWidth");
    SEL gOh = sel_registerName("outputHeight");
    SEL sOw = sel_registerName("setOutputWidth:");
    SEL sOh = sel_registerName("setOutputHeight:");
    SEL gPw = sel_registerName("previewWidth");
    SEL gPh = sel_registerName("previewHeight");
    SEL sPw = sel_registerName("setPreviewWidth:");
    SEL sPh = sel_registerName("setPreviewHeight:");

    int oldOutRot = [sObj respondsToSelector:gOutRot] ? ((int (*)(id, SEL))objc_msgSend)(sObj, gOutRot) : -1;
    int oldPrevRot = [sObj respondsToSelector:gPrevRot] ? ((int (*)(id, SEL))objc_msgSend)(sObj, gPrevRot) : -1;
    uint32_t ow = [sObj respondsToSelector:gOw] ? ((uint32_t (*)(id, SEL))objc_msgSend)(sObj, gOw) : 0u;
    uint32_t oh = [sObj respondsToSelector:gOh] ? ((uint32_t (*)(id, SEL))objc_msgSend)(sObj, gOh) : 0u;
    uint32_t pw = [sObj respondsToSelector:gPw] ? ((uint32_t (*)(id, SEL))objc_msgSend)(sObj, gPw) : 0u;
    uint32_t ph = [sObj respondsToSelector:gPh] ? ((uint32_t (*)(id, SEL))objc_msgSend)(sObj, gPh) : 0u;

    int newOutRot = oldOutRot;
    int newPrevRot = oldPrevRot;
    if (oldOutRot >= 0 && [sObj respondsToSelector:sOutRot]) {
        newOutRot = xring_cam_still_unrotate_90cw(oldOutRot);
        ((void (*)(id, SEL, int))objc_msgSend)(sObj, sOutRot, newOutRot);
        const int nr = xring_cam_norm_rot_cw(oldOutRot);
        if ((nr == 90 || nr == 270) && ow > 0u && oh > 0u && ow < oh &&
            [sObj respondsToSelector:sOw] && [sObj respondsToSelector:sOh]) {
            ((void (*)(id, SEL, uint32_t))objc_msgSend)(sObj, sOw, oh);
            ((void (*)(id, SEL, uint32_t))objc_msgSend)(sObj, sOh, ow);
            uint32_t t = ow; ow = oh; oh = t;
        }
    }
    if (oldPrevRot >= 0 && [sObj respondsToSelector:sPrevRot]) {
        newPrevRot = xring_cam_still_unrotate_90cw(oldPrevRot);
        ((void (*)(id, SEL, int))objc_msgSend)(sObj, sPrevRot, newPrevRot);
        const int nr = xring_cam_norm_rot_cw(oldPrevRot);
        if ((nr == 90 || nr == 270) && pw > 0u && ph > 0u && pw < ph &&
            [sObj respondsToSelector:sPw] && [sObj respondsToSelector:sPh]) {
            ((void (*)(id, SEL, uint32_t))objc_msgSend)(sObj, sPw, ph);
            ((void (*)(id, SEL, uint32_t))objc_msgSend)(sObj, sPh, pw);
            uint32_t t = pw; pw = ph; ph = t;
        }
    }
    static unsigned sStOriLogs = 0u;
    if (__atomic_fetch_add(&sStOriLogs, 1u, __ATOMIC_RELAXED) < 16u) {
        vcam_log("ORIENT StillCfg sid=%lld outRot=%d->%d prevRot=%d->%d out=%ux%u prev=%ux%u",
                 (long long)sid, oldOutRot, newOutRot, oldPrevRot, newPrevRot, ow, oh, pw, ph);
    }
}

static bool vcam_sw_transfer_nv12_pb(CVPixelBufferRef srcPB, CVPixelBufferRef dstPB,
                                     int rotDegCW, bool flipH, bool flipV)
{
    if (!srcPB || !dstPB) return false;
    if (CVPixelBufferGetPlaneCount(srcPB) < 2u || CVPixelBufferGetPlaneCount(dstPB) < 2u) return false;
    const uint32_t sw = (uint32_t)CVPixelBufferGetWidth(srcPB);
    const uint32_t sh = (uint32_t)CVPixelBufferGetHeight(srcPB);
    const uint32_t dw = (uint32_t)CVPixelBufferGetWidth(dstPB);
    const uint32_t dh = (uint32_t)CVPixelBufferGetHeight(dstPB);
    if (CVPixelBufferLockBaseAddress(srcPB, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return false;
    if (CVPixelBufferLockBaseAddress(dstPB, 0) != kCVReturnSuccess) {
        CVPixelBufferUnlockBaseAddress(srcPB, kCVPixelBufferLock_ReadOnly);
        return false;
    }
    const uint8_t *sy = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(srcPB, 0);
    const uint8_t *suv = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(srcPB, 1);
    const size_t sys = CVPixelBufferGetBytesPerRowOfPlane(srcPB, 0);
    const size_t suvs = CVPixelBufferGetBytesPerRowOfPlane(srcPB, 1);
    uint8_t *dy = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(dstPB, 0);
    uint8_t *duv = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(dstPB, 1);
    const size_t dys = CVPixelBufferGetBytesPerRowOfPlane(dstPB, 0);
    const size_t duvs = CVPixelBufferGetBytesPerRowOfPlane(dstPB, 1);
    int rc = xring_cam_nv12_transform_copy(sy, sys, suv, suvs, sw, sh,
                                           dy, dys, duv, duvs, dw, dh,
                                           rotDegCW, flipH, flipV);
    CVPixelBufferUnlockBaseAddress(dstPB, 0);
    CVPixelBufferUnlockBaseAddress(srcPB, kCVPixelBufferLock_ReadOnly);
    return (rc == 0);
}

static bool vcam_bw_xfer_sw_fallback(id xferNode, id outObj, CMSampleBufferRef inSB)
{
    if (!xferNode || !outObj || !inSB) return false;
    SEL emitSel = sel_registerName("emitSampleBuffer:");
    if (![outObj respondsToSelector:emitSel]) return false;

    CVPixelBufferRef srcPB = CMSampleBufferGetImageBuffer(inSB);
    if (!srcPB) return false;
    const uint32_t sw = (uint32_t)CVPixelBufferGetWidth(srcPB);
    const uint32_t sh = (uint32_t)CVPixelBufferGetHeight(srcPB);

    int rotDeg = vcam_read_ivar_i32(xferNode, "_liveRotationDegrees",
                                    vcam_read_ivar_i32(xferNode, "_rotationDegrees", 0));
    bool flipH = vcam_read_ivar_bool(xferNode, "_liveFlipHorizontal",
                                     vcam_read_ivar_bool(xferNode, "_flipHorizontal", false));
    bool flipV = vcam_read_ivar_bool(xferNode, "_liveFlipVertical",
                                     vcam_read_ivar_bool(xferNode, "_flipVertical", false));

    CVPixelBufferRef dstPB = NULL;
    SEL poolSel = sel_registerName("livePixelBufferPool");
    if ([outObj respondsToSelector:poolSel]) {
        id poolObj = ((id (*)(id, SEL))objc_msgSend)(outObj, poolSel);
        SEL newPbSel = sel_registerName("newPixelBuffer");
        if (poolObj && [poolObj respondsToSelector:newPbSel]) {
            dstPB = (CVPixelBufferRef)((void *(*)(id, SEL))objc_msgSend)(poolObj, newPbSel);
        }
    }

    if (!dstPB) {
        /* Fallback when no pool is attached: emit source sampleBuffer directly so preview never freezes */
        ((void (*)(id, SEL, CMSampleBufferRef))objc_msgSend)(outObj, emitSel, inSB);
        static unsigned sDirectCnt = 0u;
        if (__atomic_fetch_add(&sDirectCnt, 1u, __ATOMIC_RELAXED) < 4u) {
            vcam_log("Xfer SW-FALLBACK direct-pass %ux%u (no pool)", sw, sh);
        }
        return true;
    }

    const uint32_t dw = (uint32_t)CVPixelBufferGetWidth(dstPB);
    const uint32_t dh = (uint32_t)CVPixelBufferGetHeight(dstPB);
    bool copied = vcam_sw_transfer_nv12_pb(srcPB, dstPB, rotDeg, flipH, flipV);
    if (!copied) {
        CFRelease(dstPB);
        ((void (*)(id, SEL, CMSampleBufferRef))objc_msgSend)(outObj, emitSel, inSB);
        return true;
    }

    /* Propagate color attachments & MetadataDictionary onto dstPB and dstSB */
    CFTypeRef meta = CMGetAttachment(inSB, CFSTR("MetadataDictionary"), NULL);
    if (meta) {
        CVBufferSetAttachment(dstPB, CFSTR("MetadataDictionary"), meta, kCVAttachmentMode_ShouldPropagate);
    }
    NSDictionary *colorInfo = vcam_color_info_for_params(@"PrimaryScaler",
                                                         CVPixelBufferGetPixelFormatType(dstPB),
                                                         (int32_t)dw, (int32_t)dh, 0);
    CVBufferSetAttachments(dstPB, (__bridge CFDictionaryRef)colorInfo, kCVAttachmentMode_ShouldPropagate);

    CMVideoFormatDescriptionRef fdesc = NULL;
    CMSampleBufferRef dstSB = NULL;
    bool emitted = false;
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, dstPB, &fdesc) == noErr && fdesc) {
        CMTime pts = CMSampleBufferGetPresentationTimeStamp(inSB);
        if (!CMTIME_IS_VALID(pts)) pts = CMClockGetTime(CMClockGetHostTimeClock());
        CMSampleTimingInfo timing = {
            .duration = CMTimeMakeWithSeconds(1.0 / 30.0, 60000),
            .presentationTimeStamp = pts,
            .decodeTimeStamp = kCMTimeInvalid,
        };
        if (CMSampleBufferCreateForImageBuffer(kCFAllocatorDefault, dstPB, true, NULL, NULL,
                                               fdesc, &timing, &dstSB) == noErr && dstSB) {
            if (meta) {
                CMSetAttachment(dstSB, CFSTR("MetadataDictionary"), meta, kCMAttachmentMode_ShouldPropagate);
            }
            ((void (*)(id, SEL, CMSampleBufferRef))objc_msgSend)(outObj, emitSel, dstSB);
            CFRelease(dstSB);
            emitted = true;
            static uint32_t sSwCnt = 0u;
            uint32_t n = __atomic_add_fetch(&sSwCnt, 1u, __ATOMIC_RELAXED);
            if (n <= 4u || n == 30u || (n % 300u) == 0u) {
                vcam_log("Xfer SW-FALLBACK #%u %ux%u->%ux%u rot=%d fH=%d fV=%d",
                         n, sw, sh, dw, dh, rotDeg, flipH ? 1 : 0, flipV ? 1 : 0);
            }
        }
        CFRelease(fdesc);
    }
    CFRelease(dstPB);
    if (!emitted) {
        ((void (*)(id, SEL, CMSampleBufferRef))objc_msgSend)(outObj, emitSel, inSB);
        emitted = true;
    }
    return emitted;
}

static const VCamCMBaseClass kViolinDeviceBaseClass = {
    .version = 1,
    .derivedStorageSize = sizeof(VCamDeviceStorage),
    .reserved = NULL,
    .invalidate = vcam_device_invalidate,
    .finalize = vcam_device_finalize,
    .copyDebugDescription = vcam_device_copy_debug,
    .copyProperty = vcam_device_copy_property,
    .setProperty = vcam_device_set_property,
};

static const VCamFigCaptureDeviceClass kViolinDeviceClass = {
    .version = 1,
    .copySynchronizedStreamsGroupForStreams = vcam_device_copy_sync_group,
    .requestControlOfStreams = vcam_device_request_control,
    .relinquishControlOfStreams = vcam_device_relinquish_control,
};

static const VCamFigCaptureDeviceVTable kViolinDeviceVTable = {
    .version = 0,
    .baseClass = &kViolinDeviceBaseClass,
    .device = &kViolinDeviceClass,
};

/* ============================================================================
 * 24A446 J820 Path B1 Runtime Hooks (CMCapture + CMImaging!FigM2MController + VCPHEVC)
 * ============================================================================ */
typedef struct { double width; double height; } VCamM2MSize;
static VCamM2MSize vcam_m2m_max_upscale(id s, SEL c) { (void)s; (void)c; return (VCamM2MSize){ 16.0, 16.0 }; }
static VCamM2MSize vcam_m2m_max_downscale(id s, SEL c) { (void)s; (void)c; return (VCamM2MSize){ 0.0625, 0.0625 }; }
static uint32_t vcam_m2m_min_dim(id s, SEL c) { (void)s; (void)c; return 16u; }
static unsigned vcam_zero_uint(id s, SEL c) { (void)s; (void)c; return 0u; }
static void vcam_noop_void(id s, SEL c) { (void)s; (void)c; }
static void vcam_noop_render(id s, SEL c, CMSampleBufferRef sb, id i) { (void)s; (void)c; (void)sb; (void)i; }

static void vcam_uncaught_exception_handler(NSException *ex)
{
    NSArray<NSString *> *syms = ex.callStackSymbols;
    NSString *top = (syms.count > 0)
        ? [[syms subarrayWithRange:NSMakeRange(0, syms.count < 4 ? syms.count : 4)] componentsJoinedByString:@" | "]
        : @"-";
    vcam_log("UNCAUGHT NSException name=%s reason=%s stack=%s",
             ex.name.UTF8String ?: "?",
             ex.reason.UTF8String ?: "?",
             top.UTF8String ?: "?");
}

static void vcam_sbp_prepare(id self, SEL _cmd)
{
    Class sc = self ? class_getSuperclass(object_getClass(self)) : Nil;
    while (sc != Nil) {
        Method m = class_getInstanceMethod(sc, _cmd);
        IMP imp = m ? method_getImplementation(m) : NULL;
        if (imp && imp != (IMP)vcam_sbp_prepare) {
            ((void (*)(id, SEL))imp)(self, _cmd);
            return;
        }
        sc = class_getSuperclass(sc);
    }
}

static void vcam_sbp_render(id self, SEL _cmd, CMSampleBufferRef sb, id input)
{
    (void)_cmd; (void)input;
    if (!self) return;
    id output = ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("output"));
    static unsigned sSbpLogs = 0u;
    if (__atomic_fetch_add(&sSbpLogs, 1u, __ATOMIC_RELAXED) < 4u) {
        vcam_log("STILL sbp_pass %s out=%d sb=%d", object_getClassName(self) ?: "?", output ? 1 : 0, sb ? 1 : 0);
    }
    if (output) ((void (*)(id, SEL, CMSampleBufferRef))objc_msgSend)(output, sel_registerName("emitSampleBuffer:"), sb);
}

static IMP gOrigInfPerform = NULL;
static int vcam_inf_perform(id self, SEL _cmd, uint64_t connID,
                            CMSampleBufferRef inSB, CMSampleBufferRef attSB, id skipTypes)
{
    if (self) {
        Class cls = object_getClass(self);
        Ivar lockIv = class_getInstanceVariable(cls, "_connectionsLock");
        Ivar mapIv = class_getInstanceVariable(cls, "_connectionsByIdentifier");
        if (lockIv && mapIv) {
            os_unfair_lock_t lock = (os_unfair_lock_t)((char *)(__bridge void *)self + ivar_getOffset(lockIv));
            id map = object_getIvar(self, mapIv);
            id fb = nil;
            os_unfair_lock_lock(lock);
            if (map) {
                id conn = ((id (*)(id, SEL, uintptr_t))objc_msgSend)(map, sel_registerName("objectForKey:"), (uintptr_t)connID);
                if (conn) fb = ((id (*)(id, SEL))objc_msgSend)(conn, sel_registerName("framebuffer"));
            }
            os_unfair_lock_unlock(lock);
            if (!fb) return 0;
        }
    }
    return ((int (*)(id, SEL, uint64_t, CMSampleBufferRef, CMSampleBufferRef, id))gOrigInfPerform)(
        self, _cmd, connID, inSB, attSB, skipTypes);
}

static IMP gOrigPixFmt = NULL;
static uint32_t vcam_pixfmt_read(id obj, SEL sel)
{
    uint32_t fmt = ((uint32_t (*)(id, SEL))gOrigPixFmt)(obj, sel);
    if (fmt == XRING_CAM_PIXFMT_XV0) {
        static _Thread_local int busy = 0;
        if (!busy) {
            busy = 1;
            ((void (*)(id, SEL, uint32_t))objc_msgSend)(obj, sel_registerName("setPixelFormat:"), XRING_CAM_PIXFMT_X420);
            busy = 0;
        }
        return ((uint32_t (*)(id, SEL))gOrigPixFmt)(obj, sel);
    }
    return fmt;
}

static IMP gOrigPoolNew = NULL;
static void *vcam_pool_new(id obj, SEL sel)
{
    static char kX420PoolKey;
    if (((uint32_t (*)(id, SEL))objc_msgSend)(obj, sel_registerName("pixelFormat")) == XRING_CAM_PIXFMT_X420) {
        id pool = objc_getAssociatedObject(obj, &kX420PoolKey);
        if (!pool) {
            void *orig = ((void *(*)(id, SEL))gOrigPoolNew)(obj, sel);
            if (orig) return orig;
            id vf = ((id (*)(id, SEL))objc_msgSend)(obj, sel_registerName("videoFormat"));
            CMVideoDimensions d = ((CMVideoDimensions (*)(id, SEL))objc_msgSend)(vf, sel_registerName("dimensions"));
            if (d.width <= 0 || d.width > 4224 || d.height <= 0 || d.height > 3176) return NULL;
            NSDictionary *attrs = @{
                (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
                (__bridge NSString *)kCVPixelBufferWidthKey: @(d.width),
                (__bridge NSString *)kCVPixelBufferHeightKey: @(d.height),
                (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: @(XRING_CAM_PIXFMT_X420),
            };
            CVPixelBufferPoolRef ref = NULL;
            if (CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs, &ref) != kCVReturnSuccess || !ref) return NULL;
            pool = CFBridgingRelease(ref);
            objc_setAssociatedObject(obj, &kX420PoolKey, pool, OBJC_ASSOCIATION_RETAIN);
        }
        CVPixelBufferRef pb = NULL;
        (void)CVPixelBufferPoolCreatePixelBuffer(NULL, (__bridge CVPixelBufferPoolRef)pool, &pb);
        return pb;
    }
    return ((void *(*)(id, SEL))gOrigPoolNew)(obj, sel);
}

static unsigned vcam_clamp_int_prop(Class cls, const char *getterName, const char *setterName, int maxVal)
{
    unsigned hooked = 0u;
    Method g = class_getInstanceMethod(cls, sel_registerName(getterName));
    if (g && g != class_getInstanceMethod(class_getSuperclass(cls), sel_registerName(getterName)) &&
        method_getNumberOfArguments(g) == 2) {
        const char *t = method_getTypeEncoding(g);
        SEL gs = method_getName(g);
        if (t && (t[0] == 'i' || t[0] == 'I')) {
            typedef int (*fn_g)(id, SEL);
            fn_g orig = (fn_g)method_getImplementation(g);
            method_setImplementation(g, imp_implementationWithBlock(^int(id o) { int v = orig(o, gs); return v > maxVal ? maxVal : v; }));
            hooked++;
        } else if (t && (t[0] == 'q' || t[0] == 'Q')) {
            typedef long (*fn_g)(id, SEL);
            fn_g orig = (fn_g)method_getImplementation(g);
            method_setImplementation(g, imp_implementationWithBlock(^long(id o) { long v = orig(o, gs); return v > (long)maxVal ? (long)maxVal : v; }));
            hooked++;
        }
    }
    if (setterName) {
        Method s = class_getInstanceMethod(cls, sel_registerName(setterName));
        if (s && s != class_getInstanceMethod(class_getSuperclass(cls), sel_registerName(setterName)) &&
            method_getNumberOfArguments(s) == 3) {
            char at[8] = {0};
            method_getArgumentType(s, 2, at, sizeof(at));
            SEL ss = method_getName(s);
            if (at[0] == 'i' || at[0] == 'I') {
                typedef void (*fn_s)(id, SEL, int);
                fn_s orig = (fn_s)method_getImplementation(s);
                method_setImplementation(s, imp_implementationWithBlock(^(id o, int v) { orig(o, ss, v > maxVal ? maxVal : v); }));
                hooked++;
            } else if (at[0] == 'q' || at[0] == 'Q') {
                typedef void (*fn_s)(id, SEL, long);
                fn_s orig = (fn_s)method_getImplementation(s);
                method_setImplementation(s, imp_implementationWithBlock(^(id o, long v) { orig(o, ss, v > (long)maxVal ? (long)maxVal : v); }));
                hooked++;
            }
        }
    }
    return hooked;
}

#define VCAM_VCP_HEVC_CFG_PATH "/System/Library/MediaCapture/vcp_hevc.cfg"

static bool vcam_is_vcp_domain(CFStringRef ident)
{
    return ident != NULL &&
           CFGetTypeID(ident) == CFStringGetTypeID() &&
           CFEqual(ident, CFSTR("com.apple.VideoProcessing"));
}

static bool vcam_is_vcp_config_key(CFStringRef key)
{
    return key != NULL &&
           CFGetTypeID(key) == CFStringGetTypeID() &&
           CFEqual(key, CFSTR("config"));
}

static CFDictionaryRef vcam_vcp_prefs_dict(void)
{
    static CFDictionaryRef sDict = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const void *k = CFSTR("config");
        const void *v = CFSTR(VCAM_VCP_HEVC_CFG_PATH);
        sDict = CFDictionaryCreate(kCFAllocatorDefault, &k, &v, 1,
                                   &kCFTypeDictionaryKeyCallBacks,
                                   &kCFTypeDictionaryValueCallBacks);
    });
    return sDict;
}

static CFArrayRef vcam_vcp_prefs_keys(void)
{
    static CFArrayRef sKeys = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const void *k = CFSTR("config");
        sKeys = CFArrayCreate(kCFAllocatorDefault, &k, 1, &kCFTypeArrayCallBacks);
    });
    return sKeys;
}

static void vcam_log_vcp_cfg_hit(const char *via)
{
    static int sLogged = 0;
    if (__atomic_exchange_n(&sLogged, 1, __ATOMIC_RELAXED) == 0) {
        vcam_log("VCPHEVC cfg served via %s -> %s", via, VCAM_VCP_HEVC_CFG_PATH);
    }
}

static bool vcam_prefs_source_is_vcp(id src)
{
    if (!src) return false;
    SEL domSel = sel_registerName("domainIdentifier");
    if (![src respondsToSelector:domSel]) return false;
    CFStringRef domain = ((CFStringRef (*)(id, SEL))objc_msgSend)(src, domSel);
    return vcam_is_vcp_domain(domain);
}

static bool vcam_is_cm_domain(CFStringRef ident)
{
    return ident != NULL &&
           CFGetTypeID(ident) == CFStringGetTypeID() &&
           CFEqual(ident, CFSTR("com.apple.coremedia"));
}

static bool vcam_is_preload_mask_key(CFStringRef key)
{
    return key != NULL &&
           CFGetTypeID(key) == CFStringGetTypeID() &&
           CFEqual(key, CFSTR("preload_shaders_mask"));
}

static CFNumberRef vcam_cm_zero_number(void)
{
    static CFNumberRef sZero = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        int32_t z = 0;
        sZero = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &z);
    });
    return sZero;
}

static void vcam_log_preload_mask_hit(const char *via)
{
    static int sLogged = 0;
    if (__atomic_exchange_n(&sLogged, 1, __ATOMIC_RELAXED) == 0) {
        vcam_log("PreloadShaders mask=0 served via %s", via);
    }
}

static bool vcam_prefs_source_is_cm(id src)
{
    if (!src) return false;
    SEL domSel = sel_registerName("domainIdentifier");
    if (![src respondsToSelector:domSel]) return false;
    CFStringRef domain = ((CFStringRef (*)(id, SEL))objc_msgSend)(src, domSel);
    return vcam_is_cm_domain(domain);
}

/* Intercept CoreFoundation CFPrefsPlistSource / CFPrefsSearchListSource / _CFXPreferences so:
 *   1. VCPHEVC.videocodec receives non-tagged CFSTR("config") -> /System/Library/MediaCapture/vcp_hevc.cfg
 *   2. FigCapturePreloadShadersInternal receives com.apple.coremedia / preload_shaders_mask = @0
 *      (kills NativeMaliMetalV2 precompilation compiler lock stall on Rear switch!). */
static void vcam_install_vcphevc_config_hooks(void)
{
    const bool hasVcpCfg = (access(VCAM_VCP_HEVC_CFG_PATH, R_OK) == 0);
    unsigned hooked = 0u;
    const char *srcClasses[] = { "CFPrefsPlistSource", "CFPrefsSearchListSource" };
    SEL copyDictSel = sel_registerName("alreadylocked_copyDictionary");
    SEL copyKeysSel = sel_registerName("alreadylocked_copyKeyList");
    SEL copyValSel = sel_registerName("alreadylocked_copyValueForKey:");
    for (size_t i = 0u; i < 2u; ++i) {
        Class cls = objc_getClass(srcClasses[i]);
        if (!cls) continue;
        Class superCls = class_getSuperclass(cls);
        const char *cname = srcClasses[i];

        Method md = class_getInstanceMethod(cls, copyDictSel);
        if (hasVcpCfg && md && md != class_getInstanceMethod(superCls, copyDictSel)) {
            typedef CFDictionaryRef (*fn_cd)(id, SEL);
            fn_cd orig = (fn_cd)method_getImplementation(md);
            method_setImplementation(md, imp_implementationWithBlock(^CFDictionaryRef(id obj) {
                if (vcam_prefs_source_is_vcp(obj)) {
                    CFDictionaryRef d = vcam_vcp_prefs_dict();
                    if (d) { vcam_log_vcp_cfg_hit(cname); return (CFDictionaryRef)CFRetain(d); }
                }
                return orig(obj, copyDictSel);
            }));
            hooked++;
        }
        Method mk = class_getInstanceMethod(cls, copyKeysSel);
        if (hasVcpCfg && mk && mk != class_getInstanceMethod(superCls, copyKeysSel)) {
            typedef CFArrayRef (*fn_ck)(id, SEL);
            fn_ck orig = (fn_ck)method_getImplementation(mk);
            method_setImplementation(mk, imp_implementationWithBlock(^CFArrayRef(id obj) {
                if (vcam_prefs_source_is_vcp(obj)) {
                    CFArrayRef ks = vcam_vcp_prefs_keys();
                    if (ks) { vcam_log_vcp_cfg_hit(cname); return (CFArrayRef)CFRetain(ks); }
                }
                return orig(obj, copyKeysSel);
            }));
            hooked++;
        }
        Method mv = class_getInstanceMethod(cls, copyValSel);
        if (mv && mv != class_getInstanceMethod(superCls, copyValSel)) {
            typedef CFTypeRef (*fn_cv)(id, SEL, CFStringRef);
            fn_cv orig = (fn_cv)method_getImplementation(mv);
            method_setImplementation(mv, imp_implementationWithBlock(^CFTypeRef(id obj, CFStringRef key) {
                if (hasVcpCfg && vcam_prefs_source_is_vcp(obj) && vcam_is_vcp_config_key(key)) {
                    vcam_log_vcp_cfg_hit(cname);
                    return CFRetain(CFSTR(VCAM_VCP_HEVC_CFG_PATH));
                }
                if (vcam_prefs_source_is_cm(obj) && vcam_is_preload_mask_key(key)) {
                    CFNumberRef z = vcam_cm_zero_number();
                    if (z) { vcam_log_preload_mask_hit(cname); return CFRetain(z); }
                }
                return orig(obj, copyValSel, key);
            }));
            hooked++;
        }
    }
    Class xprefs = objc_getClass("_CFXPreferences");
    if (xprefs) {
        SEL appSel = sel_registerName("copyAppValueForKey:identifier:container:configurationURL:");
        Method ma = class_getInstanceMethod(xprefs, appSel);
        if (ma) {
            typedef CFTypeRef (*fn_app)(id, SEL, CFStringRef, CFStringRef, CFStringRef, CFURLRef);
            fn_app orig = (fn_app)method_getImplementation(ma);
            method_setImplementation(ma, imp_implementationWithBlock(^CFTypeRef(id o, CFStringRef key, CFStringRef ident, CFStringRef c, CFURLRef u) {
                if (hasVcpCfg && vcam_is_vcp_domain(ident) && vcam_is_vcp_config_key(key)) {
                    vcam_log_vcp_cfg_hit("_CFXPreferences.app");
                    return CFRetain(CFSTR(VCAM_VCP_HEVC_CFG_PATH));
                }
                if (vcam_is_cm_domain(ident) && vcam_is_preload_mask_key(key)) {
                    CFNumberRef z = vcam_cm_zero_number();
                    if (z) { vcam_log_preload_mask_hit("_CFXPreferences.app"); return CFRetain(z); }
                }
                return orig(o, appSel, key, ident, c, u);
            }));
            hooked++;
        }
        SEL valSel = sel_registerName("copyValueForKey:identifier:user:host:container:");
        Method mv = class_getInstanceMethod(xprefs, valSel);
        if (mv) {
            typedef CFTypeRef (*fn_val)(id, SEL, CFStringRef, CFStringRef, CFStringRef, CFStringRef, CFStringRef);
            fn_val orig = (fn_val)method_getImplementation(mv);
            method_setImplementation(mv, imp_implementationWithBlock(^CFTypeRef(id o, CFStringRef key, CFStringRef ident, CFStringRef usr, CFStringRef host, CFStringRef c) {
                if (hasVcpCfg && vcam_is_vcp_domain(ident) && vcam_is_vcp_config_key(key)) {
                    vcam_log_vcp_cfg_hit("_CFXPreferences.val");
                    return CFRetain(CFSTR(VCAM_VCP_HEVC_CFG_PATH));
                }
                if (vcam_is_cm_domain(ident) && vcam_is_preload_mask_key(key)) {
                    CFNumberRef z = vcam_cm_zero_number();
                    if (z) { vcam_log_preload_mask_hit("_CFXPreferences.val"); return CFRetain(z); }
                }
                return orig(o, valSel, key, ident, usr, host, c);
            }));
            hooked++;
        }
    }
    vcam_log("VCPHEVC+Preload prefs hooks=%u vcpCfg=%d", hooked, hasVcpCfg ? 1 : 0);
}

static void vcam_register_software_hevc(void)
{
    vcam_install_vcphevc_config_hooks();
    void *codec = dlopen("/System/Library/VideoCodecs/VCPHEVC.videocodec", RTLD_NOW | RTLD_LOCAL);
    void *vt = dlopen("/System/Library/Frameworks/VideoToolbox.framework/VideoToolbox", RTLD_NOW | RTLD_GLOBAL);
    void *create = codec ? dlsym(codec, "HEVCVideoEncoder_CreateInstance") : NULL;
    typedef int (*fn_reg)(uint32_t, CFDictionaryRef, void *);
    fn_reg regFn = vt ? (fn_reg)dlsym(vt, "VTRegisterVideoEncoderWithInfo") : NULL;
    CFStringRef *idKey = vt ? (CFStringRef *)dlsym(vt, "kVTVideoEncoderList_EncoderID") : NULL;
    CFStringRef *nameKey = vt ? (CFStringRef *)dlsym(vt, "kVTVideoEncoderList_EncoderName") : NULL;
    CFStringRef *hwKey = vt ? (CFStringRef *)dlsym(vt, "kVTVideoEncoderList_IsHardwareAccelerated") : NULL;
    if (create && regFn && idKey && nameKey && hwKey && *idKey && *nameKey && *hwKey) {
        const void *ks[] = { *idKey, *nameKey, *hwKey };
        const void *vs[] = { CFSTR("com.apple.videotoolbox.videoencoder.hevc.vcp"),
                             CFSTR("HEVC (VCPHEVC, software)"), kCFBooleanFalse };
        CFDictionaryRef info = CFDictionaryCreate(NULL, ks, vs, 3,
                                                  &kCFTypeDictionaryKeyCallBacks,
                                                  &kCFTypeDictionaryValueCallBacks);
        if (info) {
            int st = regFn(0x68766331u /* 'hvc1' */, info, create);
            CFRelease(info);
            vcam_log("VCPHEVC 'hvc1' registered status=%d", st);
        }
    }
}

static void vcam_install_path_b1_hooks(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        /* 1. Remap Apple compressed '|xv0' -> 'x420' + x420 fallback pool */
        Class vf = objc_getClass("BWVideoFormat");
        Method gm = vf ? class_getInstanceMethod(vf, sel_registerName("pixelFormat")) : NULL;
        if (gm && strcmp(method_getTypeEncoding(gm), "I16@0:8") == 0) {
            gOrigPixFmt = method_getImplementation(gm);
            class_replaceMethod(vf, sel_registerName("pixelFormat"), (IMP)vcam_pixfmt_read, method_getTypeEncoding(gm));
        }
        Method pm = class_getInstanceMethod(objc_getClass("BWPixelBufferPool"), sel_registerName("newPixelBuffer"));
        if (pm && method_getTypeEncoding(pm)[0] == '^' && method_getNumberOfArguments(pm) == 2) {
            gOrigPoolNew = method_getImplementation(pm);
            method_setImplementation(pm, (IMP)vcam_pool_new);
        }

        NSSetUncaughtExceptionHandler(&vcam_uncaught_exception_handler);

        /* 2. Explicitly dlopen CMImaging.framework (24A446 host of FigM2MController!) */
        (void)dlopen("/System/Library/PrivateFrameworks/CMImaging.framework/CMImaging", RTLD_LAZY | RTLD_LOCAL);
        Class m2m = objc_getClass("FigM2MController");
        if (m2m) {
            Method mUp = class_getClassMethod(m2m, sel_registerName("maxUpscale"));
            if (mUp) method_setImplementation(mUp, (IMP)vcam_m2m_max_upscale);
            Method mDn = class_getClassMethod(m2m, sel_registerName("maxDownscale"));
            if (mDn) method_setImplementation(mDn, (IMP)vcam_m2m_max_downscale);
            const char *dimSels[] = { "minSourceWidth", "minSourceHeight", "minDestinationWidth", "minDestinationHeight" };
            for (size_t i = 0u; i < 4u; ++i) {
                Method md = class_getClassMethod(m2m, sel_registerName(dimSels[i]));
                if (md) method_setImplementation(md, (IMP)vcam_m2m_min_dim);
            }
        }

        /* 2b. Wave 3.49: Guard FigMetalContext precompilation queue ONLY (zero impact on runtime preview/VT!) */
        int hkPrewarm = 0;
        Class fmc = objc_getClass("FigMetalContext");
        if (fmc) {
            SEL cpsSel = sel_registerName("computePipelineStateFor:constants:additionalPipelineOptions:reflection:");
            Method mcps = class_getInstanceMethod(fmc, cpsSel);
            if (mcps && method_getNumberOfArguments(mcps) == 6) {
                const char *enc = method_getTypeEncoding(mcps);
                if (enc && enc[0] == '@') {
                    typedef void *(*fn_cps)(id, SEL, uintptr_t, uintptr_t, uintptr_t, uintptr_t);
                    fn_cps orig = (fn_cps)method_getImplementation(mcps);
                    method_setImplementation(mcps, imp_implementationWithBlock(^void *(id o, uintptr_t a2, uintptr_t a3, uintptr_t a4, uintptr_t a5) {
                        const char *qlab = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
                        if (qlab && strncmp(qlab, "com.apple.coremedia.precompilation", 34) == 0) {
                            static unsigned sSkipCnt = 0u;
                            if (__atomic_fetch_add(&sSkipCnt, 1u, __ATOMIC_RELAXED) < 4u) {
                                vcam_log("PreloadShaders FigMetalContext skipped on precompilation queue");
                            }
                            return NULL;
                        }
                        return orig(o, cpsSel, a2, a3, a4, a5);
                    }));
                    hkPrewarm++;
                }
            }
        }

        /* 3. Disable SoftISP / GNR / HDR / SIS / ANE SmartFraming + Prewarm SBP hooks */
        Class fmtCls = objc_getClass("FigCaptureSourceVideoFormat");
        if (fmtCls) {
            Method mSoft = class_getInstanceMethod(fmtCls, sel_registerName("configureForSoftISPSupport"));
            if (mSoft) method_setImplementation(mSoft, (IMP)vcam_noop_void);
        }
        SEL prepSel = sel_registerName("prepareForCurrentConfigurationToBecomeLive");
        SEL renderSel = sel_registerName("renderSampleBuffer:forInput:");
        const char *passNodes[] = { "BWGNRNode", "BWHDRNode", "BWSISNode" };
        for (size_t i = 0u; i < 3u; ++i) {
            Class nc = objc_getClass(passNodes[i]);
            if (!nc) continue;
            Method mp = class_getInstanceMethod(nc, prepSel);
            if (mp) method_setImplementation(mp, (IMP)vcam_sbp_prepare);
            Method mr = class_getInstanceMethod(nc, renderSel);
            if (mr) method_setImplementation(mr, (IMP)vcam_sbp_render);
        }
        Class sf = objc_getClass("BWSmartFramingPerceptionSinkNode");
        if (sf) {
            Method mp = class_getInstanceMethod(sf, prepSel);
            if (mp) method_setImplementation(mp, (IMP)vcam_sbp_prepare);
            Method mr = class_getInstanceMethod(sf, renderSel);
            if (mr) method_setImplementation(mr, (IMP)vcam_noop_render);
        }
        Class inf = objc_getClass("BWInferenceScheduler");
        if (inf) {
            Method mi = class_getInstanceMethod(inf, sel_registerName("performInferencesForConnection:usingInputSampleBuffer:attachingResultsToSampleBuffer:skippingInferencesWithTypes:"));
            if (mi) { gOrigInfPerform = method_getImplementation(mi); method_setImplementation(mi, (IMP)vcam_inf_perform); }
        }
        Class mat = objc_getClass("BWMattingV2InferenceConfiguration");
        if (mat) {
            Method me = class_getInstanceMethod(mat, sel_registerName("enabledMattes"));
            if (me) method_setImplementation(me, (IMP)vcam_zero_uint);
        }
        Class cp = objc_getClass("FigCaptureCameraParameters");
        if (cp) {
            SEL ss = sel_registerName("stillImageNoiseReductionAndFusionSchemeForPortType:sensorIDString:");
            Method ms = class_getInstanceMethod(cp, ss);
            if (ms) {
                typedef int (*fn_sc)(id, SEL, id, id);
                fn_sc orig = (fn_sc)method_getImplementation(ms);
                method_setImplementation(ms, imp_implementationWithBlock(^int(id o, id pt, id sid) {
                    int v = orig(o, ss, pt, sid);
                    return (v > 1) ? 1 : v;
                }));
            }
            /* Wave 3.49: Disable heavy Metal SBP prewarming (SDOFRenderingV5/CCPortrait/VISV2) */
            const char *zeroArgGetters[] = {
                "isPortraitPrewarmingRequired",
                "videoStabilizationProcessorVersion",
                "depthProcessorVersion",
                "disparityVersion",
                "nrfVersion",
                "learnedMattingVersion",
                "mattingVersion",
            };
            for (size_t i = 0u; i < sizeof(zeroArgGetters) / sizeof(zeroArgGetters[0]); ++i) {
                Method m = class_getInstanceMethod(cp, sel_registerName(zeroArgGetters[i]));
                if (!m || method_getNumberOfArguments(m) != 2) continue;
                const char *enc = method_getTypeEncoding(m);
                if (!enc) continue;
                if (enc[0] == 'B' || enc[0] == 'c') {
                    method_setImplementation(m, imp_implementationWithBlock(^BOOL(id o) { (void)o; return NO; }));
                    hkPrewarm++;
                } else if (enc[0] == 'i' || enc[0] == 'I') {
                    method_setImplementation(m, imp_implementationWithBlock(^int(id o) { (void)o; return 0; }));
                    hkPrewarm++;
                } else if (enc[0] == 'q' || enc[0] == 'Q') {
                    method_setImplementation(m, imp_implementationWithBlock(^long(id o) { (void)o; return 0L; }));
                    hkPrewarm++;
                }
            }
            const char *twoArgGetters[] = {
                "mattingVersionForPortType:sensorIDString:",
                "disparityVersionForPortType:sensorIDString:",
            };
            for (size_t i = 0u; i < sizeof(twoArgGetters) / sizeof(twoArgGetters[0]); ++i) {
                Method m = class_getInstanceMethod(cp, sel_registerName(twoArgGetters[i]));
                if (!m || method_getNumberOfArguments(m) != 4) continue;
                const char *enc = method_getTypeEncoding(m);
                if (!enc) continue;
                if (enc[0] == 'i' || enc[0] == 'I') {
                    method_setImplementation(m, imp_implementationWithBlock(^int(id o, void *a2, void *a3) { (void)o; (void)a2; (void)a3; return 0; }));
                    hkPrewarm++;
                } else if (enc[0] == 'q' || enc[0] == 'Q') {
                    method_setImplementation(m, imp_implementationWithBlock(^long(id o, void *a2, void *a3) { (void)o; (void)a2; (void)a3; return 0L; }));
                    hkPrewarm++;
                }
            }
            Method mSdofV = class_getInstanceMethod(cp, sel_registerName("sdofRenderingVersionForPortType:sensorIDString:zoomFactor:"));
            if (mSdofV && method_getNumberOfArguments(mSdofV) == 5) {
                const char *enc = method_getTypeEncoding(mSdofV);
                char a4[16] = {0};
                method_getArgumentType(mSdofV, 4, a4, sizeof(a4));
                if (enc && (enc[0] == 'i' || enc[0] == 'I')) {
                    if (a4[0] == 'f') {
                        method_setImplementation(mSdofV, imp_implementationWithBlock(^int(id o, void *p, void *s, float z) { (void)o; (void)p; (void)s; (void)z; return 0; }));
                        hkPrewarm++;
                    } else if (a4[0] == 'd') {
                        method_setImplementation(mSdofV, imp_implementationWithBlock(^int(id o, void *p, void *s, double z) { (void)o; (void)p; (void)s; (void)z; return 0; }));
                        hkPrewarm++;
                    }
                }
            }
            Method mStf = class_getInstanceMethod(cp, sel_registerName("videoStabilizationSTFParameters"));
            if (mStf && method_getNumberOfArguments(mStf) == 2 && method_getTypeEncoding(mStf)[0] == '@') {
                method_setImplementation(mStf, imp_implementationWithBlock(^void *(id o) { (void)o; return NULL; }));
                hkPrewarm++;
            }
            Method mSdofT = class_getInstanceMethod(cp, sel_registerName("sdofTuningParametersForSensorIDDictionary:zoomFactor:"));
            if (mSdofT && method_getNumberOfArguments(mSdofT) == 4 && method_getTypeEncoding(mSdofT)[0] == '@') {
                char a3[16] = {0};
                method_getArgumentType(mSdofT, 3, a3, sizeof(a3));
                if (a3[0] == 'f') {
                    method_setImplementation(mSdofT, imp_implementationWithBlock(^void *(id o, void *d, float z) { (void)o; (void)d; (void)z; return NULL; }));
                    hkPrewarm++;
                } else if (a3[0] == 'd') {
                    method_setImplementation(mSdofT, imp_implementationWithBlock(^void *(id o, void *d, double z) { (void)o; (void)d; (void)z; return NULL; }));
                    hkPrewarm++;
                }
            }
        }
        Class stillCls = objc_getClass("FigCaptureStillImageSettings");
        if (stillCls) (void)vcam_clamp_int_prop(stillCls, "qualityPrioritization", "setQualityPrioritization:", 1);
        Class audioCls = objc_getClass("FigAudioCaptureConnectionConfiguration");
        if (audioCls) (void)vcam_clamp_int_prop(audioCls, "audioCaptureMode", "setAudioCaptureMode:", 1);

        vcam_register_software_hevc();

        /* 4. Read-only BWNodeConnection & BWGraph failure/structure diagnostics (zero mutation) */
        Class nodeConn = objc_getClass("BWNodeConnection");
        if (nodeConn) {
            SEL resSel = sel_registerName("resolveCommonBufferFormat");
            Method mr = class_getInstanceMethod(nodeConn, resSel);
            if (mr) {
                typedef BOOL (*fn_res)(id, SEL);
                fn_res origRes = (fn_res)method_getImplementation(mr);
                method_setImplementation(mr, imp_implementationWithBlock(^BOOL(id connObj) {
                    BOOL ok = origRes(connObj, resSel);
                    if (!ok) {
                        static unsigned sFailCnt = 0u;
                        if (__atomic_fetch_add(&sFailCnt, 1u, __ATOMIC_RELAXED) < 16u) {
                            id outObj = ((id (*)(id, SEL))objc_msgSend)(connObj, sel_registerName("output"));
                            id inObj = ((id (*)(id, SEL))objc_msgSend)(connObj, sel_registerName("input"));
                            id outNode = outObj ? ((id (*)(id, SEL))objc_msgSend)(outObj, sel_registerName("node")) : nil;
                            id inNode = inObj ? ((id (*)(id, SEL))objc_msgSend)(inObj, sel_registerName("node")) : nil;
                            vcam_log("BWNodeConnection resolveCommonBufferFormat FAILED: %s -> %s",
                                     outNode ? object_getClassName(outNode) : "nil",
                                     inNode ? object_getClassName(inNode) : "nil");
                        }
                    }
                    return ok;
                }));
            }
        }
        Class bwGraph = objc_getClass("BWGraph");
        if (bwGraph) {
            SEL commitSel = sel_registerName("commitConfigurationWithID:error:");
            Method mc = class_getInstanceMethod(bwGraph, commitSel);
            if (mc) {
                typedef BOOL (*fn_commit)(id, SEL, int64_t, NSError * __autoreleasing *);
                fn_commit origCommit = (fn_commit)method_getImplementation(mc);
                method_setImplementation(mc, imp_implementationWithBlock(^BOOL(id graphObj, int64_t cfgID, NSError * __autoreleasing *errOut) {
                    @try {
                        BOOL ok = origCommit(graphObj, commitSel, cfgID, errOut);
                        static unsigned sCommitSeen = 0u;
                        unsigned n = __atomic_fetch_add(&sCommitSeen, 1u, __ATOMIC_RELAXED);
                        if (!ok && n < 20u) {
                            NSError *e = errOut ? *errOut : nil;
                            vcam_log("BWGraph commit:%lld FAILED err=%ld %s",
                                     (long long)cfgID,
                                     e ? (long)e.code : 0L,
                                     e ? (e.localizedDescription.UTF8String ?: "nil") : "nil");
                        } else if (ok && n < 8u) {
                            Class gc = graphObj ? object_getClass(graphObj) : Nil;
                            Ivar ivApp = gc ? class_getInstanceVariable(gc, "_clientApplicationID") : NULL;
                            Ivar ivPid = gc ? class_getInstanceVariable(gc, "_clientPID") : NULL;
                            Ivar ivNodes = gc ? class_getInstanceVariable(gc, "_nodes") : NULL;
                            Ivar ivSrcs = gc ? class_getInstanceVariable(gc, "_sourceNodes") : NULL;
                            Ivar ivSnks = gc ? class_getInstanceVariable(gc, "_sinkNodes") : NULL;
                            id appObj = (ivApp && graphObj) ? object_getIvar(graphObj, ivApp) : nil;
                            int pidVal = (ivPid && graphObj) ? *(const int *)((const char *)(__bridge void *)graphObj + ivar_getOffset(ivPid)) : -1;
                            id nodesObj = (ivNodes && graphObj) ? object_getIvar(graphObj, ivNodes) : nil;
                            id srcsObj = (ivSrcs && graphObj) ? object_getIvar(graphObj, ivSrcs) : nil;
                            id snksObj = (ivSnks && graphObj) ? object_getIvar(graphObj, ivSnks) : nil;
                            NSUInteger nCnt = [nodesObj isKindOfClass:NSArray.class] ? [(NSArray *)nodesObj count] : 0u;
                            NSUInteger sCnt = [srcsObj isKindOfClass:NSArray.class] ? [(NSArray *)srcsObj count] : 0u;
                            NSUInteger kCnt = [snksObj isKindOfClass:NSArray.class] ? [(NSArray *)snksObj count] : 0u;
                            NSMutableArray<NSString *> *sNames = [NSMutableArray arrayWithCapacity:sCnt];
                            if ([srcsObj isKindOfClass:NSArray.class]) {
                                for (id sn in (NSArray *)srcsObj) {
                                    const char *cn = object_getClassName(sn);
                                    if (cn) [sNames addObject:[NSString stringWithUTF8String:cn]];
                                    if (sNames.count >= 3u) break;
                                }
                            }
                            NSString *appStr = [appObj isKindOfClass:NSString.class] ? (NSString *)appObj : @"nil";
                            NSString *srcList = (sNames.count > 0u) ? [sNames componentsJoinedByString:@","] : @"-";
                            vcam_log("BWGraph commit:%lld OK app=%s pid=%d n=%lu src=%lu[%s] snk=%lu",
                                     (long long)cfgID, appStr.UTF8String ?: "nil", pidVal,
                                     (unsigned long)nCnt, (unsigned long)sCnt,
                                     srcList.UTF8String ?: "-", (unsigned long)kCnt);
                            if ([nodesObj isKindOfClass:NSArray.class] && nCnt > 0u) {
                                NSMutableArray<NSString *> *shortNames = [NSMutableArray arrayWithCapacity:nCnt];
                                for (id nd in (NSArray *)nodesObj) {
                                    const char *cn = object_getClassName(nd);
                                    if (!cn) continue;
                                    NSString *ns = [NSString stringWithUTF8String:cn];
                                    if ([ns hasPrefix:@"BW"]) ns = [ns substringFromIndex:2];
                                    if ([ns hasSuffix:@"Node"]) ns = [ns substringToIndex:ns.length - 4];
                                    [shortNames addObject:ns];
                                }
                                NSString *joined = [shortNames componentsJoinedByString:@","];
                                vcam_log("BWGraph nodes:%lld [%.100s]", (long long)cfgID, joined.UTF8String ?: "-");
                            }
                        }
                        return ok;
                    } @catch (NSException *ex) {
                        vcam_log("BWGraph commit:%lld EXC name=%s reason=%s",
                                 (long long)cfgID,
                                 ex.name.UTF8String ?: "?",
                                 ex.reason.UTF8String ?: "?");
                        @throw;
                    }
                }));
            }
            SEL defSel = sel_registerName("enableDeferredStartForSourceNode:mustStartAfterNonDeferred:");
            Method md = class_getInstanceMethod(bwGraph, defSel);
            if (md && method_getNumberOfArguments(md) == 4) {
                typedef void (*fn_def)(id, SEL, void *, BOOL);
                fn_def orig = (fn_def)method_getImplementation(md);
                method_setImplementation(md, imp_implementationWithBlock(^(id o, void *srcNode, BOOL after) {
                    static unsigned sDefLogs = 0u;
                    if (__atomic_fetch_add(&sDefLogs, 1u, __ATOMIC_RELAXED) < 4u) {
                        id sn = (__bridge id)srcNode;
                        vcam_log("BWGraph enableDeferredStart src=%s after=%d",
                                 sn ? object_getClassName(sn) : "nil", (int)after);
                    }
                    orig(o, defSel, srcNode, after);
                }));
            }
            SEL sdSel = sel_registerName("startDeferredSourceNodesIfNeeded");
            Method msd = class_getInstanceMethod(bwGraph, sdSel);
            if (msd && method_getNumberOfArguments(msd) == 2) {
                typedef void (*fn_sd)(id, SEL);
                fn_sd orig = (fn_sd)method_getImplementation(msd);
                method_setImplementation(msd, imp_implementationWithBlock(^(id o) {
                    static unsigned sSdLogs = 0u;
                    if (__atomic_fetch_add(&sSdLogs, 1u, __ATOMIC_RELAXED) < 4u) {
                        vcam_log("BWGraph startDeferredSourceNodesIfNeeded");
                    }
                    orig(o, sdSel);
                }));
            }
            SEL stpSel = sel_registerName("stop:");
            Method mstp = class_getInstanceMethod(bwGraph, stpSel);
            if (mstp && method_getNumberOfArguments(mstp) == 3) {
                const char *enc = method_getTypeEncoding(mstp);
                char a2[16] = {0};
                method_getArgumentType(mstp, 2, a2, sizeof(a2));
                if (enc && (enc[0] == 'B' || enc[0] == 'c') && a2[0] == '^' && a2[1] == '@') {
                    typedef BOOL (*fn_stp)(id, SEL, NSError * __autoreleasing *);
                    fn_stp orig = (fn_stp)method_getImplementation(mstp);
                    method_setImplementation(mstp, imp_implementationWithBlock(^BOOL(id o, NSError * __autoreleasing *errOut) {
                        BOOL ok = orig(o, stpSel, errOut);
                        static unsigned sStpLogs = 0u;
                        if (__atomic_fetch_add(&sStpLogs, 1u, __ATOMIC_RELAXED) < 4u) {
                            NSError *e = errOut ? *errOut : nil;
                            vcam_log("BWGraph stop: ok=%d err=%ld", (int)ok, e ? (long)e.code : 0L);
                        }
                        return ok;
                    }));
                }
            }
        }

        /* 5. Wave 3.44+3.45 zero-blindspot signature-checked read-only CMCapture hooks */
        int hkDevCP = 0, hkStrmCP = 0, hkCopySt = 0, hkVend = 0, hkMsc = 0, hkGrSt = 0, hkSsm = 0, hkCasm = 0, hkDisc = 0;

        /* ARC-safe helper block for 4-arg copyProperty:/getProperty: (id, SEL, id, int *) -> void * */
        int (^hookCopyProp4)(Class, const char *, const char *, const char *, uint32_t *) =
            ^int(Class cls, const char *selName, const char *who, const char *pfx, uint32_t *failCnt) {
                if (!cls) return 0;
                SEL s = sel_registerName(selName);
                Method m = class_getInstanceMethod(cls, s);
                if (!m || method_getNumberOfArguments(m) != 4) return 0;
                const char *enc = method_getTypeEncoding(m);
                char a3[16] = {0};
                method_getArgumentType(m, 3, a3, sizeof(a3));
                if (!enc || enc[0] != '@' || a3[0] != '^' || (a3[1] != 'i' && a3[1] != 'I')) return 0;
                typedef void *(*fn_cp4)(id, SEL, id, int *);
                fn_cp4 orig = (fn_cp4)method_getImplementation(m);
                method_setImplementation(m, imp_implementationWithBlock(^void *(id o, id prop, int *errOut) {
                    void *r = orig(o, s, prop, errOut);
                    int e = errOut ? *errOut : 0;
                    if (e != 0 && prop) {
                        NSString *kstr = [prop isKindOfClass:NSString.class] ? (NSString *)prop : [prop description];
                        if (vcam_dedup_tag([NSString stringWithFormat:@"%s.%@.%d", pfx, kstr, e], failCnt, 10u)) {
                            vcam_log("%s %s FAIL key=%s err=%d", who, selName, kstr.UTF8String ?: "?", e);
                        }
                    }
                    return r;
                }));
                return 1;
            };

        Class bwDevCls = objc_getClass("BWFigCaptureDevice");
        if (bwDevCls) {
            static uint32_t sDevCpFail = 0u;
            hkDevCP += hookCopyProp4(bwDevCls, "copyProperty:error:", "BWFCD", "dcp", &sDevCpFail);
            hkDevCP += hookCopyProp4(bwDevCls, "copyPropertyIfSupported:error:", "BWFCD", "dcps", &sDevCpFail);
            hkDevCP += hookCopyProp4(bwDevCls, "getProperty:error:", "BWFCD", "dgp", &sDevCpFail);
            hkDevCP += hookCopyProp4(bwDevCls, "getPropertyIfSupported:error:", "BWFCD", "dgps", &sDevCpFail);
            SEL rcSel = sel_registerName("requestControlOfStreams:clientPriority:");
            Method mrc = class_getInstanceMethod(bwDevCls, rcSel);
            if (mrc && method_getNumberOfArguments(mrc) == 4) {
                const char *enc = method_getTypeEncoding(mrc);
                char a3[16] = {0};
                method_getArgumentType(mrc, 3, a3, sizeof(a3));
                if (enc && (enc[0] == 'i' || enc[0] == 'I') && (a3[0] == 'i' || a3[0] == 'I')) {
                    typedef int (*fn_rc)(id, SEL, void *, int);
                    fn_rc orig = (fn_rc)method_getImplementation(mrc);
                    method_setImplementation(mrc, imp_implementationWithBlock(^int(id o, void *streams, int prio) {
                        int rc = orig(o, rcSel, streams, prio);
                        static unsigned sRcLogs = 0u;
                        if (__atomic_fetch_add(&sRcLogs, 1u, __ATOMIC_RELAXED) < 6u) {
                            id sObj = (__bridge id)streams;
                            NSUInteger cnt = [sObj isKindOfClass:NSArray.class] ? [(NSArray *)sObj count] : 0u;
                            vcam_log("BWFCD reqCtrl n=%lu prio=%d -> %d", (unsigned long)cnt, prio, rc);
                        }
                        return rc;
                    }));
                    hkDevCP++;
                }
            }
            SEL csSel = sel_registerName("copyStreamsWithPortTypes:error:");
            Method mcs = class_getInstanceMethod(bwDevCls, csSel);
            if (mcs && method_getNumberOfArguments(mcs) == 4) {
                const char *enc = method_getTypeEncoding(mcs);
                char a3[16] = {0};
                method_getArgumentType(mcs, 3, a3, sizeof(a3));
                if (enc && enc[0] == '@' && a3[0] == '^' && (a3[1] == 'i' || a3[1] == 'I')) {
                    typedef void *(*fn_cs)(id, SEL, id, int *);
                    fn_cs orig = (fn_cs)method_getImplementation(mcs);
                    method_setImplementation(mcs, imp_implementationWithBlock(^void *(id o, id ports, int *errOut) {
                        void *r = orig(o, csSel, ports, errOut);
                        static unsigned sCsLogs = 0u;
                        if (__atomic_fetch_add(&sCsLogs, 1u, __ATOMIC_RELAXED) < 8u) {
                            NSString *ps = [ports isKindOfClass:NSArray.class] ? [(NSArray *)ports componentsJoinedByString:@","] : @"?";
                            id rObj = (__bridge id)r;
                            NSUInteger cnt = [rObj isKindOfClass:NSArray.class] ? [(NSArray *)rObj count] : 0u;
                            vcam_log("BWFCD copyStreams [%s] -> n=%lu err=%d", ps.UTF8String ?: "?",
                                     (unsigned long)cnt, errOut ? *errOut : 0);
                        }
                        return r;
                    }));
                    hkCopySt = 1;
                }
            }
        }

        Class bwStrmCls = objc_getClass("BWFigCaptureStream");
        if (bwStrmCls) {
            static uint32_t sStrmCpFail = 0u;
            hkStrmCP += hookCopyProp4(bwStrmCls, "copyProperty:error:", "BWFCS", "scp", &sStrmCpFail);
            hkStrmCP += hookCopyProp4(bwStrmCls, "copyPropertyIfSupported:error:", "BWFCS", "scps", &sStrmCpFail);
            hkStrmCP += hookCopyProp4(bwStrmCls, "getProperty:error:", "BWFCS", "sgp", &sStrmCpFail);
            hkStrmCP += hookCopyProp4(bwStrmCls, "getPropertyIfSupported:error:", "BWFCS", "sgps", &sStrmCpFail);
            SEL ssSel = sel_registerName("start");
            Method mss = class_getInstanceMethod(bwStrmCls, ssSel);
            if (mss && method_getNumberOfArguments(mss) == 2) {
                const char *enc = method_getTypeEncoding(mss);
                if (enc && (enc[0] == 'i' || enc[0] == 'I')) {
                    typedef int (*fn_ss)(id, SEL);
                    fn_ss orig = (fn_ss)method_getImplementation(mss);
                    method_setImplementation(mss, imp_implementationWithBlock(^int(id o) {
                        int rc = orig(o, ssSel);
                        static unsigned sSsLogs = 0u;
                        if (__atomic_fetch_add(&sSsLogs, 1u, __ATOMIC_RELAXED) < 6u) {
                            vcam_log("BWFCS start -> %d", rc);
                        }
                        return rc;
                    }));
                    hkStrmCP++;
                }
            }
            SEL stSel = sel_registerName("stop");
            Method mst = class_getInstanceMethod(bwStrmCls, stSel);
            if (mst && method_getNumberOfArguments(mst) == 2) {
                const char *enc = method_getTypeEncoding(mst);
                if (enc && (enc[0] == 'i' || enc[0] == 'I')) {
                    typedef int (*fn_st)(id, SEL);
                    fn_st orig = (fn_st)method_getImplementation(mst);
                    method_setImplementation(mst, imp_implementationWithBlock(^int(id o) {
                        int rc = orig(o, stSel);
                        static unsigned sStLogs = 0u;
                        if (__atomic_fetch_add(&sStLogs, 1u, __ATOMIC_RELAXED) < 4u) {
                            vcam_log("BWFCS stop -> %d", rc);
                        }
                        return rc;
                    }));
                    hkStrmCP++;
                }
            }
        }

        Class bwVendCls = objc_getClass("BWFigCaptureDeviceVendor");
        if (bwVendCls) {
            SEL vdSel = sel_registerName("copyDeviceWithID:forClient:informClientWhenDeviceAvailableAgain:error:");
            Method m = class_getInstanceMethod(bwVendCls, vdSel);
            if (m && method_getNumberOfArguments(m) == 6) {
                const char *enc = method_getTypeEncoding(m);
                char a3[16] = {0}, a5[16] = {0};
                method_getArgumentType(m, 3, a3, sizeof(a3));
                method_getArgumentType(m, 5, a5, sizeof(a5));
                if (enc && enc[0] == '@' && (a3[0] == 'i' || a3[0] == 'I') && a5[0] == '^' && (a5[1] == 'i' || a5[1] == 'I')) {
                    typedef void *(*fn_vd)(id, SEL, id, int, BOOL, int *);
                    fn_vd orig = (fn_vd)method_getImplementation(m);
                    method_setImplementation(m, imp_implementationWithBlock(^void *(id o, id devID, int cliID, BOOL inform, int *errOut) {
                        void *r = orig(o, vdSel, devID, cliID, inform, errOut);
                        static unsigned sVdLogs = 0u;
                        if (__atomic_fetch_add(&sVdLogs, 1u, __ATOMIC_RELAXED) < 8u) {
                            NSString *ds = [devID isKindOfClass:NSString.class] ? (NSString *)devID : @"nil";
                            vcam_log("Vendor copyDev id=%s cli=%d ok=%d err=%d", ds.UTF8String ?: "?",
                                     cliID, r ? 1 : 0, errOut ? *errOut : 0);
                        }
                        return r;
                    }));
                    hkVend++;
                }
            }
            SEL pwSel = sel_registerName("prewarmDefaultVideoDeviceForPID:completionHandler:");
            Method mpw = class_getInstanceMethod(bwVendCls, pwSel);
            if (mpw && method_getNumberOfArguments(mpw) == 4) {
                char a2[16] = {0};
                method_getArgumentType(mpw, 2, a2, sizeof(a2));
                if (a2[0] == 'i' || a2[0] == 'I') {
                    typedef void (*fn_pw)(id, SEL, int, void *);
                    fn_pw orig = (fn_pw)method_getImplementation(mpw);
                    method_setImplementation(mpw, imp_implementationWithBlock(^(id o, int pid, void *handler) {
                        static unsigned sPwLogs = 0u;
                        if (__atomic_fetch_add(&sPwLogs, 1u, __ATOMIC_RELAXED) < 6u) {
                            vcam_log("Vendor prewarm pid=%d", pid);
                        }
                        orig(o, pwSel, pid, handler);
                    }));
                    hkVend++;
                }
            }
            SEL vcsSel = sel_registerName("copyStreamsFromDevice:positions:deviceTypes:deviceClientPriority:allowsStreamControlLoss:error:");
            Method mvcs = class_getInstanceMethod(bwVendCls, vcsSel);
            if (mvcs && method_getNumberOfArguments(mvcs) == 8) {
                const char *enc = method_getTypeEncoding(mvcs);
                char a5[16] = {0}, a7[16] = {0};
                method_getArgumentType(mvcs, 5, a5, sizeof(a5));
                method_getArgumentType(mvcs, 7, a7, sizeof(a7));
                if (enc && enc[0] == '@' && (a5[0] == 'i' || a5[0] == 'I') && a7[0] == '^' && (a7[1] == 'i' || a7[1] == 'I')) {
                    typedef void *(*fn_vcs)(id, SEL, void *, void *, void *, int, BOOL, int *);
                    fn_vcs orig = (fn_vcs)method_getImplementation(mvcs);
                    method_setImplementation(mvcs, imp_implementationWithBlock(^void *(id o, void *dev, void *pos, void *dt, int prio, BOOL loss, int *errOut) {
                        void *r = orig(o, vcsSel, dev, pos, dt, prio, loss, errOut);
                        static unsigned sVcsLogs = 0u;
                        if (__atomic_fetch_add(&sVcsLogs, 1u, __ATOMIC_RELAXED) < 8u) {
                            id rObj = (__bridge id)r;
                            NSUInteger cnt = [rObj isKindOfClass:NSArray.class] ? [(NSArray *)rObj count] : 0u;
                            vcam_log("Vendor copyStreams prio=%d -> n=%lu err=%d", prio, (unsigned long)cnt, errOut ? *errOut : 0);
                        }
                        return r;
                    }));
                    hkVend++;
                }
            }
            SEL pubSel = sel_registerName("copyDeviceForPublishingWithID:error:");
            Method mpub = class_getInstanceMethod(bwVendCls, pubSel);
            if (mpub && method_getNumberOfArguments(mpub) == 4) {
                const char *enc = method_getTypeEncoding(mpub);
                char a3[16] = {0};
                method_getArgumentType(mpub, 3, a3, sizeof(a3));
                if (enc && enc[0] == '@' && a3[0] == '^' && (a3[1] == 'i' || a3[1] == 'I')) {
                    typedef void *(*fn_pub)(id, SEL, id, int *);
                    fn_pub orig = (fn_pub)method_getImplementation(mpub);
                    method_setImplementation(mpub, imp_implementationWithBlock(^void *(id o, id devID, int *errOut) {
                        void *r = orig(o, pubSel, devID, errOut);
                        static unsigned sPubLogs = 0u;
                        if (__atomic_fetch_add(&sPubLogs, 1u, __ATOMIC_RELAXED) < 6u) {
                            NSString *ds = [devID isKindOfClass:NSString.class] ? (NSString *)devID : @"nil";
                            vcam_log("Vendor copyDevPub id=%s ok=%d err=%d",
                                     ds.UTF8String ?: "?", r ? 1 : 0, errOut ? *errOut : 0);
                        }
                        return r;
                    }));
                    hkVend++;
                }
            }
            SEL tbSel = sel_registerName("takeBackDevice:forClient:informClientWhenDeviceAvailableAgain:prefersDeviceInvalidatedImmediately:");
            Method mtb = class_getInstanceMethod(bwVendCls, tbSel);
            if (mtb && method_getNumberOfArguments(mtb) == 6) {
                char a3[16] = {0};
                method_getArgumentType(mtb, 3, a3, sizeof(a3));
                if (a3[0] == 'i' || a3[0] == 'I') {
                    typedef void (*fn_tb)(id, SEL, void *, int, BOOL, BOOL);
                    fn_tb orig = (fn_tb)method_getImplementation(mtb);
                    method_setImplementation(mtb, imp_implementationWithBlock(^(id o, void *dev, int cli, BOOL inf, BOOL imm) {
                        static unsigned sTbLogs = 0u;
                        if (__atomic_fetch_add(&sTbLogs, 1u, __ATOMIC_RELAXED) < 6u) {
                            vcam_log("Vendor takeBack cli=%d inf=%d imm=%d", cli, (int)inf, (int)imm);
                        }
                        orig(o, tbSel, dev, cli, inf, imm);
                    }));
                    hkVend++;
                }
            }
        }

        Class mscCls = objc_getClass("BWMultiStreamCameraSourceNode");
        if (mscCls) {
            SEL stSel = sel_registerName("start:");
            Method m = class_getInstanceMethod(mscCls, stSel);
            if (m && method_getNumberOfArguments(m) == 3) {
                const char *enc = method_getTypeEncoding(m);
                char a2[16] = {0};
                method_getArgumentType(m, 2, a2, sizeof(a2));
                if (enc && (enc[0] == 'B' || enc[0] == 'c') && a2[0] == '^' && a2[1] == '@') {
                    typedef BOOL (*fn_st)(id, SEL, NSError * __autoreleasing *);
                    fn_st orig = (fn_st)method_getImplementation(m);
                    method_setImplementation(m, imp_implementationWithBlock(^BOOL(id o, NSError * __autoreleasing *errOut) {
                        BOOL ok = orig(o, stSel, errOut);
                        static unsigned sMscLogs = 0u;
                        if (__atomic_fetch_add(&sMscLogs, 1u, __ATOMIC_RELAXED) < 8u) {
                            NSError *e = errOut ? *errOut : nil;
                            vcam_log("BWMultiStreamCam start: ok=%d err=%ld", (int)ok, e ? (long)e.code : 0L);
                        }
                        return ok;
                    }));
                    hkMsc = 1;
                }
            }
        }

        if (bwGraph) {
            SEL gsSel = sel_registerName("start:");
            Method m = class_getInstanceMethod(bwGraph, gsSel);
            if (m && method_getNumberOfArguments(m) == 3) {
                const char *enc = method_getTypeEncoding(m);
                char a2[16] = {0};
                method_getArgumentType(m, 2, a2, sizeof(a2));
                if (enc && (enc[0] == 'B' || enc[0] == 'c') && a2[0] == '^' && a2[1] == '@') {
                    typedef BOOL (*fn_gs)(id, SEL, NSError * __autoreleasing *);
                    fn_gs orig = (fn_gs)method_getImplementation(m);
                    method_setImplementation(m, imp_implementationWithBlock(^BOOL(id o, NSError * __autoreleasing *errOut) {
                        BOOL ok = orig(o, gsSel, errOut);
                        static unsigned sGsLogs = 0u;
                        if (__atomic_fetch_add(&sGsLogs, 1u, __ATOMIC_RELAXED) < 8u) {
                            NSError *e = errOut ? *errOut : nil;
                            vcam_log("BWGraph start: ok=%d err=%ld", (int)ok, e ? (long)e.code : 0L);
                        }
                        return ok;
                    }));
                    hkGrSt = 1;
                }
            }
        }

        /* 6. FigCaptureSessionStateManager read-only state/interruption hooks (ivars read by name) */
        Class ssmCls = objc_getClass("FigCaptureSessionStateManager");
        if (ssmCls) {
            void (^ssmSnap)(id, char *, size_t) = ^(id o, char *buf, size_t cap) {
                if (!o || cap == 0u) return;
                Class c = object_getClass(o);
                const char *base = (const char *)(__bridge void *)o;
                Ivar iCs = class_getInstanceVariable(c, "_clientStartedSession");
                Ivar iBg = class_getInstanceVariable(c, "_backgrounded");
                Ivar iMl = class_getInstanceVariable(c, "_inMultitaskingMode");
                Ivar iWn = class_getInstanceVariable(c, "_inWindow");
                Ivar iPp = class_getInstanceVariable(c, "_inPictureInPicture");
                Ivar iSt = class_getInstanceVariable(c, "_cameraStolen");
                Ivar iUc = class_getInstanceVariable(c, "_sessionUsesCamera");
                Ivar iMo = class_getInstanceVariable(c, "_multitaskingModeAllowed");
                Ivar iSs = class_getInstanceVariable(c, "_sessionStatus");
                Ivar iIe = class_getInstanceVariable(c, "_sessionWasInterruptedWithError");
                Ivar iRe = class_getInstanceVariable(c, "_runtimeError");
                snprintf(buf, cap, "cs=%d bg=%d ml=%d wn=%d pp=%d st=%d uc=%d mOK=%d ss=%d ie=%d re=%d",
                         iCs ? (int)*(const uint8_t *)(base + ivar_getOffset(iCs)) : -1,
                         iBg ? (int)*(const uint8_t *)(base + ivar_getOffset(iBg)) : -1,
                         iMl ? (int)*(const uint8_t *)(base + ivar_getOffset(iMl)) : -1,
                         iWn ? (int)*(const uint8_t *)(base + ivar_getOffset(iWn)) : -1,
                         iPp ? (int)*(const uint8_t *)(base + ivar_getOffset(iPp)) : -1,
                         iSt ? (int)*(const uint8_t *)(base + ivar_getOffset(iSt)) : -1,
                         iUc ? (int)*(const uint8_t *)(base + ivar_getOffset(iUc)) : -1,
                         iMo ? (int)*(const uint8_t *)(base + ivar_getOffset(iMo)) : -1,
                         iSs ? *(const int32_t *)(base + ivar_getOffset(iSs)) : -1,
                         iIe ? *(const int32_t *)(base + ivar_getOffset(iIe)) : 0,
                         iRe ? *(const int32_t *)(base + ivar_getOffset(iRe)) : 0);
            };

            SEL scSel = sel_registerName("clientRequestedSetConfigurationWithUsesCamera:usesMic:multitaskingModeAllowed:");
            Method msc2 = class_getInstanceMethod(ssmCls, scSel);
            if (msc2 && method_getNumberOfArguments(msc2) == 5) {
                const char *enc = method_getTypeEncoding(msc2);
                if (enc && (enc[0] == 'B' || enc[0] == 'c')) {
                    typedef BOOL (*fn_sc2)(id, SEL, BOOL, BOOL, BOOL);
                    fn_sc2 orig = (fn_sc2)method_getImplementation(msc2);
                    method_setImplementation(msc2, imp_implementationWithBlock(^BOOL(id o, BOOL uCam, BOOL uMic, BOOL mOK) {
                        BOOL r = orig(o, scSel, uCam, uMic, mOK);
                        static unsigned sCnt = 0u;
                        if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 6u) {
                            char sn[96]; ssmSnap(o, sn, sizeof(sn));
                            vcam_log("SSM setCfg cam=%d mic=%d mOK=%d -> %d (%s)", (int)uCam, (int)uMic, (int)mOK, (int)r, sn);
                        }
                        return r;
                    }));
                    hkSsm++;
                }
            }
            SEL rsSel = sel_registerName("clientRequestedStartRunning");
            Method mrs = class_getInstanceMethod(ssmCls, rsSel);
            if (mrs && method_getNumberOfArguments(mrs) == 2) {
                typedef void (*fn_rs)(id, SEL);
                fn_rs orig = (fn_rs)method_getImplementation(mrs);
                method_setImplementation(mrs, imp_implementationWithBlock(^(id o) {
                    orig(o, rsSel);
                    static unsigned sCnt = 0u;
                    if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 6u) {
                        char sn[96]; ssmSnap(o, sn, sizeof(sn));
                        vcam_log("SSM reqStart (%s)", sn);
                    }
                }));
                hkSsm++;
            }
            SEL asSel = sel_registerName("systemApplicationStateChangedToBackgrounded:inMultitaskingMode:windowed:pictureInPicture:foregroundAutoResumeDisabled:");
            Method mas = class_getInstanceMethod(ssmCls, asSel);
            if (mas && method_getNumberOfArguments(mas) == 7) {
                const char *enc = method_getTypeEncoding(mas);
                if (enc && (enc[0] == 'B' || enc[0] == 'c')) {
                    typedef BOOL (*fn_as)(id, SEL, BOOL, BOOL, BOOL, BOOL, BOOL);
                    fn_as orig = (fn_as)method_getImplementation(mas);
                    method_setImplementation(mas, imp_implementationWithBlock(^BOOL(id o, BOOL bg, BOOL ml, BOOL wn, BOOL pp, BOOL noAr) {
                        BOOL r = orig(o, asSel, bg, ml, wn, pp, noAr);
                        static unsigned sCnt = 0u;
                        if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 8u) {
                            char sn[96]; ssmSnap(o, sn, sizeof(sn));
                            vcam_log("SSM appSt bg=%d ml=%d wn=%d pp=%d noAR=%d -> %d (%s)",
                                     (int)bg, (int)ml, (int)wn, (int)pp, (int)noAr, (int)r, sn);
                        }
                        return r;
                    }));
                    hkSsm++;
                }
            }
            SEL alSel = sel_registerName("checkSessionAllowedToRunWithConfigurationUsesCamera:usesMic:");
            Method mal = class_getInstanceMethod(ssmCls, alSel);
            if (mal && method_getNumberOfArguments(mal) == 4) {
                const char *enc = method_getTypeEncoding(mal);
                if (enc && (enc[0] == 'i' || enc[0] == 'I')) {
                    typedef int (*fn_al)(id, SEL, BOOL, BOOL);
                    fn_al orig = (fn_al)method_getImplementation(mal);
                    method_setImplementation(mal, imp_implementationWithBlock(^int(id o, BOOL uCam, BOOL uMic) {
                        int err = orig(o, alSel, uCam, uMic);
                        static unsigned sCnt = 0u;
                        if (err != 0 || sCnt < 2u) {
                            if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 8u) {
                                char sn[96]; ssmSnap(o, sn, sizeof(sn));
                                vcam_log("SSM allow cam=%d mic=%d -> %d (%s)", (int)uCam, (int)uMic, err, sn);
                            }
                        }
                        return err;
                    }));
                    hkSsm++;
                }
            }
            SEL ruSel = sel_registerName("sessionUpdatedRunningStatus:withError:");
            Method mru = class_getInstanceMethod(ssmCls, ruSel);
            if (mru && method_getNumberOfArguments(mru) == 4) {
                char a2[16] = {0}, a3[16] = {0};
                method_getArgumentType(mru, 2, a2, sizeof(a2));
                method_getArgumentType(mru, 3, a3, sizeof(a3));
                if ((a2[0] == 'i' || a2[0] == 'I') && (a3[0] == 'i' || a3[0] == 'I')) {
                    typedef void (*fn_ru)(id, SEL, int, int);
                    fn_ru orig = (fn_ru)method_getImplementation(mru);
                    method_setImplementation(mru, imp_implementationWithBlock(^(id o, int st, int err) {
                        orig(o, ruSel, st, err);
                        static unsigned sCnt = 0u;
                        if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 8u) {
                            vcam_log("SSM runSt=%d err=%d", st, err);
                        }
                    }));
                    hkSsm++;
                }
            }
            SEL gfSel = sel_registerName("sessionGraphFailedToStartWithError:");
            Method mgf = class_getInstanceMethod(ssmCls, gfSel);
            if (mgf && method_getNumberOfArguments(mgf) == 3) {
                const char *enc = method_getTypeEncoding(mgf);
                char a2[16] = {0};
                method_getArgumentType(mgf, 2, a2, sizeof(a2));
                if (enc && (enc[0] == 'B' || enc[0] == 'c') && (a2[0] == 'i' || a2[0] == 'I')) {
                    typedef BOOL (*fn_gf)(id, SEL, int);
                    fn_gf orig = (fn_gf)method_getImplementation(mgf);
                    method_setImplementation(mgf, imp_implementationWithBlock(^BOOL(id o, int err) {
                        BOOL r = orig(o, gfSel, err);
                        static unsigned sCnt = 0u;
                        if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 6u) {
                            vcam_log("SSM graphFail err=%d -> %d", err, (int)r);
                        }
                        return r;
                    }));
                    hkSsm++;
                }
            }
            SEL itSel = sel_registerName("sessionInterruptionTriggered:");
            Method mit = class_getInstanceMethod(ssmCls, itSel);
            if (mit && method_getNumberOfArguments(mit) == 3) {
                const char *enc = method_getTypeEncoding(mit);
                if (enc && (enc[0] == 'B' || enc[0] == 'c')) {
                    typedef BOOL (*fn_it)(id, SEL, void *);
                    fn_it orig = (fn_it)method_getImplementation(mit);
                    method_setImplementation(mit, imp_implementationWithBlock(^BOOL(id o, void *stObj) {
                        BOOL r = orig(o, itSel, stObj);
                        static unsigned sCnt = 0u;
                        if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 6u) {
                            id s = (__bridge id)stObj;
                            NSString *desc = s ? [s description] : @"nil";
                            vcam_log("SSM intrTrig -> %d %.64s", (int)r, desc.UTF8String ?: "?");
                        }
                        return r;
                    }));
                    hkSsm++;
                }
            }
            SEL caSel = sel_registerName("cameraDeviceAvailabilityChangedWithReason:available:interruptor:");
            Method mca = class_getInstanceMethod(ssmCls, caSel);
            if (mca && method_getNumberOfArguments(mca) == 5) {
                const char *enc = method_getTypeEncoding(mca);
                char a2[16] = {0};
                method_getArgumentType(mca, 2, a2, sizeof(a2));
                if (enc && (enc[0] == 'B' || enc[0] == 'c') && (a2[0] == 'i' || a2[0] == 'I')) {
                    typedef BOOL (*fn_ca)(id, SEL, int, BOOL, void *);
                    fn_ca orig = (fn_ca)method_getImplementation(mca);
                    method_setImplementation(mca, imp_implementationWithBlock(^BOOL(id o, int rsn, BOOL av, void *who) {
                        BOOL r = orig(o, caSel, rsn, av, who);
                        static unsigned sCnt = 0u;
                        if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 6u) {
                            id w = (__bridge id)who;
                            NSString *ws = [w isKindOfClass:NSString.class] ? (NSString *)w : @"nil";
                            vcam_log("SSM camAvail r=%d av=%d who=%s -> %d", rsn, (int)av, ws.UTF8String ?: "nil", (int)r);
                        }
                        return r;
                    }));
                    hkSsm++;
                }
            }
        }

        /* 7. FigCaptureClientApplicationStateMonitor read-only hooks (BKS / FBSDisplayLayout / Lock) */
        Class casmCls = objc_getClass("FigCaptureClientApplicationStateMonitor");
        if (casmCls) {
            static uint32_t sCasmCnt = 0u;
            void (^casmLog)(const char *, id) = ^(const char *tag, id o) {
                if (!o) return;
                Class c = object_getClass(o);
                const char *base = (const char *)(__bridge void *)o;
                Ivar iAs = class_getInstanceVariable(c, "_applicationState");
                Ivar iBk = class_getInstanceVariable(c, "_bksApplicationState");
                Ivar iBi = class_getInstanceVariable(c, "_bksApplicationStateInitialized");
                Ivar iLs = class_getInstanceVariable(c, "_layoutState");
                Ivar iLi = class_getInstanceVariable(c, "_layoutStateInitialized");
                Ivar iAg = class_getInstanceVariable(c, "_aggregateLayoutState");
                Ivar iRb = class_getInstanceVariable(c, "_rawBackgroundedState");
                Ivar iLk = class_getInstanceVariable(c, "_deviceIsLocked");
                Ivar iLki = class_getInstanceVariable(c, "_deviceLockStateInitialized");
                int32_t as = iAs ? *(const int32_t *)(base + ivar_getOffset(iAs)) : -1;
                uint32_t bk = iBk ? *(const uint32_t *)(base + ivar_getOffset(iBk)) : 0u;
                int bi = iBi ? (int)*(const uint8_t *)(base + ivar_getOffset(iBi)) : -1;
                int32_t ls = iLs ? *(const int32_t *)(base + ivar_getOffset(iLs)) : -1;
                int li = iLi ? (int)*(const uint8_t *)(base + ivar_getOffset(iLi)) : -1;
                int32_t ag = iAg ? *(const int32_t *)(base + ivar_getOffset(iAg)) : -1;
                int rb = iRb ? (int)*(const uint8_t *)(base + ivar_getOffset(iRb)) : -1;
                int lk = iLk ? (int)*(const uint8_t *)(base + ivar_getOffset(iLk)) : -1;
                int lki = iLki ? (int)*(const uint8_t *)(base + ivar_getOffset(iLki)) : -1;
                NSString *app = @"?";
                if ([o respondsToSelector:sel_registerName("applicationID")]) {
                    id a = ((id (*)(id, SEL))objc_msgSend)(o, sel_registerName("applicationID"));
                    if ([a isKindOfClass:NSString.class]) app = (NSString *)a;
                }
                NSString *dedupKey = [NSString stringWithFormat:@"casm.%@.%d.%u.%d.%d.%d.%d", app, as, bk, ls, ag, rb, lk];
                if (vcam_dedup_tag(dedupKey, &sCasmCnt, 10u)) {
                    vcam_log("CASM(%s) app=%s st=%d bks=%u/%d lay=%d/%d agg=%d rbg=%d lck=%d/%d",
                             tag, app.UTF8String ?: "?", as, bk, bi, ls, li, ag, rb, lk, lki);
                }
            };
            SEL uSel = sel_registerName("updateApplicationState");
            Method mu = class_getInstanceMethod(casmCls, uSel);
            if (mu && method_getNumberOfArguments(mu) == 2) {
                typedef void (*fn_u)(id, SEL);
                fn_u orig = (fn_u)method_getImplementation(mu);
                method_setImplementation(mu, imp_implementationWithBlock(^(id o) {
                    orig(o, uSel);
                    casmLog("upd", o);
                }));
                hkCasm++;
            }
            SEL lSel = sel_registerName("layoutMonitor:didUpdateLayout:");
            Method ml = class_getInstanceMethod(casmCls, lSel);
            if (ml && method_getNumberOfArguments(ml) == 4) {
                typedef void (*fn_l)(id, SEL, void *, void *);
                fn_l orig = (fn_l)method_getImplementation(ml);
                method_setImplementation(ml, imp_implementationWithBlock(^(id o, void *mon, void *lay) {
                    orig(o, lSel, mon, lay);
                    casmLog("lay", o);
                }));
                hkCasm++;
            }
            SEL dSel = sel_registerName("deviceLockStateMonitor:didUpdateDeviceLockState:");
            Method md2 = class_getInstanceMethod(casmCls, dSel);
            if (md2 && method_getNumberOfArguments(md2) == 4) {
                typedef void (*fn_d)(id, SEL, void *, BOOL);
                fn_d orig = (fn_d)method_getImplementation(md2);
                method_setImplementation(md2, imp_implementationWithBlock(^(id o, void *mon, BOOL locked) {
                    orig(o, dSel, mon, locked);
                    casmLog("lck", o);
                }));
                hkCasm++;
            }
        }

        /* 8. Wave 3.45 read-only discovery hooks: FigCaptureSourceBackingsProvider & FigCaptureCameraParameters */
        Class fsbpCls = objc_getClass("FigCaptureSourceBackingsProvider");
        if (fsbpCls) {
            SEL fiSel = sel_registerName("initWithSourceInfoDictionaries:commonSettings:");
            Method mfi = class_getInstanceMethod(fsbpCls, fiSel);
            if (mfi && method_getNumberOfArguments(mfi) == 4) {
                const char *enc = method_getTypeEncoding(mfi);
                if (enc && enc[0] == '@') {
                    typedef void *(*fn_fi)(id, SEL, void *, void *);
                    fn_fi orig = (fn_fi)method_getImplementation(mfi);
                    method_setImplementation(mfi, imp_implementationWithBlock(^void *(id o, void *srcs, void *common) {
                        void *r = orig(o, fiSel, srcs, common);
                        static unsigned sFiLogs = 0u;
                        if (__atomic_fetch_add(&sFiLogs, 1u, __ATOMIC_RELAXED) < 6u) {
                            id sObj = (__bridge id)srcs;
                            NSUInteger cnt = [sObj isKindOfClass:NSArray.class] ? [(NSArray *)sObj count] : 0u;
                            NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:4u];
                            if ([sObj isKindOfClass:NSArray.class]) {
                                for (id d in (NSArray *)sObj) {
                                    if (![d isKindOfClass:NSDictionary.class]) continue;
                                    NSDictionary *dict = (NSDictionary *)d;
                                    NSDictionary *attrs = [dict[@"Attributes"] isKindOfClass:NSDictionary.class] ? dict[@"Attributes"] : nil;
                                    id pos = attrs ? (attrs[@"Position"] ?: attrs[@"DeviceType"] ?: attrs[@"LocalizedName"]) : nil;
                                    id nm = pos ?: dict[@"UniqueID"] ?: dict[@"LocalizedName"] ?: @"?";
                                    id mt = dict[@"MediaType"] ?: dict[@"mediaType"];
                                    NSString *mtStr = @"?";
                                    if ([mt isKindOfClass:NSNumber.class]) {
                                        uint32_t fcc = [mt unsignedIntValue];
                                        char cs[5] = { (char)((fcc >> 24) & 0x7Fu), (char)((fcc >> 16) & 0x7Fu),
                                                       (char)((fcc >> 8) & 0x7Fu), (char)(fcc & 0x7Fu), '\0' };
                                        mtStr = [NSString stringWithUTF8String:cs] ?: @"?";
                                    } else if (mt) {
                                        mtStr = [mt description];
                                    }
                                    [names addObject:[NSString stringWithFormat:@"%@(%@)", nm, mtStr]];
                                    if (names.count >= 4u) break;
                                }
                            }
                            NSString *joined = (names.count > 0u) ? [names componentsJoinedByString:@","] : @"-";
                            vcam_log("FSBP init n=%lu ok=%d [%.72s]",
                                     (unsigned long)cnt, r ? 1 : 0, joined.UTF8String ?: "-");
                        }
                        return r;
                    }));
                    hkDisc++;
                }
            }
        }
        if (cp) {
            SEL imSel = sel_registerName("initWithModelSpecificName:");
            Method mim = class_getInstanceMethod(cp, imSel);
            if (mim && method_getNumberOfArguments(mim) == 3) {
                const char *enc = method_getTypeEncoding(mim);
                if (enc && enc[0] == '@') {
                    typedef void *(*fn_im)(id, SEL, void *);
                    fn_im orig = (fn_im)method_getImplementation(mim);
                    method_setImplementation(mim, imp_implementationWithBlock(^void *(id o, void *modelName) {
                        void *r = orig(o, imSel, modelName);
                        static unsigned sImLogs = 0u;
                        if (__atomic_fetch_add(&sImLogs, 1u, __ATOMIC_RELAXED) < 4u) {
                            id mObj = (__bridge id)modelName;
                            NSString *ms = [mObj isKindOfClass:NSString.class] ? (NSString *)mObj : @"nil";
                            vcam_log("CamParams init model=%s ok=%d", ms.UTF8String ?: "nil", r ? 1 : 0);
                        }
                        return r;
                    }));
                    hkDisc++;
                }
            }
        }

        /* 9. Wave 3.50 BWPixelTransferNode SW fallback + Landscape orientation + pipeline telemetry */
        int hkStill = 0, hkPipe = 0, hkOrient = 0;
        static uint32_t sNodeRenderCnts[8] = {0};
        static uint32_t sNodeErrCnts[8] = {0};
        int (^hookNodeRender)(const char *, const char *, size_t, bool) =
            ^int(const char *clsName, const char *tag, size_t slot, bool milestoneOnly) {
                Class c = objc_getClass(clsName);
                if (!c || slot >= 8u) return 0;
                SEL s = sel_registerName("renderSampleBuffer:forInput:");
                Method m = class_getInstanceMethod(c, s);
                if (!m || method_getNumberOfArguments(m) != 4) return 0;
                Class sc = class_getSuperclass(c);
                if (sc && m == class_getInstanceMethod(sc, s)) return 0;
                const char *enc = method_getTypeEncoding(m);
                if (!enc || enc[0] != 'v') return 0;
                typedef void (*fn_r)(id, SEL, void *, void *);
                fn_r orig = (fn_r)method_getImplementation(m);
                uint32_t *cntPtr = &sNodeRenderCnts[slot];
                method_setImplementation(m, imp_implementationWithBlock(^(id o, void *sb, void *inp) {
                    uint32_t n = __atomic_add_fetch(cntPtr, 1u, __ATOMIC_RELAXED);
                    if (milestoneOnly ? (n == 1u || n == 30u || (n % 300u) == 0u) : (n <= 8u)) {
                        vcam_log("PIPE %s render #%u sb=%d", tag, n, sb ? 1 : 0);
                    }
                    orig(o, s, sb, inp);
                }));
                return 1;
            };
        int (^hookNodeErr)(const char *, const char *, size_t) =
            ^int(const char *clsName, const char *tag, size_t slot) {
                Class c = objc_getClass(clsName);
                if (!c || slot >= 8u) return 0;
                SEL s = sel_registerName("handleNodeError:forInput:");
                Method m = class_getInstanceMethod(c, s);
                if (!m || method_getNumberOfArguments(m) != 4) return 0;
                Class sc = class_getSuperclass(c);
                if (sc && m == class_getInstanceMethod(sc, s)) return 0;
                const char *enc = method_getTypeEncoding(m);
                if (!enc || enc[0] != 'v') return 0;
                typedef void (*fn_e)(id, SEL, void *, void *);
                fn_e orig = (fn_e)method_getImplementation(m);
                uint32_t *cntPtr = &sNodeErrCnts[slot];
                method_setImplementation(m, imp_implementationWithBlock(^(id o, void *errObj, void *inp) {
                    uint32_t n = __atomic_add_fetch(cntPtr, 1u, __ATOMIC_RELAXED);
                    if (n <= 8u) {
                        id eo = (__bridge id)errObj;
                        int ec = 0;
                        SEL ecSel = sel_registerName("errorCode");
                        if (eo && [eo respondsToSelector:ecSel]) {
                            ec = ((int (*)(id, SEL))objc_msgSend)(eo, ecSel);
                        }
                        const char *cname = o ? object_getClassName(o) : tag;
                        vcam_log("PIPE %s nodeErr #%u code=%d", cname ?: tag, n, ec);
                    }
                    orig(o, s, errObj, inp);
                }));
                return 1;
            };

        /* 9a. BWPixelTransferNode Wave 3.54 landscape config normalization (didSelectFormat:forInput: &
         *     prepareForCurrentConfigurationToBecomeLive) so BWImageQueueSinkNode & preview layer
         *     negotiate true 4:3 landscape (2232x1674 Rear / 2736x2052 Front, eliminating 1.78x zoom!)
         *     + safety-net LANDSCAPE-BYPASS & pure-C NV12 SW fallback if VT drops on any path. */
        Class xferCls = objc_getClass("BWPixelTransferNode");
        if (xferCls) {
            Class sc = class_getSuperclass(xferCls);
            SEL dsfSel = sel_registerName("didSelectFormat:forInput:");
            Method mdsf = class_getInstanceMethod(xferCls, dsfSel);
            if (mdsf && method_getNumberOfArguments(mdsf) == 4 &&
                !(sc && mdsf == class_getInstanceMethod(sc, dsfSel)) &&
                method_getTypeEncoding(mdsf)[0] == 'v') {
                typedef void (*fn_dsf)(id, SEL, void *, void *);
                fn_dsf orig = (fn_dsf)method_getImplementation(mdsf);
                method_setImplementation(mdsf, imp_implementationWithBlock(^(id o, void *fmt, void *inp) {
                    vcam_xfer_normalize_landscape_cfg(o, "didSelectFmt");
                    orig(o, dsfSel, fmt, inp);
                }));
                hkOrient++;
            }
            SEL prpSel = sel_registerName("prepareForCurrentConfigurationToBecomeLive");
            Method mprp = class_getInstanceMethod(xferCls, prpSel);
            if (mprp && method_getNumberOfArguments(mprp) == 2 &&
                !(sc && mprp == class_getInstanceMethod(sc, prpSel)) &&
                method_getTypeEncoding(mprp)[0] == 'v') {
                typedef void (*fn_prp)(id, SEL);
                fn_prp orig = (fn_prp)method_getImplementation(mprp);
                method_setImplementation(mprp, imp_implementationWithBlock(^(id o) {
                    vcam_xfer_normalize_landscape_cfg(o, "prepareLive");
                    orig(o, prpSel);
                }));
                hkOrient++;
            }
            SEL rs = sel_registerName("renderSampleBuffer:forInput:");
            Method mr = class_getInstanceMethod(xferCls, rs);
            if (mr && method_getNumberOfArguments(mr) == 4 &&
                !(sc && mr == class_getInstanceMethod(sc, rs)) &&
                method_getTypeEncoding(mr)[0] == 'v') {
                typedef void (*fn_xr)(id, SEL, void *, void *);
                fn_xr orig = (fn_xr)method_getImplementation(mr);
                method_setImplementation(mr, imp_implementationWithBlock(^(id o, void *sb, void *inp) {
                    uint32_t n = __atomic_add_fetch(&sNodeRenderCnts[0], 1u, __ATOMIC_RELAXED);
                    if (n == 1u || n == 30u || (n % 300u) == 0u) {
                        vcam_log("PIPE Xfer render #%u sb=%d", n, sb ? 1 : 0);
                    }
                    id outObj = o ? ((id (*)(id, SEL))objc_msgSend)(o, sel_registerName("output")) : nil;
                    SEL numSel = sel_registerName("numberOfBuffersEmitted");
                    bool hasNum = (outObj && [outObj respondsToSelector:numSel]);
                    uint32_t before = hasNum ? ((uint32_t (*)(id, SEL))objc_msgSend)(outObj, numSel) : 0u;
                    CVPixelBufferRef pb0 = sb ? CMSampleBufferGetImageBuffer((CMSampleBufferRef)sb) : NULL;
                    const uint32_t sw0 = pb0 ? (uint32_t)CVPixelBufferGetWidth(pb0) : 0u;
                    const uint32_t sh0 = pb0 ? (uint32_t)CVPixelBufferGetHeight(pb0) : 0u;
                    const uint64_t ow0 = vcam_read_ivar_u64(o, "_outputWidth", 0ULL);
                    const uint64_t oh0 = vcam_read_ivar_u64(o, "_outputHeight", 0ULL);
                    int rot0 = vcam_read_ivar_i32(o, "_rotationDegrees", 0);
                    if (rot0 == 0) rot0 = vcam_read_ivar_i32(o, "_liveRotationDegrees", 0);
                    const int crop0 = vcam_read_ivar_i32(o, "_cropMode", 0);
                    if (before == 0u && sb) {
                        static unsigned sCfgLogs = 0u;
                        if (__atomic_fetch_add(&sCfgLogs, 1u, __ATOMIC_RELAXED) < 8u) {
                            vcam_log("Xfer cfg in=%ux%u out=%llux%llu rot=%d fH=%d fV=%d crop=%d pass=%d",
                                     sw0, sh0,
                                     (unsigned long long)ow0,
                                     (unsigned long long)oh0,
                                     rot0,
                                     vcam_read_ivar_bool(o, "_flipHorizontal", false) ? 1 : 0,
                                     vcam_read_ivar_bool(o, "_flipVertical", false) ? 1 : 0,
                                     crop0,
                                     vcam_read_ivar_bool(o, "_passesBuffersThroughWhenPossible", false) ? 1 : 0);
                        }
                    }
                    if (sb && outObj &&
                        xring_cam_should_landscape_bypass_xfer(sw0, sh0, ow0, oh0, rot0, crop0)) {
                        SEL emitSel = sel_registerName("emitSampleBuffer:");
                        if ([outObj respondsToSelector:emitSel]) {
                            ((void (*)(id, SEL, CMSampleBufferRef))objc_msgSend)(outObj, emitSel, (CMSampleBufferRef)sb);
                            static uint32_t sBypassCnt = 0u;
                            uint32_t bn = __atomic_add_fetch(&sBypassCnt, 1u, __ATOMIC_RELAXED);
                            if (bn <= 4u || bn == 30u || (bn % 300u) == 0u) {
                                vcam_log("Xfer LANDSCAPE-BYPASS #%u %ux%u (skip rot=%d->%llux%llu)",
                                         bn, sw0, sh0, rot0,
                                         (unsigned long long)ow0, (unsigned long long)oh0);
                            }
                            return;
                        }
                    }
                    orig(o, rs, sb, inp);
                    if (hasNum && sb) {
                        uint32_t after = ((uint32_t (*)(id, SEL))objc_msgSend)(outObj, numSel);
                        if (after == before) {
                            (void)vcam_bw_xfer_sw_fallback(o, outObj, (CMSampleBufferRef)sb);
                        }
                    }
                }));
                hkPipe++;
            }
        }
        hkPipe += hookNodeErr("BWPixelTransferNode", "Xfer", 0u);
        hkPipe += hookNodeRender("BWImageQueueSinkNode", "ImgQ", 1u, true);
        hkPipe += hookNodeErr("BWImageQueueSinkNode", "ImgQ", 1u);
        hkPipe += hookNodeRender("BWPreviewSinkNode", "PrevQ", 2u, true);
        hkPipe += hookNodeErr("BWPreviewSinkNode", "PrevQ", 2u);
        hkPipe += hookNodeErr("BWNode", "BWNode", 6u);
        hkStill += hookNodeRender("BWStillImageCoordinatorNode", "StillCoord", 3u, false);
        hkStill += hookNodeErr("BWStillImageCoordinatorNode", "StillCoord", 3u);
        hkStill += hookNodeRender("BWPhotoEncoderNode", "PhotoEnc", 4u, false);
        hkStill += hookNodeErr("BWPhotoEncoderNode", "PhotoEnc", 4u);
        hkStill += hookNodeRender("BWStillImageSampleBufferSinkNode", "StillSink", 5u, false);
        hkStill += hookNodeErr("BWStillImageSampleBufferSinkNode", "StillSink", 5u);

        /* 9b. Wave 3.50b Orientation Telemetry (100% read-only!):
         *     - BWImageQueueSinkNode::setTransform: pass-through (Wave 3.50a proved it gets rot=0)
         *     - BWPhotoEncoderController::_desiredOrientationForOrientation:encodingScheme: pass-through
         *       (Wave 3.50a proved mutating 6->1 caused BWStillImageSampleBufferSinkNode code=-16990)
         *     - BWDeviceOrientationMonitor::rotationDegreesFromOrientation:... read-only telemetry */
        Class iqCls = objc_getClass("BWImageQueueSinkNode");
        if (iqCls) {
            Class iqSc = class_getSuperclass(iqCls);
            SEL iqDsf = sel_registerName("didSelectFormat:forInput:");
            Method miqDsf = class_getInstanceMethod(iqCls, iqDsf);
            if (miqDsf && method_getNumberOfArguments(miqDsf) == 4 &&
                !(iqSc && miqDsf == class_getInstanceMethod(iqSc, iqDsf)) &&
                method_getTypeEncoding(miqDsf)[0] == 'v') {
                typedef void (*fn_iqd)(id, SEL, void *, void *);
                fn_iqd orig = (fn_iqd)method_getImplementation(miqDsf);
                method_setImplementation(miqDsf, imp_implementationWithBlock(^(id o, void *fmt, void *inp) {
                    orig(o, iqDsf, fmt, inp);
                    static unsigned sIqFmtLogs = 0u;
                    if (__atomic_fetch_add(&sIqFmtLogs, 1u, __ATOMIC_RELAXED) < 12u) {
                        uint32_t iqw = (uint32_t)vcam_read_ivar_i32(o, "_imageQueueWidth", 0);
                        uint32_t iqh = (uint32_t)vcam_read_ivar_i32(o, "_imageQueueHeight", 0);
                        vcam_log("ORIENT ImgQ didSelectFmt iq=%ux%u", iqw, iqh);
                    }
                }));
                hkOrient++;
            }
            SEL tfSel = sel_registerName("setTransform:");
            Method mtf = class_getInstanceMethod(iqCls, tfSel);
            if (mtf && method_getNumberOfArguments(mtf) == 3) {
                typedef void (*fn_stf)(id, SEL, VCamVideoTransform);
                fn_stf orig = (fn_stf)method_getImplementation(mtf);
                method_setImplementation(mtf, imp_implementationWithBlock(^(id o, VCamVideoTransform t) {
                    static unsigned sTfLogs = 0u;
                    if (__atomic_fetch_add(&sTfLogs, 1u, __ATOMIC_RELAXED) < 12u) {
                        vcam_log("ORIENT ImgQ setTransform mir=%u rot=%d dim=%dx%d",
                                 (unsigned)t.mirrored, t.rotationDegrees, t.width, t.height);
                    }
                    orig(o, tfSel, t);
                }));
                hkOrient++;
            }
        }
        Class pecCls = objc_getClass("BWPhotoEncoderController");
        if (pecCls) {
            SEL doSel = sel_registerName("_desiredOrientationForOrientation:encodingScheme:");
            Method mdo = class_getInstanceMethod(pecCls, doSel);
            if (mdo && method_getNumberOfArguments(mdo) == 4) {
                const char *enc = method_getTypeEncoding(mdo);
                if (enc && (enc[0] == 'i' || enc[0] == 'I')) {
                    typedef int (*fn_do)(id, SEL, int, int);
                    fn_do orig = (fn_do)method_getImplementation(mdo);
                    method_setImplementation(mdo, imp_implementationWithBlock(^int(id o, int orient, int scheme) {
                        int origOut = orig(o, doSel, orient, scheme);
                        static unsigned sPeLogs = 0u;
                        if (__atomic_fetch_add(&sPeLogs, 1u, __ATOMIC_RELAXED) < 12u) {
                            vcam_log("ORIENT PhotoEnc exif in=%d out=%d sch=%d",
                                     orient, origOut, scheme);
                        }
                        return origOut;
                    }));
                    hkOrient++;
                }
            }
        }
        Class domCls = objc_getClass("BWDeviceOrientationMonitor");
        if (domCls) {
            SEL rdSel = sel_registerName("rotationDegreesFromOrientation:portType:isMirrored:clientExpectsCameraMountedInLandscapeOrientation:");
            Method mrd = class_getInstanceMethod(domCls, rdSel);
            if (mrd && method_getNumberOfArguments(mrd) == 6) {
                const char *enc = method_getTypeEncoding(mrd);
                if (enc && (enc[0] == 'i' || enc[0] == 'I')) {
                    typedef int (*fn_rd)(id, SEL, int, void *, BOOL, BOOL);
                    fn_rd orig = (fn_rd)method_getImplementation(mrd);
                    method_setImplementation(mrd, imp_implementationWithBlock(^int(id o, int ori, void *pt, BOOL mir, BOOL cl) {
                        int deg = orig(o, rdSel, ori, pt, mir, cl);
                        static unsigned sRdLogs = 0u;
                        if (__atomic_fetch_add(&sRdLogs, 1u, __ATOMIC_RELAXED) < 8u) {
                            id pObj = (__bridge id)pt;
                            NSString *ps = [pObj isKindOfClass:NSString.class] ? (NSString *)pObj : @"?";
                            vcam_log("ORIENT DOM ori=%d pt=%s mir=%d cl=%d -> %d", ori, ps.UTF8String ?: "?", (int)mir, (int)cl, deg);
                        }
                        return deg;
                    }));
                    hkOrient++;
                }
            }
        }

        Class bwVidStrm = objc_getClass("BWFigVideoCaptureStream");
        if (bwVidStrm) {
            SEL dscSel = sel_registerName("sourceNodeShouldDiscardStillImageSampleBuffer:sensorRawOutput:");
            Method mdsc = class_getInstanceMethod(bwVidStrm, dscSel);
            if (mdsc && method_getNumberOfArguments(mdsc) == 4) {
                const char *enc = method_getTypeEncoding(mdsc);
                if (enc && (enc[0] == 'B' || enc[0] == 'c')) {
                    typedef BOOL (*fn_dsc)(id, SEL, void *, BOOL);
                    fn_dsc orig = (fn_dsc)method_getImplementation(mdsc);
                    method_setImplementation(mdsc, imp_implementationWithBlock(^BOOL(id o, void *sb, BOOL isRaw) {
                        BOOL disc = orig(o, dscSel, sb, isRaw);
                        static unsigned sDscLogs = 0u;
                        if (__atomic_fetch_add(&sDscLogs, 1u, __ATOMIC_RELAXED) < 8u) {
                            vcam_log("STILL stream shouldDiscard=%d raw=%d sb=%d", (int)disc, (int)isRaw, sb ? 1 : 0);
                        }
                        return disc;
                    }));
                    hkStill++;
                }
            }
        }

        Class sicCls = objc_getClass("BWStillImageCoordinatorNode");
        if (sicCls) {
            int (^hookStillInt1)(const char *, const char *, bool) = ^int(const char *selName, const char *tag, bool captureSid) {
                SEL s = sel_registerName(selName);
                Method m = class_getInstanceMethod(sicCls, s);
                if (!m || method_getNumberOfArguments(m) != 3) return 0;
                const char *enc = method_getTypeEncoding(m);
                if (!enc) return 0;
                if (enc[0] == 'i' || enc[0] == 'I') {
                    typedef int (*fn_s1)(id, SEL, void *);
                    fn_s1 orig = (fn_s1)method_getImplementation(m);
                    method_setImplementation(m, imp_implementationWithBlock(^int(id o, void *arg) {
                        int64_t sid = 0;
                        if (captureSid && arg) {
                            id sObj = (__bridge id)arg;
                            SEL sidSel = sel_registerName("settingsID");
                            if ([sObj respondsToSelector:sidSel]) {
                                sid = ((int64_t (*)(id, SEL))objc_msgSend)(sObj, sidSel);
                                if (sid > 0) __atomic_store_n(&gLastStillSettingsID, sid, __ATOMIC_RELEASE);
                            }
                            SEL ctSel = sel_registerName("stillImageCaptureType");
                            if ([sObj respondsToSelector:ctSel]) {
                                int32_t ct = ((int32_t (*)(id, SEL))objc_msgSend)(sObj, ctSel);
                                if (ct > 0) __atomic_store_n(&gLastStillCaptureType, ct, __ATOMIC_RELEASE);
                            }
                            vcam_still_unrotate_settings(sObj, sid);
                        }
                        int rc = orig(o, s, arg);
                        static unsigned sCnt = 0u;
                        if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 16u) {
                            vcam_log("STILL coord %s sid=%lld -> %d", tag, (long long)sid, rc);
                        }
                        return rc;
                    }));
                    return 1;
                } else if (enc[0] == 'v') {
                    typedef void (*fn_v1)(id, SEL, void *);
                    fn_v1 orig = (fn_v1)method_getImplementation(m);
                    method_setImplementation(m, imp_implementationWithBlock(^(id o, void *arg) {
                        orig(o, s, arg);
                        static unsigned sCnt = 0u;
                        if (__atomic_fetch_add(&sCnt, 1u, __ATOMIC_RELAXED) < 16u) {
                            vcam_log("STILL coord %s", tag);
                        }
                    }));
                    return 1;
                }
                return 0;
            };
            hkStill += hookStillInt1("captureStillImageNowWithSettings:", "captureNow", true);
            hkStill += hookStillInt1("initiateStillImageCaptureNowWithSettings:", "initCaptureNow", true);
            hkStill += hookStillInt1("beginStillImageMomentCaptureWithSettings:", "beginMoment", true);
            hkStill += hookStillInt1("commitStillImageMomentCaptureWithSettings:", "commitMoment", false);
            hkStill += hookStillInt1("captureStreamDidCompleteStillImageCapture:", "didComplete", false);
            SEL ceSel = sel_registerName("captureStream:stillImageCaptureError:");
            Method mce = class_getInstanceMethod(sicCls, ceSel);
            if (mce && method_getNumberOfArguments(mce) == 4) {
                char a3[16] = {0};
                method_getArgumentType(mce, 3, a3, sizeof(a3));
                if (a3[0] == 'i' || a3[0] == 'I') {
                    typedef void (*fn_ce)(id, SEL, void *, int);
                    fn_ce orig = (fn_ce)method_getImplementation(mce);
                    method_setImplementation(mce, imp_implementationWithBlock(^(id o, void *strm, int err) {
                        vcam_log("STILL coord captureError=%d", err);
                        orig(o, ceSel, strm, err);
                    }));
                    hkStill++;
                }
            }
            SEL cpSel = sel_registerName("clientReceivedPayloadForSettings:status:clientIsMidStillImageGraph:");
            Method mcp = class_getInstanceMethod(sicCls, cpSel);
            if (mcp && method_getNumberOfArguments(mcp) == 5) {
                char a3[16] = {0};
                method_getArgumentType(mcp, 3, a3, sizeof(a3));
                if (a3[0] == 'i' || a3[0] == 'I') {
                    typedef void (*fn_cp)(id, SEL, void *, int, BOOL);
                    fn_cp orig = (fn_cp)method_getImplementation(mcp);
                    method_setImplementation(mcp, imp_implementationWithBlock(^(id o, void *setObj, int stCode, BOOL mid) {
                        static unsigned sCpLogs = 0u;
                        if (__atomic_fetch_add(&sCpLogs, 1u, __ATOMIC_RELAXED) < 12u) {
                            vcam_log("STILL coord clientPayload status=%d mid=%d", stCode, (int)mid);
                        }
                        orig(o, cpSel, setObj, stCode, mid);
                    }));
                    hkStill++;
                }
            }
        }

        vcam_log("Path B1 J820 hooks v12 (M2M=%d pw=%d pipe=%d ori=%d dCP=%d sCP=%d vnd=%d msc=%d gSt=%d ssm=%d casm=%d disc=%d stl=%d)",
                 m2m ? 1 : 0, hkPrewarm, hkPipe, hkOrient,
                 hkDevCP, hkStrmCP, hkVend, hkMsc, hkGrSt, hkSsm, hkCasm, hkDisc, hkStill);
        (void)hkCopySt;
    });
}

/* Read-only startup audit of MobileGestalt HWModelDescriptionForCamera, kern.hv_vmm_present & volatile.CaptureSourceInfo */
static void vcam_log_discovery_env_once(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        int hvVmm = -1;
        size_t hvLen = sizeof(hvVmm);
        if (sysctlbyname("kern.hv_vmm_present", &hvVmm, &hvLen, NULL, 0) != 0) {
            hvVmm = -2;
        }
        NSString *mgModel = @"(dlopen-fail)";
        void *mg = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY | RTLD_LOCAL);
        if (mg) {
            typedef CFTypeRef (*fn_mg)(CFStringRef);
            fn_mg pMG = (fn_mg)dlsym(mg, "MGCopyAnswer");
            if (pMG) {
                CFTypeRef ans = pMG(CFSTR("HWModelDescriptionForCamera"));
                if (ans && CFGetTypeID(ans) == CFStringGetTypeID()) {
                    mgModel = [(__bridge NSString *)ans copy];
                } else {
                    mgModel = ans ? @"(non-str)" : @"(null)";
                }
                if (ans) CFRelease(ans);
            } else {
                mgModel = @"(no-sym)";
            }
        }
        CFTypeRef csi = CFPreferencesCopyValue(CFSTR("CaptureSourceInfo"),
                                               CFSTR("com.apple.cameracapture.volatile"),
                                               kCFPreferencesCurrentUser,
                                               kCFPreferencesAnyHost);
        int csiCount = -1;
        if (csi) {
            if (CFGetTypeID(csi) == CFDictionaryGetTypeID()) {
                csiCount = (int)CFDictionaryGetCount((CFDictionaryRef)csi);
            } else if (CFGetTypeID(csi) == CFArrayGetTypeID()) {
                csiCount = (int)CFArrayGetCount((CFArrayRef)csi);
            } else {
                csiCount = 0;
            }
            CFRelease(csi);
        }
        vcam_log("env: MG(HWModelDescriptionForCamera)=%s hv_vmm_present=%d volatile.CaptureSourceInfo=%d",
                 mgModel.UTF8String ?: "?", hvVmm, csiCount);
    });
}

/* ============================================================================
 * Public Exported Entry Point (ONLY visible symbol in ISP.mediacapture)
 * ============================================================================ */
__attribute__((visibility("default")))
OSStatus ISPCaptureDeviceCreate(CFAllocatorRef allocator, CFDictionaryRef options, CFTypeRef *deviceOut)
{
    (void)options;
    if (!deviceOut) return kVCamErrParam;
    *deviceOut = NULL;
    if (!vcam_resolve_symbols()) return kVCamErrNotSupported;
    vcam_install_path_b1_hooks();

    @autoreleasepool {
        VCamBaseObjectRef dev = NULL;
        OSStatus err = gCMDerivedObjectCreate(allocator, &kViolinDeviceVTable, gDeviceClassID(), &dev);
        if (err != noErr || !dev) {
            vcam_log("ISPCaptureDeviceCreate CMDerivedObjectCreate failed err=%d", (int)err);
            return err ? err : kVCamErrParam;
        }
        VCamDeviceStorage *st = (VCamDeviceStorage *)gCMBaseObjectGetDerivedStorage(dev);
        memset(st, 0, sizeof(*st));
        st->lock = OS_UNFAIR_LOCK_INIT;
        st->supportedProps = CFBridgingRetain(vcam_device_supported_properties());

        /* Exact J820 2-stream layout: Rear (PortTypeBack 0x0405 S5KJN1) + Front (PortTypeFrontSuperWide 0x0814 OV32D) */
        VCamBaseObjectRef back = NULL, front = NULL;
        err = vcam_create_stream(allocator, false, &back);
        if (err == noErr) err = vcam_create_stream(allocator, true, &front);
        if (err != noErr || !back || !front) {
            if (back) CFRelease(back);
            if (front) CFRelease(front);
            CFRelease(dev);
            return err ? err : kVCamErrParam;
        }
        const void *streams[2] = { back, front };
        st->streamArray = CFArrayCreate(allocator, streams, 2, &kCFTypeArrayCallBacks);
        CFRelease(back);
        CFRelease(front);

        *deviceOut = dev;
        vcam_log("ISPCaptureDeviceCreate OK v12 dev=%p streams=2 (J820 Back=0x0405/S5KJN1, FrontSuperWide=0x0814/OV32D)", dev);
        vcam_log_discovery_env_once();
        /* Eagerly connect AppleCameraUserClient + map XRC3 (fail-closed: NO StartStream!)
         * so diag.cam.s3 immediately confirms IPC reachability and COM4 trace bridge is live. */
        vcam_hw_probe_open_once();
        return noErr;
    }
}
