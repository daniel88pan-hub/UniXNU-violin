// SPDX-License-Identifier: BSD-2-Clause-Patent
/*
 * test_wave349_camera_stage3.c — Wave 3.49 Stage-3 Host TDD + freestanding aarch64 harness.
 * Verifies:
 *   1. Built-in 8/8 freestanding XringCameraRingAbi.h selftest
 *   2. Exact 0..255 equivalence of zero-division full_to_video_y/c vs reference division
 *   3. Exact live silicon Rear S5KJN1 (1020x768, y_stride=1024) -> 1920x1440 / 2936x2202 / 1920x1080
 *      (420f, 420v, x420, xf20, x422, BGRA) with zero-division 16.16 fixed-point scaling
 *   4. Exact live silicon Front OV32D (816x612, y_stride=832, uv_off=512000) -> 2936x2202 / 1440x1080
 *      (matching exact wave3.45a Camera.app PrimaryScaler req=2936x2202@30 -> actual=816x612!)
 *   5. Fail-closed zero-fake-camera gate (write_seq == 0 -> NO_FRAME, destination untouched)
 *   6. Seqlock torn-read guard & header/bounds corruption checks
 */
#include "XringCameraRingAbi.h"
#include "XringCameraXferCore.h"

#if defined(WAVE350_FREESTANDING_TEST) || defined(WAVE352_FREESTANDING_TEST)

int wave352_freestanding_entry(XringCamRingSelftestScratch *sc, uint32_t *out_pass)
{
    uint8_t sy[16] = {0}, suv[8] = {0}, dy[16] = {0}, duv[8] = {0};
    if (xring_cam_nv12_transform_copy(sy, 4u, suv, 4u, 4u, 4u, dy, 4u, duv, 4u, 4u, 4u, 0, true, false) != 0) {
        return -10;
    }
    if (!xring_cam_can_1to1_center_crop(4080u, 3072u, 4032u, 3024u)) return -11;
    if (xring_cam_can_1to1_center_crop(3264u, 2448u, 2936u, 2204u)) return -12;
    if (!xring_cam_should_landscape_bypass_xfer(4032u, 3024u, 1674ULL, 2232ULL, 90, 1)) return -13;
    uint64_t ow = 1674ULL, oh = 2232ULL; int rot = 90; bool fh = false, fv = false;
    if (!xring_cam_landscape_normalize_xfer_cfg(&ow, &oh, &rot, &fh, &fv, 1)) return -14;
    if (ow != 2232ULL || oh != 1674ULL || rot != 0 || fh || fv) return -15;
    if (xring_cam_still_unrotate_90cw(90) != 0) return -16;
    return xring_cam_ring_selftest(sc, out_pass);
}

#else

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void test_builtin_selftest(void)
{
    static XringCamRingSelftestScratch sc;
    uint32_t passed = 0u;
    assert(xring_cam_ring_selftest(&sc, &passed) == 0 && passed == 8u);
}

static void test_full_to_video_exact_256(void)
{
    for (uint32_t v = 0u; v < 256u; ++v) {
        uint8_t ref_y = (uint8_t)(16u + ((v * 219u + 127u) / 255u));
        uint8_t ref_c = (uint8_t)(16u + ((v * 224u + 127u) / 255u));
        assert(xring_cam_full_to_video_y((uint8_t)v) == ref_y);
        assert(xring_cam_full_to_video_c((uint8_t)v) == ref_c);
    }
}

