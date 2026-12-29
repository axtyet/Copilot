import { useEffect, useRef } from "react";
import { useQueryClient } from "@tanstack/react-query";
import {
  shouldTriggerOnWindowEvent,
  triggerSyncSourceFeedsMetadata,
} from "@/lib/sync-source-metadata";

/**
 * 页面回到前台（窗口 focus / tab 从 hidden 切回 visible）时补一次轻量元数据同步。
 *
 * 挂载一次：只挂 `window` focus 与 `document` visibilitychange 监听 + 清理，不建前台
 * 定时器；30s 节流（距上次触发或上次 feeds 刷新），hidden 不触发，失败静默不 toast。
 */
export function useSyncSourceMetadataWatcher(): void {
  const queryClient = useQueryClient();
  const lastTriggerAtRef = useRef(0);

  useEffect(() => {
    const onWindowEvent = () => {
      const now = Date.now();
      if (!shouldTriggerOnWindowEvent(queryClient, lastTriggerAtRef.current, now)) {
        return;
      }
      lastTriggerAtRef.current = now;
      // 单飞在 lib 内复用同一 promise；失败 / 跳过都不向外抛
      void triggerSyncSourceFeedsMetadata(queryClient);
    };
    window.addEventListener("focus", onWindowEvent);
    document.addEventListener("visibilitychange", onWindowEvent);
    return () => {
      window.removeEventListener("focus", onWindowEvent);
      document.removeEventListener("visibilitychange", onWindowEvent);
    };
  }, [queryClient]);
}
