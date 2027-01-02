/*
 * This file is part of mpv.
 *
 * mpv is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * mpv is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with mpv.  If not, see <http://www.gnu.org/licenses/>.
 */

/*
 * MoltenVK backend for Kazumi (LinkPass888/Kazumi-Swift), adapted for
 * mpv v0.42.0 / MPVKit 1.1.1.
 *
 * Based on mpv's video/out/vulkan/context_moltenvk.m (as added by MPVKit's
 * 0001-player-add-moltenvk-context.patch) and the VOCTRL_CHECK_EVENTS /
 * VO_EVENT_RESIZE viewport-refresh approach from lonzzi/expo-mpv
 * (ios/context_moltenvk.m.inc, ios/fix-moltenvk-resize.py).
 *
 * MPVKit's stock MoltenVK backend returns VO_NOTIMPL for every control
 * request, so a surface resize never reaches mpv's VO and the viewport stays
 * at its initial size until something recreates the video output. This
 * version keeps the layer size in sync on the VO thread and wakes a paused
 * VO through a notification posted by MPVMetalLayer (KazumiMetalDrawableSizeDidChange).
 */

#include <CoreGraphics/CoreGraphics.h>
#include <QuartzCore/CAMetalLayer.h>
#import <Foundation/Foundation.h>
#define VK_USE_PLATFORM_METAL_EXT
#include <vulkan/vulkan.h>

#include "common.h"
#include "context.h"
#include "utils.h"

// Compiled against the exact mpv v0.42.0 headers. Fail at compile time if a
// header layout drifts. Compared with mpv v0.41.0, mp_vo_opts gained
// `wayland_session` before WinID, so WinID moved from 288 to 296.
_Static_assert(sizeof(void *) == 8, "Expected a 64-bit target");
_Static_assert(offsetof(struct ra_ctx, priv) == 80, "ra_ctx ABI changed");
_Static_assert(sizeof(struct mpvk_ctx) == 48, "mpvk_ctx ABI changed");
_Static_assert(offsetof(struct vo, opts) == 224, "vo ABI changed");
_Static_assert(offsetof(struct mp_vo_opts, WinID) == 296, "vo options ABI changed");

// Used by patch-moltenvk-resize.py to recognise patched archives.
const unsigned int kazumi_moltenvk_resize_v1 __attribute__((used)) = 1;

static NSString *const kazumi_drawable_size_notification =
    @"KazumiMetalDrawableSizeDidChange";

// A paused VO can sleep until its next timed wakeup. Wake it as soon as UIKit
// or MoltenVK changes the surface instead of waiting for the next poll.
// CAMetalLayer.drawableSize has no KVO, so MPVMetalLayer posts this notification
// after it actually changes the value. Teardown clears the vo pointer under the
// same lock as the callback so a late notification cannot reach a destroyed vo.
@interface KazumiMetalSizeObserver : NSObject {
    CAMetalLayer *_layer;
    struct vo *_vo;
}
- (instancetype)initWithLayer:(CAMetalLayer *)layer output:(struct vo *)vo;
- (void)invalidate;
@end

@implementation KazumiMetalSizeObserver

- (instancetype)initWithLayer:(CAMetalLayer *)layer output:(struct vo *)vo
{
    self = [super init];
    if (self) {
        _layer = [layer retain];
        _vo = vo;
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(surfaceSizeDidChange:)
            name:kazumi_drawable_size_notification object:layer];
    }
    return self;
}

- (void)surfaceSizeDidChange:(NSNotification *)notification
{
    (void)notification;
    @synchronized(self) {
        if (_vo)
            vo_wakeup(_vo);
    }
}

- (void)invalidate
{
    CAMetalLayer *layer = nil;
    @synchronized(self) {
        _vo = NULL;
        layer = _layer;
        _layer = nil;
    }
    // Do not unregister while holding the callback lock: a notification may
    // already be in flight and waiting for that lock.
    if (layer) {
        [[NSNotificationCenter defaultCenter] removeObserver:self
            name:kazumi_drawable_size_notification object:layer];
        [layer release];
    }
}

- (void)dealloc
{
    [self invalidate];
    [super dealloc];
}

@end

