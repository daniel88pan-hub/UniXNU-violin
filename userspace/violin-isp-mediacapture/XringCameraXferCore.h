// SPDX-License-Identifier: BSD-2-Clause-Patent
/*
 * XringCameraXferCore.h — Freestanding C11 NV12 (420f/420v) software pixel transfer
 * (scale + horizontal/vertical flip + 0/90/180/270 deg CW rotation) & EXIF orientation
 * compensation helper for Wave 3.50 `ISP.mediacapture` v9.
 *
 * Pure integer 16.16 fixed-point, zero FP/SIMD, zero heap allocation, < 256 B stack.
 */
#ifndef XRING_CAMERA_XFER_CORE_H
#define XRING_CAMERA_XFER_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

static inline int xring_cam_norm_rot_cw(int deg)
{
    int r = deg % 360;
    if (r < 0) r += 360;
    if (r == 90 || r == 180 || r == 270) return r;
    return 0;
}

/* Subtract J820 portrait-panel +90 deg CW offset on violin native-landscape panel (3200x2136).
 * Verified against 24A446 HEIC irot=3 (EXIF 6 = 90 CW) -> EXIF 1 (0 deg upright). */
static inline int xring_cam_exif_unrotate_90cw(int exif_orient)
{
    switch (exif_orient) {
    case 6: return 1; /* 90 CW  -> 0 upright */
    case 3: return 6; /* 180    -> 90 CW     */
    case 8: return 3; /* 270 CW -> 180       */
    case 1: return 8; /* 0      -> 270 CW    */
    case 5: return 2; /* mir+90CW  -> mir+0   */
    case 4: return 5; /* mir+180   -> mir+90  */
    case 7: return 4; /* mir+270CW -> mir+180 */
    case 2: return 7; /* mir+0     -> mir+270 */
    default: return exif_orient;
    }
}

/* Wave 3.54: Subtract J820 portrait-panel +90 deg CW offset from FigCaptureStillImageSettings
 * outputRotationDegrees / previewRotationDegrees BEFORE BWStillImageCoordinatorNode resolves
 * the still-image graph (90 -> 0 upright landscape, 180 -> 90, 270 -> 180, 0 -> 270).
 * Keeps main image, preview, thumbnail, and EXIF orientation 100% consistent (zero -16990). */
static inline int xring_cam_still_unrotate_90cw(int rot_deg_cw)
{
    return xring_cam_norm_rot_cw(xring_cam_norm_rot_cw(rot_deg_cw) + 270);
}

/* Wave 3.54: Normalize J820 portrait-panel preview BWPixelTransferNode configuration at graph
 * negotiation time (didSelectFormat:forInput: / prepareForCurrentConfigurationToBecomeLive)
 * so BWImageQueueSinkNode and AVCaptureVideoPreviewLayer negotiate true 4:3 landscape
 * dimensions instead of 3:4 portrait (eliminates 1.78x ResizeAspectFill preview zoom):
 *   - Rear  preview: out=1674x2232 rot=90  fH=0 fV=0 crop=1 -> out=2232x1674 rot=0 fH=0 fV=0
 *   - Front preview: out=2052x2736 rot=270 fH=0 fV=1 crop=1 -> out=2736x2052 rot=0 fH=1 fV=0
 *   - Still capture: out=0x0       rot=0   fH=0 fV=0 crop=4 -> false (untouched)
 * Strictly idempotent: calling a second time returns false. */
static inline bool xring_cam_landscape_normalize_xfer_cfg(
    uint64_t *out_w, uint64_t *out_h,
    int *rot_deg_cw, bool *flip_h, bool *flip_v,
    int crop_mode)
{
    if (!out_w || !out_h || !rot_deg_cw || !flip_h || !flip_v) return false;
    const int rot = xring_cam_norm_rot_cw(*rot_deg_cw);
    if (crop_mode != 1) return false;
    if (rot != 90 && rot != 270) return false;
    if (*out_w == 0ULL || *out_h == 0ULL || *out_w >= *out_h) return false;
    const uint64_t tmp = *out_w;
    *out_w = *out_h;
    *out_h = tmp;
    *rot_deg_cw = 0;
    if (*flip_v && !*flip_h) {
        *flip_h = true;
        *flip_v = false;
    }
    return true;
}

