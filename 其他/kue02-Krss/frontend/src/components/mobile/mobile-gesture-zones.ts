/**
 * 移动端详情页横向手势分区（按起手 localX 判定）：
 * - 左 15% 屏宽：「右滑起手、跟手拖动返回」区（左滑按系统语义忽略；跟手右移露出下层列表，
 *   可拖回取消回弹，松手过约 1/3 屏宽或短距离快速轻扫才提交关闭）；
 * - 右 85% 屏宽：负责「左右滑动切上下篇」（左滑下一篇、右滑上一篇）与页边预览（上下拉切篇）。
 *
 * `MobileEntryPager` 与 `MobileEntryEdgePeek` 共用这套常量与判定，避免两边分区不一致。
 */
export const MOBILE_BACK_ZONE_RATIO = 0.15;
export const MOBILE_SWITCH_ZONE_RATIO = 0.85;

export type MobileGestureZone = "back" | "switch";

export interface MobileGestureViewport {
  /** 手势容器在视口中的左边界（clientX 为 0 时的 localX 偏移） */
  left: number;
  /** 手势容器宽度（屏宽） */
  width: number;
}

/** 量取手势容器当前视口；clientWidth / rect 取不到时退回 window.innerWidth（再退 375）。 */
export function measureMobileGestureViewport(
  element: HTMLElement | null,
): MobileGestureViewport {
  const rect = element?.getBoundingClientRect();
  const fallbackWidth =
    typeof window !== "undefined" ? window.innerWidth : 0;
  const width =
    element?.clientWidth || rect?.width || fallbackWidth || 375;
  return { left: rect?.left ?? 0, width };
}

/**
 * 按容器内 localX 判定分区：`localX < width * 15%` 为返回区，其余（右侧 85%）为切篇区。
 * 非正宽度时保守归到切篇区，避免异常视口把普通滑动误判成返回。
 */
export function getMobileGestureZone(
  localX: number,
  viewportWidth: number,
): MobileGestureZone {
  if (!(viewportWidth > 0)) return "switch";
  return localX < viewportWidth * MOBILE_BACK_ZONE_RATIO ? "back" : "switch";
}

/** 由 clientX 与容器视口直接判定分区（pager / EdgePeek 共用的完整入口）。
 *  `backZoneEnabled=false`（非文章正文页不提供跟手返回）时全宽都归切篇区，
 *  滑动切篇在所有正文里都能从任意位置起手。 */
export function getMobileGestureZoneAt(
  clientX: number,
  viewport: MobileGestureViewport,
  backZoneEnabled = true,
): MobileGestureZone {
  if (!backZoneEnabled) return "switch";
  return getMobileGestureZone(clientX - viewport.left, viewport.width);
}
