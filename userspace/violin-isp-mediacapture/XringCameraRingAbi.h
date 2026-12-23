// SPDX-License-Identifier: BSD-2-Clause-Patent
/*
 * XringCameraRingAbi.h — Shared EL1 (XringCamera / AppleCameraUserClient) <-> EL0
 * (/System/Library/MediaCapture/ISP.mediacapture) ABI for Xiaomi Pad 7S Pro (violin / O81A / XRING O1).
 *
 * Pure freestanding C11/C++20 header (zero libc, zero ObjC, zero FP/SIMD):
 *   - Exact IOKit service/user-client names matching 24A446 cameracaptured stock entitlements:
 *       IOService       : "AppleCamera"
 *       IOUserClient    : "AppleCameraUserClient" (whitelisted in stock cameracaptured!)
 *   - 4-slot shared NV12 ring ('XRC3') backed by <40-bit PA CBM/ISP DRAM pages
 *   - Odd/even per-slot seqlock + release/acquire write_seq for tear-free frame delivery
 *   - STRICTLY FAIL-CLOSED / ZERO FAKE CAMERA: write_seq == 0 returns XRING_CAM_READ_ERR_NO_FRAME
 *     and never mutates destination pixel buffers.
 */
#ifndef XRING_CAMERA_RING_ABI_H
#define XRING_CAMERA_RING_ABI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#if !defined(KERNEL) && !defined(XRING_CAM_FREESTANDING) && !defined(WAVE352_FREESTANDING_TEST)
#include <string.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

/* Exact 24A446 CMCapture!ProbeCameraDriverService & cameracaptured stock entitlement contract */
#define XRING_CAM_IOKIT_SERVICE_NAME     "AppleCamera"
#define XRING_CAM_IOKIT_USERCLIENT_NAME  "AppleCameraUserClient"
#define XRING_CAM_MEDIACAPTURE_PATH      "/System/Library/MediaCapture/ISP.mediacapture"

/* AppleCameraUserClient externalMethod selectors */
enum {
    /* in[4] = {sensor_id, req_w, req_h, req_fps}
     * out[6] = {actual_w, actual_h, y_stride, uv_stride, uv_offset, ring_slots} */
    XRING_CAM_SEL_START_STREAM = 0u,
    /* in[0], out[0] */
    XRING_CAM_SEL_STOP_STREAM  = 1u,
    /* in[0], out[5] = {state, frames_done, frames_dropped, active_sensor, last_err} */
    XRING_CAM_SEL_GET_STATUS   = 2u,
    /* in[2] = {last_seen_seq, timeout_ms}
     * out[5] = {new_seq, slot_idx, width, height, timestamp_ns} */
    XRING_CAM_SEL_WAIT_FRAME   = 3u,
};

/* Violin O81A physical sensors mapped to J820 DefaultSensorIDs */
enum {
    XRING_CAM_SENSOR_REAR_S5KJN1  = 0u, /* J820 PortTypeBack           DefaultSensorID 0x0405 */
    XRING_CAM_SENSOR_FRONT_OV32D  = 1u, /* J820 PortTypeFrontSuperWide DefaultSensorID 0x0814 */
    XRING_CAM_SENSOR_COUNT        = 2u,
};

#define XRING_CAM_J820_SENSOR_ID_BACK   0x0405u
#define XRING_CAM_J820_SENSOR_ID_FRONT  0x0814u

/* Shared NV12 ring constants ('XRC3') */
#define XRING_CAM_RING_MAGIC            0x58524333u /* 'XRC3' */
#define XRING_CAM_RING_VERSION          1u
#define XRING_CAM_RING_MAX_SLOTS        4u
#define XRING_CAM_RING_HEADER_BYTES     16384u      /* 16 KiB Apple/ARM64 page */
#define XRING_CAM_MIN_DIM               64u
#define XRING_CAM_MAX_DIM               8192u
#define XRING_CAM_WAIT_MAX_TIMEOUT_MS   500u

/* CoreVideo FourCC pixel formats */
enum {
    XRING_CAM_PIXFMT_420F = 0x34323066u, /* '420f' NV12 8-bit biplanar full range */
    XRING_CAM_PIXFMT_420V = 0x34323076u, /* '420v' NV12 8-bit biplanar video range */
    XRING_CAM_PIXFMT_X420 = 0x78343230u, /* 'x420' 10-bit 4:2:0 biplanar video range */
    XRING_CAM_PIXFMT_XF20 = 0x78663230u, /* 'xf20' 10-bit 4:2:0 biplanar full range */
    XRING_CAM_PIXFMT_X422 = 0x78343232u, /* 'x422' 10-bit 4:2:2 biplanar video range */
    XRING_CAM_PIXFMT_XV0  = 0x7c787630u, /* '|xv0' Apple compressed 10-bit -> remap to x420 */
    XRING_CAM_PIXFMT_L008 = 0x4c303038u, /* 'L008' 8-bit monochrome */
    XRING_CAM_PIXFMT_BGRA = 0x42475241u, /* 'BGRA' 32-bit BGRA */
    XRING_CAM_PIXFMT_BXC8 = 0x62786338u, /* 'bxc8' 10-bit companded-in-8 sensel */
    XRING_CAM_PIXFMT_BGG4 = 0x62676734u,
    XRING_CAM_PIXFMT_RGG4 = 0x72676734u,
    XRING_CAM_PIXFMT_GRB4 = 0x67726234u,
    XRING_CAM_PIXFMT_GBR4 = 0x67627234u,
    XRING_CAM_PIXFMT_BP10 = 0x62703130u,
    XRING_CAM_PIXFMT_BP12 = 0x62703132u,
    XRING_CAM_PIXFMT_BP14 = 0x62703134u,
    XRING_CAM_PIXFMT_RGGB = 0x72676762u,
};