/* Return true when J820 portrait-panel preview BWPixelTransferNode attempts to rotate
 * a native-landscape hardware buffer (src_w > src_h) sideways (+/-90 deg) into a portrait
 * output (out_w < out_h) during preview (crop_mode == 1).
 * Verified live on wave3.50a:
 *   - Rear preview:  in=4032x3024 out=1674x2232 rot=90  crop=1 -> true  (direct-pass upright!)
 *   - Front preview: in=2936x2204 out=2052x2736 rot=270 crop=1 -> true  (direct-pass upright!)
 *   - Still capture: in=4032x3024 out=0x0       rot=0   crop=4 -> false (orig runs untouched!) */
static inline bool xring_cam_should_landscape_bypass_xfer(
    uint32_t src_w, uint32_t src_h,
    uint64_t out_w, uint64_t out_h,
    int rot_deg_cw, int crop_mode)
{
    const int rot = xring_cam_norm_rot_cw(rot_deg_cw);
    if (crop_mode != 1) return false;
    if (rot != 90 && rot != 270) return false;
    if (src_w == 0u || src_h == 0u || src_w <= src_h) return false;
    if (out_w == 0ULL || out_h == 0ULL || out_w >= out_h) return false;
    return true;
}

static inline int xring_cam_nv12_transform_copy(
    const uint8_t *src_y, size_t src_ys,
    const uint8_t *src_uv, size_t src_uvs,
    uint32_t src_w, uint32_t src_h,
    uint8_t *dst_y, size_t dst_ys,
    uint8_t *dst_uv, size_t dst_uvs,
    uint32_t dst_w, uint32_t dst_h,
    int rot_deg_cw, bool flip_h, bool flip_v)
{
    if (!src_y || !src_uv || !dst_y || !dst_uv) return -1;
    if (src_w < 2u || src_h < 2u || dst_w < 2u || dst_h < 2u) return -2;
    if (src_w > 8192u || src_h > 8192u || dst_w > 8192u || dst_h > 8192u) return -3;
    const uint32_t src_cw = src_w / 2u;
    const uint32_t src_ch = src_h / 2u;
    const uint32_t dst_cw = dst_w / 2u;
    const uint32_t dst_ch = dst_h / 2u;
    if (src_ys < (size_t)src_w || dst_ys < (size_t)dst_w) return -4;
    if (src_uvs < (size_t)src_cw * 2u || dst_uvs < (size_t)dst_cw * 2u) return -5;

    const int rot = xring_cam_norm_rot_cw(rot_deg_cw);

    /* Fast path 1: identity copy */
    if (rot == 0 && !flip_h && !flip_v && src_w == dst_w && src_h == dst_h) {
        for (uint32_t r = 0u; r < dst_h; ++r) {
            memcpy(dst_y + (size_t)r * dst_ys, src_y + (size_t)r * src_ys, (size_t)dst_w);
        }
        for (uint32_t r = 0u; r < dst_ch; ++r) {
            memcpy(dst_uv + (size_t)r * dst_uvs, src_uv + (size_t)r * src_uvs, (size_t)dst_cw * 2u);
        }
        return 0;
    }

    /* Fast path 2: rot == 0 or 180 (includes Front camera horizontal mirror + scale!) */
    if (rot == 0 || rot == 180) {
        const bool eff_fh = (rot == 180) ? !flip_h : flip_h;
        const bool eff_fv = (rot == 180) ? !flip_v : flip_v;
        const uint32_t step_x = (uint32_t)(((uint64_t)src_w << 16) / (uint64_t)dst_w);
        const uint32_t step_y = (uint32_t)(((uint64_t)src_h << 16) / (uint64_t)dst_h);

        for (uint32_t dy = 0u; dy < dst_h; ++dy) {
            uint32_t sy = (uint32_t)(((uint64_t)dy * step_y) >> 16);
            if (sy >= src_h) sy = src_h - 1u;
            if (eff_fv) sy = (src_h - 1u) - sy;
            const uint8_t *sr = src_y + (size_t)sy * src_ys;
            uint8_t *dr = dst_y + (size_t)dy * dst_ys;
            if (!eff_fh && src_w == dst_w) {
                memcpy(dr, sr, (size_t)dst_w);
            } else if (!eff_fh) {
                uint32_t acc = 0u;
                for (uint32_t dx = 0u; dx < dst_w; ++dx) {
                    uint32_t sx = acc >> 16;
                    if (sx >= src_w) sx = src_w - 1u;
                    dr[dx] = sr[sx];
                    acc += step_x;
                }
            } else {
                uint32_t acc = 0u;
                for (uint32_t dx = 0u; dx < dst_w; ++dx) {
                    uint32_t sx = acc >> 16;
                    if (sx >= src_w) sx = src_w - 1u;
                    dr[dx] = sr[(src_w - 1u) - sx];
                    acc += step_x;
                }
            }
        }

        const uint32_t cstep_x = (uint32_t)(((uint64_t)src_cw << 16) / (uint64_t)dst_cw);
        const uint32_t cstep_y = (uint32_t)(((uint64_t)src_ch << 16) / (uint64_t)dst_ch);
        for (uint32_t cy = 0u; cy < dst_ch; ++cy) {
            uint32_t scy = (uint32_t)(((uint64_t)cy * cstep_y) >> 16);
            if (scy >= src_ch) scy = src_ch - 1u;
            if (eff_fv) scy = (src_ch - 1u) - scy;
            const uint8_t *sr = src_uv + (size_t)scy * src_uvs;
            uint8_t *dr = dst_uv + (size_t)cy * dst_uvs;
            uint32_t acc = 0u;
            for (uint32_t cx = 0u; cx < dst_cw; ++cx) {
                uint32_t scx = acc >> 16;
                if (scx >= src_cw) scx = src_cw - 1u;
                if (eff_fh) scx = (src_cw - 1u) - scx;
                dr[cx * 2u + 0u] = sr[scx * 2u + 0u];
                dr[cx * 2u + 1u] = sr[scx * 2u + 1u];
                acc += cstep_x;
            }
        }
        return 0;
    }

    /* General path: 90 CW or 270 CW rotation (dst_w maps to src_h, dst_h maps to src_w) */
    const uint32_t step_u = (uint32_t)(((uint64_t)src_w << 16) / (uint64_t)dst_h);
    const uint32_t step_v = (uint32_t)(((uint64_t)src_h << 16) / (uint64_t)dst_w);
    for (uint32_t dy = 0u; dy < dst_h; ++dy) {
        const uint32_t fy = flip_v ? ((dst_h - 1u) - dy) : dy;
        const uint32_t ux = (rot == 90) ? fy : ((dst_h - 1u) - fy);
        uint32_t sx = (uint32_t)(((uint64_t)ux * step_u) >> 16);
        if (sx >= src_w) sx = src_w - 1u;
        uint8_t *dr = dst_y + (size_t)dy * dst_ys;
        for (uint32_t dx = 0u; dx < dst_w; ++dx) {
            const uint32_t fx = flip_h ? ((dst_w - 1u) - dx) : dx;
            const uint32_t uy = (rot == 90) ? ((dst_w - 1u) - fx) : fx;
            uint32_t sy = (uint32_t)(((uint64_t)uy * step_v) >> 16);
            if (sy >= src_h) sy = src_h - 1u;
            dr[dx] = src_y[(size_t)sy * src_ys + sx];
        }
    }

    const uint32_t cstep_u = (uint32_t)(((uint64_t)src_cw << 16) / (uint64_t)dst_ch);
    const uint32_t cstep_v = (uint32_t)(((uint64_t)src_ch << 16) / (uint64_t)dst_cw);
    for (uint32_t cy = 0u; cy < dst_ch; ++cy) {
        const uint32_t fy = flip_v ? ((dst_ch - 1u) - cy) : cy;
        const uint32_t ux = (rot == 90) ? fy : ((dst_ch - 1u) - fy);
        uint32_t scx = (uint32_t)(((uint64_t)ux * cstep_u) >> 16);
        if (scx >= src_cw) scx = src_cw - 1u;
        uint8_t *dr = dst_uv + (size_t)cy * dst_uvs;
        for (uint32_t cx = 0u; cx < dst_cw; ++cx) {
            const uint32_t fx = flip_h ? ((dst_cw - 1u) - cx) : cx;
            const uint32_t uy = (rot == 90) ? ((dst_cw - 1u) - fx) : fx;
            uint32_t scy = (uint32_t)(((uint64_t)uy * cstep_v) >> 16);
            if (scy >= src_ch) scy = src_ch - 1u;
            const uint8_t *sp = src_uv + (size_t)scy * src_uvs + (size_t)scx * 2u;
            dr[cx * 2u + 0u] = sp[0];
            dr[cx * 2u + 1u] = sp[1];
        }
    }
    return 0;
}

#ifdef __cplusplus
}
#endif

#endif /* XRING_CAMERA_XFER_CORE_H */
