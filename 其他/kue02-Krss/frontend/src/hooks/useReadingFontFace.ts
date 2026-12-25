import { useId, useLayoutEffect } from "react";
import {
  resolveReadingFontPair,
  type LocalFontInfo,
} from "@/lib/reading-fonts";
import { useLocalFonts } from "@/hooks/useLocalFonts";

/** 仅承载「分体中文字体别名 @font-face」的共享样式节点（与正文规则表分开，互不覆盖）。 */
const STYLE_ID = "krss-reading-font-faces";

/**
 * 多个列表卡片会同时渲染同一份别名 face，用 id 注册表去重并支持卸载清理，
 * 避免后挂载/卸载的卡片把仍在使用中的 face 样式整段删掉。
 */
const registeredFaces = new Map<string, string>();

function localFontsKey(fonts: readonly LocalFontInfo[]): unknown[][] {
  return fonts.map((font) => [font.id, font.name, font.url, font.format]);
}

function syncFontFaceNode(): void {
  const css = Array.from(new Set(registeredFaces.values())).join("\n");
  let node = document.getElementById(STYLE_ID) as HTMLStyleElement | null;
  if (!css) {
    node?.remove();
    return;
  }
  if (!node) {
    node = document.createElement("style");
    node.id = STYLE_ID;
    document.head.appendChild(node);
  }
  if (node.textContent !== css) node.textContent = css;
}

/**
 * 把中英分体字体需要的别名 @font-face 注入全局。
 * 列表卡片内展开的正文（EntryListItem）用到了别名 family，但不会挂载 ArticleProse，
 * 所以需要在卡片渲染时独立注入，否则中文会回退到英文栈里的兜底字体。
 */
export function useReadingFontFace(
  latin: string | undefined,
  cjk: string | undefined,
): void {
  const id = useId();
  const localFonts = useLocalFonts();
  const key = JSON.stringify([latin, cjk, localFontsKey(localFonts)]);

  useLayoutEffect(() => {
    const [nextLatin, nextCjk] = JSON.parse(key) as [
      string | undefined,
      string | undefined,
      unknown,
    ];
    const css = resolveReadingFontPair(nextLatin, nextCjk)?.fontFaceCss;
    if (css) registeredFaces.set(id, css);
    else registeredFaces.delete(id);
    syncFontFaceNode();
    return () => {
      registeredFaces.delete(id);
      syncFontFaceNode();
    };
  }, [id, key]);
}
