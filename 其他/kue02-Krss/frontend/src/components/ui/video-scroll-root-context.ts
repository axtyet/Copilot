import { createContext, useContext } from "react";

/**
 * 内嵌视频 IntersectionObserver 的滚动根提供方。
 *
 * 列表的真实滚动容器由 `scrollSurface`（entry-list/scroll-surface.ts）持有；
 * 内嵌视频节点位于条目卡片深层，靠向上 walk-up 找 `overflow-y: auto/scroll`
 * 祖先可能与真实滚容器不一致。列表宿主（EntryList）通过本 Context 把
 * `getIntersectionRoot` 传下来；拿不到时内嵌宿主再回退到最近滚动祖先兜底。
 */
export interface VideoScrollRoot {
  getIntersectionRoot: () => HTMLElement | null;
}

export const VideoScrollRootContext = createContext<VideoScrollRoot | null>(null);

/** 读取当前列表提供的滚动根；不在列表宿主子树内时为 null。 */
export function useVideoScrollRoot(): VideoScrollRoot | null {
  return useContext(VideoScrollRootContext);
}
