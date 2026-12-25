import { useEffect, useSyncExternalStore } from "react";

import { listFonts } from "@/api";
import {
  buildLocalFontFaceCss,
  getLocalFonts,
  setLocalFonts,
  subscribeLocalFonts,
  type LocalFontInfo,
} from "@/lib/reading-fonts";

/**
 * 自托管字体：拉取 /api/fonts，登记到 reading-fonts 的模块级表，并把 @font-face
 * 注入一个单例 <style>。多个组件同时用不会重复请求（模块级 inflight 去重）。
 */

let inflight: Promise<void> | null = null;
const STYLE_ID = "krss-local-fonts";

function applyFontFace(fonts: LocalFontInfo[]): void {
  const existing = document.getElementById(STYLE_ID) as HTMLStyleElement | null;
  const css = buildLocalFontFaceCss(fonts);
  if (!css) {
    existing?.remove();
    return;
  }
  const el = existing ?? document.createElement("style");
  el.id = STYLE_ID;
  el.textContent = css;
  if (!el.isConnected) document.head.appendChild(el);
}

async function load(): Promise<void> {
  if (inflight) return inflight;
  inflight = (async () => {
    try {
      const fonts = await listFonts();
      const infos: LocalFontInfo[] = fonts.map((font) => ({
        id: font.id,
        name: font.name,
        format: font.format,
        size: font.size,
        url: font.url,
      }));
      setLocalFonts(infos);
      applyFontFace(infos);
    } catch {
      // 未登录 / 网络失败：静默忽略，阅读与内置字体照常工作。
    } finally {
      inflight = null;
    }
  })();
  return inflight;
}

/** 上传 / 删除字体后强制重新拉取并刷新 @font-face。 */
export async function reloadLocalFonts(): Promise<void> {
  await load();
}

/** 订阅自托管字体列表；首次挂载时触发一次加载。 */
export function useLocalFonts(): LocalFontInfo[] {
  const fonts = useSyncExternalStore(
    subscribeLocalFonts,
    getLocalFonts,
    getLocalFonts,
  );
  useEffect(() => {
    void load();
  }, []);
  return fonts;
}