/* Consumer read status codes */
enum {
    XRING_CAM_READ_OK           = 0,
    XRING_CAM_READ_ERR_INVALID  = -1,
    XRING_CAM_READ_ERR_NO_FRAME = -2, /* fail-closed: write_seq == 0 (no real HW frame yet) */
    XRING_CAM_READ_ERR_TORN     = -3, /* seqlock detected concurrent writer overwrite */
    XRING_CAM_READ_ERR_FMT      = -4, /* unsupported destination pixel format / stride */
};

typedef struct __attribute__((aligned(64))) {
    uint32_t magic;                             /* XRING_CAM_RING_MAGIC ('XRC3') */
    uint32_t version;                           /* XRING_CAM_RING_VERSION (1) */
    uint32_t slot_count;                        /* 1..4 */
    uint32_t slot_stride_b;                     /* 16 KiB-aligned bytes per slot */
    uint32_t active_sensor;                     /* XRING_CAM_SENSOR_* */
    uint32_t pixel_format;                      /* XRING_CAM_PIXFMT_420F or 420V */
    uint32_t width;                             /* actual HW ISP NV12 width (even) */
    uint32_t height;                            /* actual HW ISP NV12 height (even) */
    uint32_t y_stride;                          /* >= width (64B aligned) */
    uint32_t uv_offset;                         /* >= y_stride * height */
    uint32_t uv_stride;                         /* >= width (64B aligned) */
    uint32_t flags;                             /* bit0: streaming active */
    uint64_t write_seq;                         /* atomic release/acquire: 0 = no HW frame yet */
    uint64_t latest_ts_ns;                      /* mach_absolute_time() -> ns at ISP_NOTIFY_REQUEST_DONE */
    uint32_t slot_seq[XRING_CAM_RING_MAX_SLOTS];/* odd = writer active, even = committed */
    uint32_t crc32_last;                        /* optional debug CRC32 of last frame */
    uint32_t reserved[3];
} XringCamSharedRingHeader;

_Static_assert(sizeof(XringCamSharedRingHeader) <= XRING_CAM_RING_HEADER_BYTES,
               "XringCamSharedRingHeader must fit within one 16 KiB page");
_Static_assert(sizeof(XringCamSharedRingHeader) == 128u,
               "XringCamSharedRingHeader ABI size must stay 128B (applecam@1.2/camera@2.44 parity)");
_Static_assert(offsetof(XringCamSharedRingHeader, write_seq) == 48u,
               "XringCamSharedRingHeader::write_seq ABI offset must stay 48");
_Static_assert(offsetof(XringCamSharedRingHeader, slot_seq) == 64u,
               "XringCamSharedRingHeader::slot_seq ABI offset must stay 64");

static inline bool xring_cam_is_10bit_biplanar(uint32_t pixfmt)
{
    return (pixfmt == XRING_CAM_PIXFMT_X420 ||
            pixfmt == XRING_CAM_PIXFMT_XF20 ||
            pixfmt == XRING_CAM_PIXFMT_X422);
}

static inline uint32_t xring_cam_align_up_u32(uint32_t v, uint32_t align)
{
    if (align == 0u) return v;
    uint32_t rem = v % align;
    return (rem == 0u) ? v : (v + (align - rem));
}

static inline uint8_t xring_cam_full_to_video_y(uint8_t y)
{
    uint32_t t = (uint32_t)y * 219u + 127u;
    return (uint8_t)(16u + ((t + 1u + (t >> 8)) >> 8));
}

static inline uint8_t xring_cam_full_to_video_c(uint8_t c)
{
    uint32_t t = (uint32_t)c * 224u + 127u;
    return (uint8_t)(16u + ((t + 1u + (t >> 8)) >> 8));
}

static inline uint32_t xring_cam_yuv_to_bgra(uint8_t y, uint8_t cb, uint8_t cr)
{
    int32_t yy = (int32_t)y;
    int32_t u = (int32_t)cb - 128;
    int32_t v = (int32_t)cr - 128;
    int32_t r = yy + ((359 * v + 128) >> 8);
    int32_t g = yy - ((88 * u + 183 * v + 128) >> 8);
    int32_t b = yy + ((454 * u + 128) >> 8);
    if (r < 0) r = 0; else if (r > 255) r = 255;
    if (g < 0) g = 0; else if (g > 255) g = 255;
    if (b < 0) b = 0; else if (b > 255) b = 255;
    return 0xFF000000u | ((uint32_t)r << 16) | ((uint32_t)g << 8) | (uint32_t)b;
}

typedef uint64_t __attribute__((aligned(1))) xring_cam_u64_ua_t;

