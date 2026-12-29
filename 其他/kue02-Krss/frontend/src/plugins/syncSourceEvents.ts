/**
 * 同步源托管状态变化的宿主内部通知。
 *
 * 单条转换入口挂在订阅右键菜单（App 顶层 `ConvertToLocalDialogHost`），
 * 而托管数量/状态卡片挂在设置页（`SyncSourcePluginSection`）；两者不在同一子树，
 * 转换成功后用这里通知已挂载的卡片重新拉取托管数量，避免卡片数量停留在旧值。
 * 批量入口在卡片内部，自己会刷新；其它同步源能力后续也可复用。
 */
type Listener = () => void;

const listeners = new Set<Listener>();

export function notifySyncSourceManagedChanged(): void {
  for (const listener of [...listeners]) {
    listener();
  }
}

export function subscribeSyncSourceManagedChanged(listener: Listener): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}
