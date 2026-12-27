import { useEffect, useState } from "react";

const COARSE_POINTER_QUERY = "(pointer: coarse)";

/**
 * 触屏设备（`pointer: coarse`）。jsdom / SSR 没有 matchMedia ⇒ false（桌面行为）。
 *
 * 单独放一个模块：`PluginModal.tsx` 只导出组件，react-refresh 不喜欢同一文件里
 * 既导出组件又导出别的东西。
 */
export function useCoarsePointer(): boolean {
  const [coarse, setCoarse] = useState(false);
  useEffect(() => {
    if (typeof window === "undefined" || typeof window.matchMedia !== "function") return;
    const query = window.matchMedia(COARSE_POINTER_QUERY);
    const update = () => setCoarse(query.matches);
    update();
    query.addEventListener?.("change", update);
    return () => query.removeEventListener?.("change", update);
  }, []);
  return coarse;
}