static inline void xring_cam_memcpy_bytes(uint8_t *dst, const uint8_t *src, size_t n)
{
#if !defined(KERNEL) && !defined(XRING_CAM_FREESTANDING) && !defined(WAVE352_FREESTANDING_TEST)
    if (n != 0u) {
        memcpy(dst, src, n);
    }
#else
    /* Fast 64-bit word copy (4x unrolled = 32B/iter): freestanding-safe, 0 FP/SIMD, 0 libc undefs */
    size_t i = 0u;
    while (i + 32u <= n) {
        ((xring_cam_u64_ua_t *)(dst + i))[0] = ((const xring_cam_u64_ua_t *)(src + i))[0];
        ((xring_cam_u64_ua_t *)(dst + i))[1] = ((const xring_cam_u64_ua_t *)(src + i))[1];
        ((xring_cam_u64_ua_t *)(dst + i))[2] = ((const xring_cam_u64_ua_t *)(src + i))[2];
        ((xring_cam_u64_ua_t *)(dst + i))[3] = ((const xring_cam_u64_ua_t *)(src + i))[3];
        i += 32u;
    }
    while (i + 8u <= n) {
        *(xring_cam_u64_ua_t *)(dst + i) = *(const xring_cam_u64_ua_t *)(src + i);
        i += 8u;
    }
    while (i < n) {
        dst[i] = src[i];
        ++i;
    }
#endif
}

/* Wave 3.54 (v12): Return true ONLY when hardware ISP PE output (sw x sh) matches or slightly
 * pads the target dimension (<= 64 px per axis) so Rear 4080x3072 -> 4032x3024 (dx=48, dy=48)
 * keeps ultra-fast 1:1 row memcpy while Front 3264x2448 -> 2936x2204 (dx=328, dy=244) uses the
 * full-FOV scaler (eliminates the 11% Front center-crop!). */
static inline bool xring_cam_can_1to1_center_crop(uint32_t sw, uint32_t sh,
                                                  uint32_t dst_w, uint32_t dst_h)
{
    if (sw < dst_w || sh < dst_h) return false;
    if ((dst_w & 1u) != 0u || (dst_h & 1u) != 0u) return false;
    return ((sw - dst_w) <= 64u) && ((sh - dst_h) <= 64u);
}

static inline void xring_cam_store_u16_le(uint8_t *dst, uint16_t v)
{
    dst[0] = (uint8_t)(v & 0xFFu);
    dst[1] = (uint8_t)((v >> 8) & 0xFFu);
}