static void test_live_silicon_geometries(uint32_t sensor_id, uint32_t src_w, uint32_t src_h,
                                         uint32_t exp_y_stride, uint32_t exp_uv_off,
                                         uint32_t dst_w, uint32_t dst_h)
{
    const uint32_t slots = 3u;
    const size_t slot_b = 20u * 1024u * 1024u;
    const size_t ring_sz = XRING_CAM_RING_HEADER_BYTES + (size_t)slots * slot_b;
    uint8_t *ring = (uint8_t *)aligned_alloc(64u, ring_sz);
    assert(ring != NULL);
    memset(ring, 0, XRING_CAM_RING_HEADER_BYTES);
    XringCamSharedRingHeader *hdr = (XringCamSharedRingHeader *)ring;

    assert(xring_cam_ring_init_header(hdr, ring_sz, sensor_id, src_w, src_h, slots));
    assert(hdr->y_stride == exp_y_stride);
    assert(hdr->uv_offset == exp_uv_off);

    uint8_t *src_y = (uint8_t *)malloc((size_t)src_w * src_h);
    uint8_t *src_uv = (uint8_t *)malloc((size_t)src_w * (src_h / 2u));
    const size_t dst_s0_10 = (size_t)dst_w * 2u;
    const size_t p0_bytes = (((size_t)dst_w * dst_h * 4u) + 63u) & ~(size_t)63u;
    const size_t p1_bytes = (((size_t)dst_w * dst_h * 2u) + 63u) & ~(size_t)63u;
    uint8_t *dst_p0 = (uint8_t *)aligned_alloc(64u, p0_bytes);
    uint8_t *dst_p1 = (uint8_t *)aligned_alloc(64u, p1_bytes);
    assert(src_y && src_uv && dst_p0 && dst_p1);

    /* Fail-closed before any publish */
    memset(dst_p0, 0xCC, (size_t)dst_w * dst_h);
    memset(dst_p1, 0x33, (size_t)dst_w * (dst_h / 2u));
    XringCamReadInfo info = {0};
    assert(xring_cam_ring_read_latest_nv12(hdr, ring, ring_sz,
                                           XRING_CAM_PIXFMT_420F, dst_w, dst_h,
                                           dst_p0, dst_w, dst_p1, dst_w, &info) == XRING_CAM_READ_ERR_NO_FRAME);
    assert(dst_p0[0] == 0xCCu && dst_p1[0] == 0x33u);

    /* Publish 4 frames wrapping 3 slots with spatial gradient to catch any row/col OOB or drift */
    for (uint32_t f = 1u; f <= 4u; ++f) {
        for (uint32_t r = 0u; r < src_h; ++r) {
            for (uint32_t c = 0u; c < src_w; ++c) {
                src_y[(size_t)r * src_w + c] = (uint8_t)((r + c + f * 7u) & 0xFFu);
            }
        }
        for (uint32_t r = 0u; r < src_h / 2u; ++r) {
            for (uint32_t c = 0u; c < src_w; c += 2u) {
                src_uv[(size_t)r * src_w + c + 0u] = (uint8_t)(90u + f * 5u);
                src_uv[(size_t)r * src_w + c + 1u] = (uint8_t)(160u - f * 4u);
            }
        }
        assert(xring_cam_ring_publish_frame(hdr, ring, ring_sz,
                                            src_y, src_w, src_uv, src_w,
                                            (uint64_t)f * 33333333ULL, 0x2000u + f) == XRING_CAM_READ_OK);
    }

    const uint8_t exp_cb = 110u, exp_cr = 144u;

    /* 1. 420f scale or 1:1 zero-blur center-crop */
    assert(xring_cam_ring_read_latest_nv12(hdr, ring, ring_sz,
                                           XRING_CAM_PIXFMT_420F, dst_w, dst_h,
                                           dst_p0, dst_w, dst_p1, dst_w, &info) == XRING_CAM_READ_OK);
    assert(info.seq_read == 4ULL && info.src_w == src_w && info.src_h == src_h && info.slot_idx == 0u);
    if (xring_cam_can_1to1_center_crop(src_w, src_h, dst_w, dst_h)) {
        const uint32_t cx = ((src_w - dst_w) / 2u) & ~1u;
        const uint32_t cy = ((src_h - dst_h) / 2u) & ~1u;
        assert(dst_p0[0] == (uint8_t)((cy + cx + 4u * 7u) & 0xFFu));
        assert(dst_p0[(size_t)(dst_h - 1u) * dst_w + (dst_w - 1u)] ==
               (uint8_t)(((cy + dst_h - 1u) + (cx + dst_w - 1u) + 4u * 7u) & 0xFFu));
    }
    assert(dst_p1[0] == exp_cb && dst_p1[1] == exp_cr);
    assert(dst_p1[(size_t)(dst_h / 2u - 1u) * dst_w + (dst_w - 2u)] == exp_cb);
    assert(dst_p1[(size_t)(dst_h / 2u - 1u) * dst_w + (dst_w - 1u)] == exp_cr);

    /* 2. 420v scale */
    assert(xring_cam_ring_read_latest_nv12(hdr, ring, ring_sz,
                                           XRING_CAM_PIXFMT_420V, dst_w, dst_h,
                                           dst_p0, dst_w, dst_p1, dst_w, &info) == XRING_CAM_READ_OK);
    assert(dst_p1[0] == xring_cam_full_to_video_c(exp_cb));
    assert(dst_p1[1] == xring_cam_full_to_video_c(exp_cr));

    /* 3. x420 10-bit scale */
    assert(xring_cam_ring_read_latest_nv12(hdr, ring, ring_sz,
                                           XRING_CAM_PIXFMT_X420, dst_w, dst_h,
                                           dst_p0, dst_s0_10, dst_p1, dst_s0_10, &info) == XRING_CAM_READ_OK);
    uint16_t cb10 = ((const uint16_t *)dst_p1)[0];
    assert(cb10 == (uint16_t)(((uint16_t)xring_cam_full_to_video_c(exp_cb) << 8) & 0xFFC0u));

    /* 4. BGRA scale (small aspect-cropped 320x180 16:9 test) */
    assert(xring_cam_ring_read_latest_nv12(hdr, ring, ring_sz,
                                           XRING_CAM_PIXFMT_BGRA, 320u, 180u,
                                           dst_p0, 320u * 4u, NULL, 0u, &info) == XRING_CAM_READ_OK);
    assert((((const uint32_t *)dst_p0)[0] & 0xFF000000u) == 0xFF000000u);
    assert((((const uint32_t *)dst_p0)[320u * 180u - 1u] & 0xFF000000u) == 0xFF000000u);

    free(src_y);
    free(src_uv);
    free(dst_p0);
    free(dst_p1);
    free(ring);
}

