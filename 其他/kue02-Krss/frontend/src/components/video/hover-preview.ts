/**
 * 视频卡「混合悬停预览」的公共口径。
 *
 * 与正文播放器（article-video-player.tsx）保持同一套设备判定：
 * 只有「hover: hover + pointer: fine」且没有开启「减少动态效果」的设备才做悬停预览。
 * 这几个符号在 article-video-player 里是模块私有的，这里按其口径复刻一份给视频网格用。
 */

/** 悬停后延迟起播的毫秒数（与正文播放器一致）。 */
export const HOVER_DELAY_MS = 120;

function mediaMatches(query: string, fallback: boolean): boolean {
  if (typeof window === "undefined" || typeof window.matchMedia !== "function") {
    return fallback;
  }
  return window.matchMedia(query).matches;
}

/** 设备是否适合做悬停预览（复用 article-video-player 的 canHoverPreview 同口径）。 */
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