static inline void xring_cam_store_u32_le(uint8_t *dst, uint32_t v)
{
    dst[0] = (uint8_t)(v & 0xFFu);
    dst[1] = (uint8_t)((v >> 8) & 0xFFu);
    dst[2] = (uint8_t)((v >> 16) & 0xFFu);
    dst[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static inline bool xring_cam_ring_header_valid(const XringCamSharedRingHeader *hdr, size_t mapped_bytes)
{
    if (!hdr || mapped_bytes < (size_t)XRING_CAM_RING_HEADER_BYTES) return false;
    if (hdr->magic != XRING_CAM_RING_MAGIC) return false;
    if (hdr->version != XRING_CAM_RING_VERSION) return false;
    if (hdr->slot_count == 0u || hdr->slot_count > XRING_CAM_RING_MAX_SLOTS) return false;
    if (hdr->active_sensor >= XRING_CAM_SENSOR_COUNT) return false;
    if (hdr->pixel_format != XRING_CAM_PIXFMT_420F && hdr->pixel_format != XRING_CAM_PIXFMT_420V) return false;
    if (hdr->width < XRING_CAM_MIN_DIM || hdr->width > XRING_CAM_MAX_DIM || (hdr->width & 1u) != 0u) return false;
    if (hdr->height < XRING_CAM_MIN_DIM || hdr->height > XRING_CAM_MAX_DIM || (hdr->height & 1u) != 0u) return false;
    if (hdr->y_stride < hdr->width || hdr->uv_stride < hdr->width) return false;
    if (hdr->slot_stride_b < XRING_CAM_RING_HEADER_BYTES || (hdr->slot_stride_b & 0x3FFFu) != 0u) return false;

    uint64_t y_bytes = (uint64_t)hdr->y_stride * (uint64_t)hdr->height;
    uint64_t uv_bytes = (uint64_t)hdr->uv_stride * (uint64_t)(hdr->height / 2u);
    if ((uint64_t)hdr->uv_offset < y_bytes) return false;
    if ((uint64_t)hdr->uv_offset + uv_bytes > (uint64_t)hdr->slot_stride_b) return false;

    uint64_t total_need = (uint64_t)XRING_CAM_RING_HEADER_BYTES +
                          (uint64_t)hdr->slot_count * (uint64_t)hdr->slot_stride_b;
    if (total_need > (uint64_t)mapped_bytes) return false;
    return true;
}

static inline size_t xring_cam_ring_slot_offset(const XringCamSharedRingHeader *hdr, uint32_t slot_idx)
{
    return (size_t)XRING_CAM_RING_HEADER_BYTES + (size_t)slot_idx * (size_t)hdr->slot_stride_b;
}

static inline bool xring_cam_ring_init_header(XringCamSharedRingHeader *hdr,
                                              size_t mapped_bytes,
                                              uint32_t sensor_id,
                                              uint32_t width,
                                              uint32_t height,
                                              uint32_t slot_count)
{
    if (!hdr || mapped_bytes < (size_t)XRING_CAM_RING_HEADER_BYTES) return false;
    if (sensor_id >= XRING_CAM_SENSOR_COUNT) return false;
    if (slot_count == 0u || slot_count > XRING_CAM_RING_MAX_SLOTS) return false;
    if (width < XRING_CAM_MIN_DIM || width > XRING_CAM_MAX_DIM || (width & 1u) != 0u) return false;
    if (height < XRING_CAM_MIN_DIM || height > XRING_CAM_MAX_DIM || (height & 1u) != 0u) return false;

    uint32_t y_stride = xring_cam_align_up_u32(width, 64u);
    uint32_t uv_stride = xring_cam_align_up_u32(width, 64u);
    uint32_t uv_offset = xring_cam_align_up_u32(y_stride * height, 4096u);
    uint32_t slot_raw = uv_offset + uv_stride * (height / 2u);
    uint32_t slot_stride = xring_cam_align_up_u32(slot_raw, XRING_CAM_RING_HEADER_BYTES);

    uint64_t total_need = (uint64_t)XRING_CAM_RING_HEADER_BYTES +
                          (uint64_t)slot_count * (uint64_t)slot_stride;
    if (total_need > (uint64_t)mapped_bytes) return false;

    uint8_t *raw = (uint8_t *)hdr;
    for (size_t i = 0u; i < sizeof(*hdr); ++i) raw[i] = 0u;

    hdr->magic = XRING_CAM_RING_MAGIC;
    hdr->version = XRING_CAM_RING_VERSION;
    hdr->slot_count = slot_count;
    hdr->slot_stride_b = slot_stride;
    hdr->active_sensor = sensor_id;
    hdr->pixel_format = XRING_CAM_PIXFMT_420F;
    hdr->width = width;
    hdr->height = height;
    hdr->y_stride = y_stride;
    hdr->uv_offset = uv_offset;
    hdr->uv_stride = uv_stride;
    hdr->flags = 1u;
    __atomic_store_n(&hdr->write_seq, 0ULL, __ATOMIC_RELEASE);
    __atomic_store_n(&hdr->latest_ts_ns, 0ULL, __ATOMIC_RELEASE);
    return xring_cam_ring_header_valid(hdr, mapped_bytes);
}

/*
 * Producer helper (EL1 kernel on ISP_NOTIFY_REQUEST_DONE or Host TDD mock):
 * Writes one NV12 frame into slot = (next_seq - 1) % slot_count bracketed by an odd/even
 * seqlock on slot_seq[slot], then advances write_seq with release semantics.
 */
static inline int xring_cam_ring_publish_frame(XringCamSharedRingHeader *hdr,
                                               uint8_t *ring_base,
                                               size_t mapped_bytes,
                                               const uint8_t *y_src,
                                               size_t y_src_stride,
                                               const uint8_t *uv_src,
                                               size_t uv_src_stride,
                                               uint64_t ts_ns,
                                               uint32_t crc32)
{
    if (!hdr || !ring_base || !y_src || !uv_src) return XRING_CAM_READ_ERR_INVALID;
    if (!xring_cam_ring_header_valid(hdr, mapped_bytes)) return XRING_CAM_READ_ERR_INVALID;
    if (y_src_stride < (size_t)hdr->width || uv_src_stride < (size_t)hdr->width) return XRING_CAM_READ_ERR_INVALID;

    uint64_t prev_seq = __atomic_load_n(&hdr->write_seq, __ATOMIC_RELAXED);
    uint64_t next_seq = prev_seq + 1ULL;
    uint32_t slot = (uint32_t)((next_seq - 1ULL) % (uint64_t)hdr->slot_count);
    uint32_t cur_sseq = __atomic_load_n(&hdr->slot_seq[slot], __ATOMIC_RELAXED);
    uint32_t odd_sseq = (cur_sseq & ~1u) + 1u;
    uint32_t even_sseq = odd_sseq + 1u;

    /* Enter write critical section (odd seqlock) */
    __atomic_store_n(&hdr->slot_seq[slot], odd_sseq, __ATOMIC_RELEASE);

    uint8_t *slot_ptr = ring_base + xring_cam_ring_slot_offset(hdr, slot);
    uint8_t *dst_y = slot_ptr;
    uint8_t *dst_uv = slot_ptr + hdr->uv_offset;
    for (uint32_t row = 0u; row < hdr->height; ++row) {
        xring_cam_memcpy_bytes(dst_y + (size_t)row * hdr->y_stride,
                               y_src + (size_t)row * y_src_stride,
                               hdr->width);
    }
    const uint32_t uv_h = hdr->height / 2u;
    for (uint32_t row = 0u; row < uv_h; ++row) {
        xring_cam_memcpy_bytes(dst_uv + (size_t)row * hdr->uv_stride,
                               uv_src + (size_t)row * uv_src_stride,
                               hdr->width);
    }

    /* Commit slot (even seqlock) and publish monotonic write_seq */
    __atomic_store_n(&hdr->slot_seq[slot], even_sseq, __ATOMIC_RELEASE);
    hdr->crc32_last = crc32;
    __atomic_store_n(&hdr->latest_ts_ns, ts_ns, __ATOMIC_RELEASE);
    __atomic_store_n(&hdr->write_seq, next_seq, __ATOMIC_RELEASE);
    return XRING_CAM_READ_OK;
}

/*
 * Fail-closed consumer (EL0 ISP.mediacapture):
 * Reads the latest committed hardware NV12 frame from XRC3 into destination buffer
 * (supports 420f, 420v, x420, xf20, x422, BGRA with center-aspect scaling).
 *
 * STRICT INVARIANT: if write_seq == 0, returns XRING_CAM_READ_ERR_NO_FRAME WITHOUT
 * touching destination memory (ZERO fake/synthetic frames!).
 */
typedef struct {
    uint64_t seq_read;
    uint64_t ts_ns;
    uint32_t src_w;
    uint32_t src_h;
    uint32_t slot_idx;
} XringCamReadInfo;

static inline int xring_cam_ring_read_latest_nv12(const XringCamSharedRingHeader *hdr,
                                                  const uint8_t *ring_base,
                                                  size_t mapped_bytes,
                                                  uint32_t dst_pixfmt,
                                                  uint32_t dst_w,
                                                  uint32_t dst_h,
                                                  uint8_t *dst_plane0,
                                                  size_t dst_stride0,
                                                  uint8_t *dst_plane1,
                                                  size_t dst_stride1,
                                                  XringCamReadInfo *info_out)
{
    if (!hdr || !ring_base || !dst_plane0) return XRING_CAM_READ_ERR_INVALID;
    if (!xring_cam_ring_header_valid(hdr, mapped_bytes)) return XRING_CAM_READ_ERR_INVALID;
    if (dst_w < 16u || dst_h < 16u || dst_w > XRING_CAM_MAX_DIM || dst_h > XRING_CAM_MAX_DIM) {
        return XRING_CAM_READ_ERR_FMT;
    }

    /* STRICT FAIL-CLOSED GATE: zero hardware frames => return NO_FRAME immediately */
    uint64_t seq = __atomic_load_n(&hdr->write_seq, __ATOMIC_ACQUIRE);
    if (seq == 0ULL) {
        return XRING_CAM_READ_ERR_NO_FRAME;
    }

    uint32_t slot = (uint32_t)((seq - 1ULL) % (uint64_t)hdr->slot_count);
    uint32_t sseq_before = __atomic_load_n(&hdr->slot_seq[slot], __ATOMIC_ACQUIRE);
    if ((sseq_before & 1u) != 0u) {
        return XRING_CAM_READ_ERR_TORN;
    }

    const uint32_t sw = hdr->width;
    const uint32_t sh = hdr->height;
    const uint32_t sy_stride = hdr->y_stride;
    const uint32_t suv_stride = hdr->uv_stride;
    const uint8_t *slot_ptr = ring_base + xring_cam_ring_slot_offset(hdr, slot);
    const uint8_t *src_y = slot_ptr;
    const uint8_t *src_uv = slot_ptr + hdr->uv_offset;

    /* Aspect-preserving center crop in chroma-aligned (2x2) units */
    uint32_t crop_w = sw, crop_h = sh;
    if ((uint64_t)sw * (uint64_t)dst_h > (uint64_t)sh * (uint64_t)dst_w) {
        crop_w = (uint32_t)(((uint64_t)sh * (uint64_t)dst_w) / (uint64_t)dst_h) & ~1u;
    } else {
        crop_h = (uint32_t)(((uint64_t)sw * (uint64_t)dst_h) / (uint64_t)dst_w) & ~1u;
    }
    if (crop_w < 2u) crop_w = 2u;
    if (crop_h < 2u) crop_h = 2u;
    const uint32_t crop_x = ((sw - crop_w) / 2u) & ~1u;
    const uint32_t crop_y = ((sh - crop_h) / 2u) & ~1u;

    const bool src_is_full = (hdr->pixel_format == XRING_CAM_PIXFMT_420F);

    if (dst_pixfmt == XRING_CAM_PIXFMT_420F || dst_pixfmt == XRING_CAM_PIXFMT_420V) {
        if (!dst_plane1 || (dst_w & 1u) != 0u || (dst_h & 1u) != 0u ||
            dst_stride0 < (size_t)dst_w || dst_stride1 < (size_t)dst_w) {
            return XRING_CAM_READ_ERR_FMT;
        }
        const bool to_video = (dst_pixfmt == XRING_CAM_PIXFMT_420V) && src_is_full;
        if (!to_video && xring_cam_can_1to1_center_crop(sw, sh, dst_w, dst_h)) {
            /* Zero-blur 1:1 NV12 row copy (exact match or chroma-aligned even center crop) */
            const uint32_t cx = ((sw - dst_w) / 2u) & ~1u;
            const uint32_t cy = ((sh - dst_h) / 2u) & ~1u;
            const uint32_t cy_uv = cy / 2u;
            for (uint32_t r = 0u; r < dst_h; ++r) {
                xring_cam_memcpy_bytes(dst_plane0 + (size_t)r * dst_stride0,
                                       src_y + (size_t)(cy + r) * sy_stride + cx, dst_w);
            }
            for (uint32_t r = 0u; r < dst_h / 2u; ++r) {
                xring_cam_memcpy_bytes(dst_plane1 + (size_t)r * dst_stride1,
                                       src_uv + (size_t)(cy_uv + r) * suv_stride + cx, dst_w);
            }
        } else {
            const uint32_t y_step = (uint32_t)(((uint64_t)crop_h << 16) / dst_h);
            const uint32_t x_step = (uint32_t)(((uint64_t)crop_w << 16) / dst_w);
            uint32_t sy_acc = 0u;
            for (uint32_t oy = 0u; oy < dst_h; ++oy, sy_acc += y_step) {
                uint32_t sy = crop_y + (sy_acc >> 16);
                const uint8_t *srow = src_y + (size_t)sy * sy_stride + crop_x;
                uint8_t *drow = dst_plane0 + (size_t)oy * dst_stride0;
                uint32_t sx_acc = 0u;
                if (!to_video) {
                    for (uint32_t ox = 0u; ox < dst_w; ++ox, sx_acc += x_step) {
                        drow[ox] = srow[sx_acc >> 16];
                    }
                } else {
                    for (uint32_t ox = 0u; ox < dst_w; ++ox, sx_acc += x_step) {
                        drow[ox] = xring_cam_full_to_video_y(srow[sx_acc >> 16]);
                    }
                }
            }
            const uint32_t dst_uv_h = dst_h / 2u;
            const uint32_t dst_uv_pairs = dst_w / 2u;
            const uint32_t crop_uv_y = crop_y / 2u;
            const uint32_t crop_uv_h = crop_h / 2u;
            const uint32_t crop_uv_x = crop_x / 2u;
            const uint32_t crop_uv_pairs = crop_w / 2u;
            const uint32_t uv_y_step = (uint32_t)(((uint64_t)crop_uv_h << 16) / dst_uv_h);
            const uint32_t uv_p_step = (uint32_t)(((uint64_t)crop_uv_pairs << 16) / dst_uv_pairs);
            uint32_t uvy_acc = 0u;
            for (uint32_t oy = 0u; oy < dst_uv_h; ++oy, uvy_acc += uv_y_step) {
                uint32_t sy = crop_uv_y + (uvy_acc >> 16);
                const uint8_t *srow = src_uv + (size_t)sy * suv_stride + (size_t)crop_uv_x * 2u;
                uint8_t *drow = dst_plane1 + (size_t)oy * dst_stride1;
                uint32_t uvp_acc = 0u;
                if (!to_video) {
                    for (uint32_t p = 0u; p < dst_uv_pairs; ++p, uvp_acc += uv_p_step) {
                        uint32_t sp2 = (uvp_acc >> 16) * 2u;
                        drow[p * 2u + 0u] = srow[sp2 + 0u];
                        drow[p * 2u + 1u] = srow[sp2 + 1u];
                    }
                } else {
                    for (uint32_t p = 0u; p < dst_uv_pairs; ++p, uvp_acc += uv_p_step) {
                        uint32_t sp2 = (uvp_acc >> 16) * 2u;
                        drow[p * 2u + 0u] = xring_cam_full_to_video_c(srow[sp2 + 0u]);
                        drow[p * 2u + 1u] = xring_cam_full_to_video_c(srow[sp2 + 1u]);
                    }
                }
            }
        }
    } else if (xring_cam_is_10bit_biplanar(dst_pixfmt)) {
        if (!dst_plane1 || (dst_w & 1u) != 0u || (dst_h & 1u) != 0u ||
            dst_stride0 < (size_t)dst_w * 2u || dst_stride1 < (size_t)dst_w * 2u) {
            return XRING_CAM_READ_ERR_FMT;
        }
        const bool to_video = (dst_pixfmt != XRING_CAM_PIXFMT_XF20) && src_is_full;
        const uint32_t y_step = (uint32_t)(((uint64_t)crop_h << 16) / dst_h);
        const uint32_t x_step = (uint32_t)(((uint64_t)crop_w << 16) / dst_w);
        uint32_t sy_acc = 0u;
        for (uint32_t oy = 0u; oy < dst_h; ++oy, sy_acc += y_step) {
            uint32_t sy = crop_y + (sy_acc >> 16);
            const uint8_t *srow = src_y + (size_t)sy * sy_stride + crop_x;
            uint8_t *drow = dst_plane0 + (size_t)oy * dst_stride0;
            uint32_t sx_acc = 0u;
            for (uint32_t ox = 0u; ox < dst_w; ++ox, sx_acc += x_step) {
                uint8_t raw_y = srow[sx_acc >> 16];
                uint8_t yv = to_video ? xring_cam_full_to_video_y(raw_y) : raw_y;
                xring_cam_store_u16_le(drow + (size_t)ox * 2u, (uint16_t)(((uint16_t)yv << 8) & 0xFFC0u));
            }
        }
        const uint32_t dst_uv_h = (dst_pixfmt == XRING_CAM_PIXFMT_X422) ? dst_h : (dst_h / 2u);
        const uint32_t dst_uv_pairs = dst_w / 2u;
        const uint32_t crop_uv_y = crop_y / 2u;
        const uint32_t crop_uv_h = crop_h / 2u;
        const uint32_t crop_uv_x = crop_x / 2u;
        const uint32_t crop_uv_pairs = crop_w / 2u;
        const uint32_t uv_y_step = (uint32_t)(((uint64_t)crop_uv_h << 16) / dst_uv_h);
        const uint32_t uv_p_step = (uint32_t)(((uint64_t)crop_uv_pairs << 16) / dst_uv_pairs);
        uint32_t uvy_acc = 0u;
        for (uint32_t oy = 0u; oy < dst_uv_h; ++oy, uvy_acc += uv_y_step) {
            uint32_t sy = crop_uv_y + (uvy_acc >> 16);
            const uint8_t *srow = src_uv + (size_t)sy * suv_stride + (size_t)crop_uv_x * 2u;
            uint8_t *drow = dst_plane1 + (size_t)oy * dst_stride1;
            uint32_t uvp_acc = 0u;
            for (uint32_t p = 0u; p < dst_uv_pairs; ++p, uvp_acc += uv_p_step) {
                uint32_t sp2 = (uvp_acc >> 16) * 2u;
                uint8_t cb = to_video ? xring_cam_full_to_video_c(srow[sp2 + 0u]) : srow[sp2 + 0u];
                uint8_t cr = to_video ? xring_cam_full_to_video_c(srow[sp2 + 1u]) : srow[sp2 + 1u];
                xring_cam_store_u16_le(drow + (size_t)p * 4u + 0u, (uint16_t)(((uint16_t)cb << 8) & 0xFFC0u));
                xring_cam_store_u16_le(drow + (size_t)p * 4u + 2u, (uint16_t)(((uint16_t)cr << 8) & 0xFFC0u));
            }
        }
    } else if (dst_pixfmt == XRING_CAM_PIXFMT_BGRA) {
        if (dst_stride0 < (size_t)dst_w * 4u) return XRING_CAM_READ_ERR_FMT;
        const uint32_t y_step = (uint32_t)(((uint64_t)crop_h << 16) / dst_h);
        const uint32_t x_step = (uint32_t)(((uint64_t)crop_w << 16) / dst_w);
        uint32_t sy_acc = 0u;
        for (uint32_t oy = 0u; oy < dst_h; ++oy, sy_acc += y_step) {
            uint32_t sy = crop_y + (sy_acc >> 16);
            const uint8_t *sy_row = src_y + (size_t)sy * sy_stride;
            const uint8_t *suv_row = src_uv + (size_t)(sy / 2u) * suv_stride;
            uint8_t *drow = dst_plane0 + (size_t)oy * dst_stride0;
            uint32_t sx_acc = 0u;
            for (uint32_t ox = 0u; ox < dst_w; ++ox, sx_acc += x_step) {
                uint32_t sx = crop_x + (sx_acc >> 16);
                uint32_t uv_idx = (sx & ~1u);
                xring_cam_store_u32_le(drow + (size_t)ox * 4u,
                                       xring_cam_yuv_to_bgra(sy_row[sx], suv_row[uv_idx], suv_row[uv_idx + 1u]));
            }
        }
    } else {
        return XRING_CAM_READ_ERR_FMT;
    }

    /* Seqlock post-check: verify writer did NOT touch this slot during our copy */
    uint32_t sseq_after = __atomic_load_n(&hdr->slot_seq[slot], __ATOMIC_ACQUIRE);
    if (sseq_after != sseq_before) {
        return XRING_CAM_READ_ERR_TORN;
    }

    if (info_out) {
        info_out->seq_read = seq;
        info_out->ts_ns = __atomic_load_n(&hdr->latest_ts_ns, __ATOMIC_ACQUIRE);
        info_out->src_w = sw;
        info_out->src_h = sh;
        info_out->slot_idx = slot;
    }
    return XRING_CAM_READ_OK;
}

/* Freestanding pure-C selftest (zero heap, 64B-aligned scratch provided by caller) */
typedef struct __attribute__((aligned(64))) {
    uint8_t ring_buf[XRING_CAM_RING_HEADER_BYTES + 2u * XRING_CAM_RING_HEADER_BYTES];
    uint8_t src_y[64u * 64u];
    uint8_t src_uv[64u * 32u];
    uint8_t dst_p0[64u * 64u * 4u] __attribute__((aligned(16)));
    uint8_t dst_p1[64u * 64u * 2u] __attribute__((aligned(16)));
} XringCamRingSelftestScratch;

static inline int xring_cam_ring_selftest(XringCamRingSelftestScratch *sc, uint32_t *passed_out)
{
    uint32_t pass = 0u;
    if (!sc) {
        if (passed_out) *passed_out = 0u;
        return -1;
    }
    XringCamSharedRingHeader *hdr = (XringCamSharedRingHeader *)sc->ring_buf;
    const size_t ring_sz = sizeof(sc->ring_buf);

    /* 1. Header init & validation (64x64, 2 slots fits in 16K + 2*16K = 48 KiB) */
    if (xring_cam_ring_init_header(hdr, ring_sz, XRING_CAM_SENSOR_REAR_S5KJN1, 64u, 64u, 2u) &&
        xring_cam_ring_header_valid(hdr, ring_sz) &&
        hdr->slot_stride_b == XRING_CAM_RING_HEADER_BYTES &&
        hdr->write_seq == 0ULL) {
        pass++;
    }

    /* 2. Fail-closed zero-fake-camera gate: write_seq == 0 MUST return NO_FRAME & leave dst untouched */
    for (size_t i = 0u; i < 64u * 64u; ++i) sc->dst_p0[i] = 0xA5u;
    for (size_t i = 0u; i < 64u * 32u; ++i) sc->dst_p1[i] = 0x5Au;
    XringCamReadInfo info = {0};
    int rc0 = xring_cam_ring_read_latest_nv12(hdr, sc->ring_buf, ring_sz,
                                              XRING_CAM_PIXFMT_420F, 64u, 64u,
                                              sc->dst_p0, 64u, sc->dst_p1, 64u, &info);
    bool untouched = (sc->dst_p0[0] == 0xA5u && sc->dst_p0[4095] == 0xA5u &&
                      sc->dst_p1[0] == 0x5Au && sc->dst_p1[2047] == 0x5Au);
    if (rc0 == XRING_CAM_READ_ERR_NO_FRAME && untouched) {
        pass++;
    }

    /* 3. Publish frame #1 and read exact 1:1 420f NV12 */
    for (uint32_t r = 0u; r < 64u; ++r) {
        for (uint32_t c = 0u; c < 64u; ++c) {
            sc->src_y[r * 64u + c] = (uint8_t)((r + c) & 0xFFu);
        }
    }
    for (uint32_t r = 0u; r < 32u; ++r) {
        for (uint32_t c = 0u; c < 64u; c += 2u) {
            sc->src_uv[r * 64u + c + 0u] = 110u;
            sc->src_uv[r * 64u + c + 1u] = 150u;
        }
    }
    int prc = xring_cam_ring_publish_frame(hdr, sc->ring_buf, ring_sz,
                                           sc->src_y, 64u, sc->src_uv, 64u,
                                           123456789ULL, 0xF554D27Du);
    int rrc = xring_cam_ring_read_latest_nv12(hdr, sc->ring_buf, ring_sz,
                                              XRING_CAM_PIXFMT_420F, 64u, 64u,
                                              sc->dst_p0, 64u, sc->dst_p1, 64u, &info);
    if (prc == XRING_CAM_READ_OK && rrc == XRING_CAM_READ_OK &&
        info.seq_read == 1ULL && info.slot_idx == 0u && info.ts_ns == 123456789ULL &&
        sc->dst_p0[0] == 0u && sc->dst_p0[63u * 64u + 63u] == 126u &&
        sc->dst_p1[0] == 110u && sc->dst_p1[1] == 150u) {
        pass++;
    }

    /* 4. 420v full->video range conversion */
    int r420v = xring_cam_ring_read_latest_nv12(hdr, sc->ring_buf, ring_sz,
                                                XRING_CAM_PIXFMT_420V, 64u, 64u,
                                                sc->dst_p0, 64u, sc->dst_p1, 64u, &info);
    if (r420v == XRING_CAM_READ_OK &&
        sc->dst_p0[0] == xring_cam_full_to_video_y(0u) &&
        sc->dst_p0[63u * 64u + 63u] == xring_cam_full_to_video_y(126u) &&
        sc->dst_p1[0] == xring_cam_full_to_video_c(110u) &&
        sc->dst_p1[1] == xring_cam_full_to_video_c(150u)) {
        pass++;
    }

    /* 5. 10-bit x420 & xf20 output */
    int rx420 = xring_cam_ring_read_latest_nv12(hdr, sc->ring_buf, ring_sz,
                                                XRING_CAM_PIXFMT_X420, 64u, 64u,
                                                sc->dst_p0, 128u, sc->dst_p1, 128u, &info);
    uint16_t y0_10 = ((const uint16_t *)sc->dst_p0)[0];
    int rxf20 = xring_cam_ring_read_latest_nv12(hdr, sc->ring_buf, ring_sz,
                                                XRING_CAM_PIXFMT_XF20, 64u, 64u,
                                                sc->dst_p0, 128u, sc->dst_p1, 128u, &info);
    uint16_t y0_f10 = ((const uint16_t *)sc->dst_p0)[0];
    if (rx420 == XRING_CAM_READ_OK && rxf20 == XRING_CAM_READ_OK &&
        y0_10 == (uint16_t)(((uint16_t)16u << 8) & 0xFFC0u) && y0_f10 == 0u) {
        pass++;
    }

    /* 6. BGRA output */
    int rbgra = xring_cam_ring_read_latest_nv12(hdr, sc->ring_buf, ring_sz,
                                                XRING_CAM_PIXFMT_BGRA, 64u, 64u,
                                                sc->dst_p0, 64u * 4u, NULL, 0u, &info);
    uint32_t px0 = ((const uint32_t *)sc->dst_p0)[0];
    if (rbgra == XRING_CAM_READ_OK && px0 == xring_cam_yuv_to_bgra(0u, 110u, 150u)) {
        pass++;
    }

    /* 7. Seqlock torn-read rejection when writer holds odd slot_seq */
    hdr->slot_seq[0] = 3u; /* odd -> writer active */
    int rtorn = xring_cam_ring_read_latest_nv12(hdr, sc->ring_buf, ring_sz,
                                                XRING_CAM_PIXFMT_420F, 64u, 64u,
                                                sc->dst_p0, 64u, sc->dst_p1, 64u, &info);
    if (rtorn == XRING_CAM_READ_ERR_TORN) {
        pass++;
    }

    /* 8. Bounds / corrupt header rejection */
    hdr->magic = 0xDEADBEEFu;
    if (!xring_cam_ring_header_valid(hdr, ring_sz) &&
        xring_cam_ring_read_latest_nv12(hdr, sc->ring_buf, ring_sz,
                                        XRING_CAM_PIXFMT_420F, 64u, 64u,
                                        sc->dst_p0, 64u, sc->dst_p1, 64u, &info) == XRING_CAM_READ_ERR_INVALID) {
        pass++;
    }

    if (passed_out) *passed_out = pass;
    return (pass == 8u) ? 0 : -1;
}

#ifdef __cplusplus
}
#endif

#endif /* XRING_CAMERA_RING_ABI_H */