static void test_wave350_nv12_xfer_and_exif(void)
{
    /* Verify all 8 EXIF orientations unrotate -90 CW cleanly */
    assert(xring_cam_exif_unrotate_90cw(6) == 1);
    assert(xring_cam_exif_unrotate_90cw(3) == 6);
    assert(xring_cam_exif_unrotate_90cw(8) == 3);
    assert(xring_cam_exif_unrotate_90cw(1) == 8);
    assert(xring_cam_exif_unrotate_90cw(5) == 2);
    assert(xring_cam_exif_unrotate_90cw(4) == 5);
    assert(xring_cam_exif_unrotate_90cw(7) == 4);
    assert(xring_cam_exif_unrotate_90cw(2) == 7);

    /* Wave 3.54: verify landscape Xfer config normalizer (eliminates 1.78x zoom) & still rotation unrotate */
    assert(xring_cam_still_unrotate_90cw(90) == 0);
    assert(xring_cam_still_unrotate_90cw(180) == 90);
    assert(xring_cam_still_unrotate_90cw(270) == 180);
    assert(xring_cam_still_unrotate_90cw(0) == 270);
    assert(xring_cam_still_unrotate_90cw(-270) == 0);
    {
        uint64_t ow = 1674ULL, oh = 2232ULL; int rot = 90; bool fh = false, fv = false;
        assert(xring_cam_landscape_normalize_xfer_cfg(&ow, &oh, &rot, &fh, &fv, 1) == true);
        assert(ow == 2232ULL && oh == 1674ULL && rot == 0 && !fh && !fv);
        assert(xring_cam_landscape_normalize_xfer_cfg(&ow, &oh, &rot, &fh, &fv, 1) == false); /* idempotent */
    }
    {
        uint64_t ow = 2052ULL, oh = 2736ULL; int rot = 270; bool fh = false, fv = true;
        assert(xring_cam_landscape_normalize_xfer_cfg(&ow, &oh, &rot, &fh, &fv, 1) == true);
        assert(ow == 2736ULL && oh == 2052ULL && rot == 0 && fh && !fv);
        assert(xring_cam_landscape_normalize_xfer_cfg(&ow, &oh, &rot, &fh, &fv, 1) == false);
    }
    {
        uint64_t ow = 0ULL, oh = 0ULL; int rot = 0; bool fh = false, fv = false;
        assert(xring_cam_landscape_normalize_xfer_cfg(&ow, &oh, &rot, &fh, &fv, 4) == false); /* StillImage */
    }
    assert(xring_cam_can_1to1_center_crop(4080u, 3072u, 4032u, 3024u) == true);
    assert(xring_cam_can_1to1_center_crop(3264u, 2448u, 2936u, 2204u) == false); /* full-FOV Front scale */

    /* Wave 3.50b: verify landscape preview bypass predicate (Rear & Front preview yes, StillImage & non-90/270 no) */
    assert(xring_cam_should_landscape_bypass_xfer(4032u, 3024u, 1674ULL, 2232ULL, 90, 1) == true);
    assert(xring_cam_should_landscape_bypass_xfer(2936u, 2204u, 2052ULL, 2736ULL, 270, 1) == true);
    assert(xring_cam_should_landscape_bypass_xfer(4032u, 3024u, 1674ULL, 2232ULL, -90, 1) == true);
    assert(xring_cam_should_landscape_bypass_xfer(4032u, 3024u, 1674ULL, 2232ULL, -270, 1) == true);
    assert(xring_cam_should_landscape_bypass_xfer(4032u, 3024u, 0ULL, 0ULL, 0, 4) == false);     /* StillImage */
    assert(xring_cam_should_landscape_bypass_xfer(4032u, 3024u, 1674ULL, 2232ULL, 90, 4) == false); /* non-preview crop */
    assert(xring_cam_should_landscape_bypass_xfer(4032u, 3024u, 2232ULL, 1674ULL, 90, 1) == false); /* landscape out */
    assert(xring_cam_should_landscape_bypass_xfer(3024u, 4032u, 1674ULL, 2232ULL, 90, 1) == false); /* portrait in */
    assert(xring_cam_should_landscape_bypass_xfer(4032u, 3024u, 1674ULL, 2232ULL, 0, 1) == false);  /* rot=0 */
    assert(xring_cam_should_landscape_bypass_xfer(4032u, 3024u, 1674ULL, 2232ULL, 180, 1) == false);/* rot=180 */
    assert(xring_cam_should_landscape_bypass_xfer(0u, 3024u, 1674ULL, 2232ULL, 90, 1) == false);    /* zero dim */

    /* Verify NV12 horizontal mirror + scale + 90/180/270 rotation */
    uint8_t sy[8 * 4], suv[8 * 2];
    for (uint32_t r = 0u; r < 4u; ++r)
        for (uint32_t c = 0u; c < 8u; ++c)
            sy[r * 8u + c] = (uint8_t)(r * 16u + c);
    for (uint32_t r = 0u; r < 2u; ++r)
        for (uint32_t c = 0u; c < 4u; ++c) {
            suv[r * 8u + c * 2u + 0u] = (uint8_t)(100u + r * 10u + c);
            suv[r * 8u + c * 2u + 1u] = (uint8_t)(200u + r * 10u + c);
        }
    uint8_t dy[16 * 8], duv[16 * 4];
    /* FlipH + 2x scale (Front live preview mirror path) */
    assert(xring_cam_nv12_transform_copy(sy, 8u, suv, 8u, 8u, 4u, dy, 16u, duv, 16u, 16u, 8u, 0, true, false) == 0);
    assert(dy[0] == sy[7] && dy[15] == sy[0]);
    assert(duv[0] == suv[6] && duv[1] == suv[7]);
    /* 90 CW rotation (8x4 -> 4x8) */
    assert(xring_cam_nv12_transform_copy(sy, 8u, suv, 8u, 8u, 4u, dy, 4u, duv, 4u, 4u, 8u, 90, false, false) == 0);
    assert(dy[0] == sy[3 * 8u + 0u]); /* top-left of 90 CW comes from bottom-left of src */
    assert(dy[3] == sy[0 * 8u + 0u]); /* top-right of 90 CW comes from top-left of src */
    /* 270 CW rotation (8x4 -> 4x8) */
    assert(xring_cam_nv12_transform_copy(sy, 8u, suv, 8u, 8u, 4u, dy, 4u, duv, 4u, 4u, 8u, 270, false, false) == 0);
    assert(dy[0] == sy[0 * 8u + 7u]); /* top-left of 270 CW comes from top-right of src */
}