struct priv {
    struct mpvk_ctx vk;
    CAMetalLayer *layer;
    KazumiMetalSizeObserver *size_observer;
    // Last layer drawable size handed to ra_vk_ctx_resize(). Kept separately
    // from vo->dwidth/dheight because libplacebo may adjust the swapchain size
    // written back to those fields.
    int reported_width;
    int reported_height;
};

static void moltenvk_uninit(struct ra_ctx *ctx)
{
    struct priv *p = ctx->priv;
    if (!p)
        return;
    [p->size_observer invalidate];
    [p->size_observer release];
    p->size_observer = nil;
    ra_vk_ctx_uninit(ctx);
    mpvk_uninit(&p->vk);
}

static bool moltenvk_init(struct ra_ctx *ctx)
{
    struct priv *p = ctx->priv = talloc_zero(ctx, struct priv);
    struct mpvk_ctx *vk = &p->vk;
    int msgl = ctx->opts.probing ? MSGL_V : MSGL_ERR;

    if (ctx->vo->opts->WinID == -1) {
        MP_MSG(ctx, msgl, "WinID missing\n");
        goto fail;
    }

    if (!mpvk_init(vk, ctx, VK_EXT_METAL_SURFACE_EXTENSION_NAME))
        goto fail;

    p->layer = (__bridge CAMetalLayer *)(intptr_t)ctx->vo->opts->WinID;
    VkMetalSurfaceCreateInfoEXT info = {
         .sType = VK_STRUCTURE_TYPE_METAL_SURFACE_CREATE_INFO_EXT,
         .pLayer = p->layer,
    };

    struct ra_ctx_params params = {0};

    VkInstance inst = vk->vkinst->instance;
    VkResult res = vkCreateMetalSurfaceEXT(inst, &info, NULL, &vk->surface);
    if (res != VK_SUCCESS) {
        MP_MSG(ctx, msgl, "Failed creating MoltenVK surface\n");
        goto fail;
    }

    if (!ra_vk_ctx_init(ctx, vk, params, VK_PRESENT_MODE_FIFO_KHR))
        goto fail;

    p->size_observer = [[KazumiMetalSizeObserver alloc]
                        initWithLayer:p->layer output:ctx->vo];
    return true;

fail:
    moltenvk_uninit(ctx);
    return false;
}

static bool moltenvk_reconfig(struct ra_ctx *ctx)
{
    struct priv *p = ctx->priv;
    CGSize s = p->layer.drawableSize;
    int width = (int)s.width;
    int height = (int)s.height;
    // The view may still be laid out at zero size when the VO is first
    // configured. Give the swapchain a valid 1x1 placeholder; the first real
    // drawableSize change arrives through moltenvk_control().
    if (width < 1)
        width = 1;
    if (height < 1)
        height = 1;
    if (!ra_vk_ctx_resize(ctx, width, height))
        return false;
    p->reported_width = width;
    p->reported_height = height;
    return true;
}

static int moltenvk_control(struct ra_ctx *ctx, int *events, int request, void *arg)
{
    (void)arg;
    if (request != VOCTRL_CHECK_EVENTS)
        return VO_NOTIMPL;

    // CAMetalLayer changes size outside mpv's control. Reconcile on the VO
    // thread so the swapchain, viewport and rendered frame stay synchronized;
    // the size observer wakes a paused VO. No VO rebuild or source reload.
    struct priv *p = ctx->priv;
    CGSize s = p->layer.drawableSize;
    int width = (int)s.width;
    int height = (int)s.height;
    if (width > 1 && height > 1 &&
        (width != p->reported_width || height != p->reported_height)) {
        int previous_width = ctx->vo->dwidth;
        int previous_height = ctx->vo->dheight;
        if (ra_vk_ctx_resize(ctx, width, height)) {
            p->reported_width = width;
            p->reported_height = height;
            *events |= VO_EVENT_RESIZE | VO_EVENT_EXPOSE;
        } else {
            // ra_vk_ctx_resize overwrites dwidth/dheight even on failure.
            // Restore them so the next event check retries this resize.
            ctx->vo->dwidth = previous_width;
            ctx->vo->dheight = previous_height;
        }
    }
    return VO_TRUE;
}

const struct ra_ctx_fns ra_ctx_vulkan_moltenvk = {
    .type           = "vulkan",
    .name           = "moltenvk",
    .reconfig       = moltenvk_reconfig,
    .control        = moltenvk_control,
    .init           = moltenvk_init,
    .uninit         = moltenvk_uninit,
};
