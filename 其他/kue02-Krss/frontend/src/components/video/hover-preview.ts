/**
 * 视频卡「混合悬停预览」的公共口径。
 *
 * 只用于列表卡片缩略图（VideoCard）；详情 / 正文内嵌播放器（article-video-player.tsx）
 * 已取消悬停自动预览，只保留显式点击播放。
 * 只有「hover: hover + pointer: fine」且没有开启「减少动态效果」的设备才做悬停预览。
 */

/** 悬停后延迟起播的毫秒数（防鼠标扫过偷跑流量）。 */
export const HOVER_DELAY_MS = 120;

function mediaMatches(query: string, fallback: boolean): boolean {
  if (typeof window === "undefined" || typeof window.matchMedia !== "function") {
    return fallback;
  }
  return window.matchMedia(query).matches;
}

/** 设备是否适合做悬停预览（列表卡片缩略图专用）。 */
export function canHoverPreview(): boolean {
  const hoverFine = mediaMatches("(hover: hover) and (pointer: fine)", false);
  const reduceMotion = mediaMatches("(prefers-reduced-motion: reduce)", false);
  return hoverFine && !reduceMotion;
}

/**
 * 静音起播。浏览器可能因自动播放策略 / 页面不可见拒绝 play()，
 * 这里静默吞掉 Promise 拒绝即可，不影响后续交互。
 */
export function startMutedPreview(video: HTMLVideoElement | null): void {
  if (!video) return;
  video.muted = true;
  const result = video.play();
  if (result && typeof result.catch === "function") {
    result.catch(() => undefined);
  }
}
