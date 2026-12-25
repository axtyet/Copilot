import { useSyncExternalStore } from "react";

export type MobileEntrySwitchDirection = "previous" | "next";

/**
 * 移动端正文「页边预览」松手换文章时，由预览组件先写入方向，App 的切换层再按同方向做推入推演。
 *
 * 放在模块级而不是 App state：触摸手势的回调发生在原生事件里，写入方向与 `selectEntry`
 * 往往在同一帧批量提交；若靠 props 逐层下发，退场块会拿到上一帧的旧方向。
 */
let direction: MobileEntrySwitchDirection = "next";
const listeners = new Set<() => void>();

export function setMobileEntrySwitchDirection(
  next: MobileEntrySwitchDirection,
): void {
  if (direction === next) return;
  direction = next;
  for (const listener of listeners) listener();
}

export function getMobileEntrySwitchDirection(): MobileEntrySwitchDirection {
  return direction;
}

function subscribe(listener: () => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

export function useMobileEntrySwitchDirection(): MobileEntrySwitchDirection {
  return useSyncExternalStore(
    subscribe,
    getMobileEntrySwitchDirection,
    getMobileEntrySwitchDirection,
  );
}