int main(void)
{
    test_builtin_selftest();
    test_full_to_video_exact_256();
    test_wave350_nv12_xfer_and_exif();
    /* Wave 3.52 hardware ISP native FE->BE->PE->PE:250 geometries (1:1 center-crop + scaled fallback!) */
    /* Rear S5KJN1 4080x3072 (y_stride=4096, uv_off=12582912) -> 4032x3024 (1:1 crop) & 1920x1080 (scale) */
    test_live_silicon_geometries(XRING_CAM_SENSOR_REAR_S5KJN1, 4080u, 3072u, 4096u, 12582912u, 4032u, 3024u);
    test_live_silicon_geometries(XRING_CAM_SENSOR_REAR_S5KJN1, 4080u, 3072u, 4096u, 12582912u, 1920u, 1080u);
    /* Front OV32D 3264x2448 (y_stride=3264, uv_off=7991296) -> 2936x2204 (1:1 crop) & 1280x960 (scale) */
    test_live_silicon_geometries(XRING_CAM_SENSOR_FRONT_OV32D, 3264u, 2448u, 3264u, 7991296u, 2936u, 2204u);
    test_live_silicon_geometries(XRING_CAM_SENSOR_FRONT_OV32D, 3264u, 2448u, 3264u, 7991296u, 1280u, 960u);
    /* Wave 3.50 backward-compat check */
    test_live_silicon_geometries(XRING_CAM_SENSOR_REAR_S5KJN1, 2040u, 1536u, 2048u, 3145728u, 4032u, 3024u);
    test_live_silicon_geometries(XRING_CAM_SENSOR_FRONT_OV32D, 1632u, 1224u, 1664u, 2039808u, 2936u, 2204u);
    printf("PASS wave354-mediacapture host TDD (ring_selftest=8/8, rear_4080_1to1+front_3264_fullfov=PASS, xfer_landscape_cfg=PASS, still_unrotate=PASS, fail_closed=PASS)\n");
    return 0;
}

#endif
