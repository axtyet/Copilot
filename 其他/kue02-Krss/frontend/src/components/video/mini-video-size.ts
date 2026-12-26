/**
 * 视频悬浮小窗的尺寸与位置（桌面 / 移动共用，持久化到 localStorage）。
 *
 * 2026-12-26 第三轮：去掉 sm / md / lg 档位与放大缩小按钮，改为：
 * - 尺寸：自由宽度（px），高度随 16:9 画面 + 进度条 + 控制条自然增长；
 *   上下限受视口约束（最小 150px，最大 560px 且不超过 `100vw - 16px`）。
 * - 位置：视口内自由 `{ x, y }`（left / top 像素）；`null` 表示默认停靠右下角
 *   （移动端在底栏 / 播客条之上，桌面端在右下角）。
 * - 两者都存在同一个 localStorage key，非法 / 存储不可用时回退默认。
 */
export interface MiniVideoPosition {
  x: number;
  y: number;
}

export interface MiniVideoSize {
  width: number;
  height: number;
}

export interface MiniVideoBounds {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

export interface MiniVideoLayout {
  width: number;
  position: MiniVideoPosition | null;
}

export const MINI_VIDEO_LAYOUT_STORAGE_KEY = "krss.video.mini.layout";

export const MINI_VIDEO_MIN_WIDTH = 150;
export const MINI_VIDEO_MAX_WIDTH = 560;
export const MINI_VIDEO_VIEWPORT_PADDING = 16;

/** 画面 16:9（宽高比 9 / 16），小窗高度 = 宽度 * 9/16 + 进度条/控制条固有高度。 */
export const MINI_VIDEO_VIDEO_RATIO = 9 / 16;

/** 首次打开的默认宽度：移动手机 180、小平板 240、桌面 280（沿用上一轮各断点的 md 档）。 */
export function getDefaultMiniVideoWidth(viewportWidth: number): number {
  if (viewportWidth < 640) return 180;
  if (viewportWidth < 768) return 240;
  return 280;
}

/** 宽度夹紧：不小于最小宽度、不超出最大宽度，且左右各留 8px 不贴视口边。 */
export function clampMiniVideoWidth(
  width: number,
  viewportWidth: number,
): number {
  const viewportMax = Math.max(
    MINI_VIDEO_MIN_WIDTH,
    viewportWidth - MINI_VIDEO_VIEWPORT_PADDING,
  );
  const max = Math.min(MINI_VIDEO_MAX_WIDTH, viewportMax);
  const safe = Number.isFinite(width) ? width : getDefaultMiniVideoWidth(viewportWidth);
  return Math.round(Math.min(max, Math.max(MINI_VIDEO_MIN_WIDTH, safe)));
}

/** 位置夹紧在小窗允许的视口安全区内（不遮底栏 / 播客条的上界由 bounds.bottom 传入）。 */
export function clampMiniVideoPosition(
  position: MiniVideoPosition,
  size: MiniVideoSize,
  bounds: MiniVideoBounds,
): MiniVideoPosition {
  const maxX = Math.max(bounds.left, bounds.right - size.width);
  const maxY = Math.max(bounds.top, bounds.bottom - size.height);
  return {
    x: Math.round(Math.min(maxX, Math.max(bounds.left, position.x))),
    y: Math.round(Math.min(maxY, Math.max(bounds.top, position.y))),
  };
}

function isFiniteNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}

/** 读取布局；缺失、非法或存储异常时回退默认（{默认宽度, null 位置}）。 */
export function readMiniVideoLayout(viewportWidth: number): MiniVideoLayout {
  const fallback: MiniVideoLayout = {
    width: clampMiniVideoWidth(getDefaultMiniVideoWidth(viewportWidth), viewportWidth),
    position: null,
  };
  try {
    const raw = window.localStorage.getItem(MINI_VIDEO_LAYOUT_STORAGE_KEY);
    if (!raw) return fallback;
    const parsed: unknown = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object") return fallback;
    const record = parsed as Record<string, unknown>;
    const width = isFiniteNumber(record.width)
      ? clampMiniVideoWidth(record.width, viewportWidth)
      : fallback.width;
    let position: MiniVideoPosition | null = null;
    const pos = record.position;
    if (pos && typeof pos === "object") {
      const p = pos as Record<string, unknown>;
      if (isFiniteNumber(p.x) && isFiniteNumber(p.y)) {
        position = { x: Math.round(p.x), y: Math.round(p.y) };
      }
    }
    return { width, position };
  } catch {
    // 隐私模式 / 损坏的 JSON：回退默认布局
    return fallback;
  }
}

export function writeMiniVideoLayout(layout: MiniVideoLayout): void {
  try {
    const payload: MiniVideoLayout = {
      width: Math.round(layout.width),
      position: layout.position
        ? { x: Math.round(layout.position.x), y: Math.round(layout.position.y) }
        : null,
    };
    window.localStorage.setItem(
      MINI_VIDEO_LAYOUT_STORAGE_KEY,
      JSON.stringify(payload),
    );
  } catch {
    // 写不进去不阻塞拖拽 / 缩放
  }
}