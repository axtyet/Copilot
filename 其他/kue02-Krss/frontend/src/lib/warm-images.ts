/**
 * 50-2：把正文里的头几张图「warm」进后端代理缓存。
 *
 * 为什么要有它：正文图片都走 `/api/proxy/image/...` 出网取一遍，而代理原来**没有
 * 服务端缓存**（实测同一张图连取三遍 0.708 / 0.967 / 0.669 s，一遍都不快）。
 * 现在后端会落盘，但第一次仍要出网 —— 预载时顺手把前几张取一遍，
 * 用户点开时这几张就是毫秒级。
 *
 * 预载请求统一走 `proxy-image-scheduler` 的低优先级队列：不与正在渲染的图片抢并发槽位，
 * 也不能绕过同一并发池把 6 个浏览器连接占满。
 */

import { extractImagesFromHtml } from "./extract-images";
import { getProxiedImageUrl } from "./image-proxy";
import { API_BASE_URL } from "./server-url";
import { scheduleProxyImage } from "./proxy-image-scheduler";

/** 默认 warm 几张：够盖住首屏，又不会为了用户可能不看的内容狂拉流量 */
export const DEFAULT_WARM_IMAGE_COUNT = 3;

export function warmEntryImages(
  content: string | null | undefined,
  articleUrl: string | undefined,
  limit: number = DEFAULT_WARM_IMAGE_COUNT,
  signal?: AbortSignal,
): void {
  if (!content || limit <= 0) return;
  if (typeof Image === "undefined") return; // 非浏览器环境（测试/SSR）直接跳过
  // App 里 `new Image()` 带不了 Authorization，预载只会 401；真正渲染时再按需取
  if (API_BASE_URL) return;

  let urls: string[];
  try {
    urls = extractImagesFromHtml(content);
  } catch {
    return;
  }

  for (const url of urls.slice(0, limit)) {
    const src = getProxiedImageUrl(url, articleUrl);
    if (!src || src.startsWith("data:")) continue;
    // 低优先级预热：排在渲染图片之后，共用同一并发池
    void scheduleProxyImage(src, { priority: "low", signal });
  }
}
