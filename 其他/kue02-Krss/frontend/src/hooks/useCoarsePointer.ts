import { useEffect, useState } from "react";

/**
 * 是否是「触屏 / 无悬停」设备（手机、平板）。
 * 这类设备没有 hover，HeroUI Tooltip 的悬浮不会触发，需改用点击弹出（Popover）。
 *
 * 单独放一个模块：`settings-primitives.tsx` / 关于页只导出组件，react-refresh
 * 不喜欢同一文件里既导出组件又导出别的东西。
 */
export function useCoarsePointer(): boolean {
  const [coarse, setCoarse] = useState<boolean>(() => {
    if (typeof window === "undefined" || typeof window.matchMedia !== "function") {
      return false;
    }
    return (
      window.matchMedia("(hover: none)").matches ||
      window.matchMedia("(pointer: coarse)").matches
    );
  });
  useEffect(() => {
    if (typeof window === "undefined" || typeof window.matchMedia !== "function") {
      return;
    }
    const hoverNone = window.matchMedia("(hover: none)");
    const coarsePointer = window.matchMedia("(pointer: coarse)");
    const update = () => setCoarse(hoverNone.matches || coarsePointer.matches);
    hoverNone.addEventListener?.("change", update);
    coarsePointer.addEventListener?.("change", update);
    return () => {
      hoverNone.removeEventListener?.("change", update);
      coarsePointer.removeEventListener?.("change", update);
    };
  }, []);
  return coarse;
}
