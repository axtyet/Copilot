import { useLayoutEffect } from "react";
import {
  readingStyleToCss,
  type ReadingStyleSettings,
} from "@/lib/reading-style";
import {
  resolveReadingFontPair,
  resolveReadingFontStack,
} from "@/lib/reading-fonts";
import { useLocalFonts } from "@/hooks/useLocalFonts";

/** 注入到 <head> 的按角色样式表节点 id（单例，重复调用就地更新）。 */
const STYLE_ID = "krss-reading-style-overrides";

/**
 * 把「正文外观自定义体系」的按角色样式注入页面。
 *
 * - 空样式表 → 生成空 CSS → 移除节点（回到纯默认，逐像素与改造前一致）。
 * - 样式表有值 → 生成 `.reading-prose…` 规则写入单一 `<style>`（换文章/换设置就地更新）。
 *
 * 依赖用 JSON 串比较，避免调用方每次渲染新建对象导致无谓重写。
 */
export function useReadingStyleSheet(readingStyle: ReadingStyleSettings): void {
  // 订阅自托管字体列表：字体加载完成后，分体中文字体的别名 @font-face 才能生成出来。
  const localFonts = useLocalFonts();
  const key = JSON.stringify([
    readingStyle,
    localFonts.map((font) => [font.id, font.name, font.url, font.format]),
  ]);

  useLayoutEffect(() => {
    const [style] = JSON.parse(key) as [
      ReadingStyleSettings,
      [string, string, string, string][],
    ];
    const css = readingStyleToCss(style, {
      resolveFontStack: resolveReadingFontStack,
      resolveFontPair: resolveReadingFontPair,
    });

    let node = document.getElementById(STYLE_ID) as HTMLStyleElement | null;
    if (!css) {
      if (node) node.remove();
      return;
    }
    if (!node) {
      node = document.createElement("style");
      node.id = STYLE_ID;
      document.head.appendChild(node);
    }
    if (node.textContent !== css) node.textContent = css;
  }, [key]);
}
