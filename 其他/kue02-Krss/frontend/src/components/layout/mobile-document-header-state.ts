import { useSyncExternalStore } from "react";

/**
 * 移动端文档顶栏（`MobileDocumentHeader`）的收起状态，供 portal 到 body 的
 * `MobilePullToRefresh` 同步位移。
 *
 * 为什么需要共享状态：下拉刷新进度条是 `position: fixed` 且 portal 在 body 下，
 * 不参与顶栏的 `-translate-y-full`；顶栏因「正文内联阅读向下滚动」收起后，
 * 进度条若继续停在 `top: calc(2.75rem + safe-area)` 就会悬在屏幕中段。
 *
 * 所有启用的 `MobileDocumentHeader` 实例按 id 注册自己的 hidden 状态；
 * 只要有一个处于收起态（同一时刻通常只有一个列表顶栏），进度条就一起滑到视口顶部，
 * 展开时回位。无 React 树层级依赖，任何视图只要用 `MobileDocumentHeader` 就自动生效。
 */
type Listener = () => void;

const hiddenHeaderIds = new Set<string>();
const listeners = new Set<Listener>();

function emit(): void {
  for (const listener of listeners) listener();
}

export function setMobileDocumentHeaderHidden(id: string, hidden: boolean): void {
  const wasHidden = hiddenHeaderIds.has(id);
  if (hidden === wasHidden) return;
  if (hidden) hiddenHeaderIds.add(id);
  else hiddenHeaderIds.delete(id);
  emit();
}

export function isAnyMobileDocumentHeaderHidden(): boolean {
  return hiddenHeaderIds.size > 0;
}

function subscribe(listener: Listener): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/** 是否有列表文档顶栏处于收起态（供 `MobilePullToRefresh` 跟随位移）。 */
export function useMobileDocumentHeaderHidden(): boolean {
  return useSyncExternalStore(
    subscribe,
    isAnyMobileDocumentHeaderHidden,
    () => false,
  );
}

/** 测试隔离用：清空全部注册（真实代码只在卸载时逐个注销）。 */
export function resetMobileDocumentHeaderStateForTests(): void {
  if (hiddenHeaderIds.size === 0) return;
  hiddenHeaderIds.clear();
  emit();
}