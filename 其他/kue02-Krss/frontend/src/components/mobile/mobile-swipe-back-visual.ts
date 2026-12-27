const SWIPE_BACK_SETTLE_EASE = "cubic-bezier(0.22, 0.61, 0.36, 1)";

/**
 * 应用内左 15% 跟手返回的详情 section 视觉控制：
 * - offset 为数值：按 1:1/收尾位移平移详情层，露出下方保持挂载的列表页；
 * - offset 为 null：清空全部内联样式（跟手取消、回弹结束、提交完成或卸载清理）。
 */
export function applyMobileSwipeBackVisual(
  section: HTMLElement | null,
  offset: number | null,
  durationMs = 0,
): void {
  if (!section) return;
  if (offset === null) {
    section.style.transition = "";
    section.style.transform = "";
    section.style.willChange = "";
    return;
  }
  section.style.willChange = "transform";
  section.style.transition =
    durationMs > 0
      ? `transform ${durationMs}ms ${SWIPE_BACK_SETTLE_EASE}`
      : "none";
  section.style.transform = `translate3d(${offset}px, 0, 0)`;
}