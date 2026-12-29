import { createContext, useContext } from "react";

export interface MobileEntryPagerController {
  /**
   * 请求切到相邻篇（页边预览松手时调用）。
   * 已接管返回 true（含播放转场动画后 selectEntry）；无目标返回 false。
   */
  requestSiblingSwitch: (direction: "previous" | "next") => boolean;
  /**
   * 是否正处于「已松手提交切换、等待新页激活」的转场窗口。
   * 当前页据此立刻停掉 5 秒已读倒计时（滑走动作本身即停），新页开始新的计时；
   * 同时转场期间轨道禁点、不挂载页边预览。
   */
  switching?: boolean;
  /**
   * 详情页是否处于展示态（对应 pager 的 `active`）。关闭详情后的离场动画期间正文
   * 仍挂载，此值为 false：倒计时立即停止并隐藏，但滑入标记不会降级，避免误触发
   * “打开即已读”。不在 pager 内时缺省视为 true。
   */
  detailActive?: boolean;
  /**
   * 当前页是否启用左 15% 跟手返回区。仅文章视图正文页传 onBack 时为 true；
   * 其他视图正文全宽都归滑动切篇区（页边预览同样不再让出左 15%）。
   */
  backZoneActive?: boolean;
}

export const MobileEntryPagerContext =
  createContext<MobileEntryPagerController | null>(null);

/** 读取外层左右滑动 pager 的控制器；不在 pager 内（推荐详情 / 单测旧路径）返回 null。 */
export function useMobileEntryPager(): MobileEntryPagerController | null {
  return useContext(MobileEntryPagerContext);
}