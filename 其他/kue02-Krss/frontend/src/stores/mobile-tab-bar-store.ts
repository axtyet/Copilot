import { useSyncExternalStore } from "react";

/**
 * 移动端底部内容类型 tab 栏的显隐状态（issue #13）。
 * 迷你播放条要跟着它一起动：tab 收起时滑到底部，tab 回来时被顶回 tab 上方。
 * 状态放在极小的模块 store 里，避免 App / MiniPodcastPlayer 为了这个布尔值整树重渲染。
 */
let hidden = false;
const listeners = new Set<() => void>();

export function setMobileTabBarHidden(next: boolean) {
  if (hidden === next) return;
  hidden = next;
  for (const listener of listeners) listener();
}

export function getMobileTabBarHidden() {
  return hidden;
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

export function useMobileTabBarHidden() {
  return useSyncExternalStore(
    subscribe,
    getMobileTabBarHidden,
    () => false,
  );
}