import { describe, expect, it } from "vitest";
import { readingStyleToCss } from "./reading-style";

describe("readingStyleToCss · 生成按角色 CSS", () => {
  it("空样式表 → 空字符串（= 与现状逐像素一致）", () => {
    expect(readingStyleToCss({})).toBe("");
    expect(readingStyleToCss({ title: {}, body: {} })).toBe("");
  });

  it("标题字号/字重/颜色落到 .entry-title", () => {
    const css = readingStyleToCss({
      title: { fontSize: 32, fontWeight: 700, color: "#112233" },
    });
    expect(css).toContain(".entry-content .entry-title {");
    expect(css).toContain("font-size: 32px");
    expect(css).toContain("font-weight: 700");
    expect(css).toContain("color: #112233");
  });

  it("小标题按级分档：改三级不动二级，间距带首末守卫", () => {
    const css = readingStyleToCss({
      h3: { fontSize: 22, fontWeight: 600, marginTop: 20 },
    });
    expect(css).toContain(":where(h3) {");
    expect(css).not.toContain(":where(h2)");
    expect(css).toContain("font-size: 22px");
    expect(css).toContain(":not(:first-child)");
    expect(css).toContain("margin-top: 20px");
  });

  it("h5/h6 合并成一条 headingSmall 规则", () => {
    const css = readingStyleToCss({ headingSmall: { fontWeight: 700 } });
    expect(css).toContain(":where(h5, h6) {");
    expect(css).toContain("font-weight: 700");
  });

  it("引用字重与表格行高/表头字重都能输出", () => {
    const css = readingStyleToCss({
      quote: { fontWeight: 500 },
      table: { lineHeight: 1.71, headerFontWeight: 700 },
    });
    expect(css).toContain("font-weight: 500");
    expect(css).toContain("line-height: 1.71");
    expect(css).toContain(":where(th) {");
    expect(css).toContain("font-weight: 700");
  });

  it("加粗规则同时覆盖 <strong> 与 <b>（生产库大量文章用 <b>）", () => {
    const css = readingStyleToCss({ strong: { fontWeight: 900, color: "#222222" } });
    expect(css).toContain(".reading-prose.reading-prose :where(strong, b) {");
    expect(css).toContain("font-weight: 900");
    expect(css).toContain("color: #222222");
  });

  it("链接 underline=false → text-decoration-line: none", () => {
    const css = readingStyleToCss({
      link: { underline: false, underlineOffset: 2, color: "#3366cc" },
    });
    expect(css).toContain(
      ".reading-prose.reading-prose :where(a) {",
    );
    expect(css).toContain("text-decoration-line: none");
    expect(css).toContain("text-underline-offset: 2px");
    expect(css).toContain("color: #3366cc");
  });

  it("图片 shadow 布尔映射为具体 box-shadow / none", () => {
    expect(readingStyleToCss({ image: { shadow: true } })).toContain(
      "box-shadow: 0 4px 20px rgba(0, 0, 0, 0.08)",
    );
    expect(readingStyleToCss({ image: { shadow: false } })).toContain(
      "box-shadow: none",
    );
  });

  it("fontFamily 经 resolveFontStack 解析为字体栈；解析不到则跳过", () => {
    const css = readingStyleToCss(
      { body: { fontFamily: "serif" } },
      { resolveFontStack: (t) => (t === "serif" ? "Georgia, serif" : undefined) },
    );
    // body 的字体走 inline，不在生成的 CSS 里；这里用 title 验证解析逻辑
    const css2 = readingStyleToCss(
      { title: { fontFamily: "serif" } },
      { resolveFontStack: (t) => (t === "serif" ? "Georgia, serif" : undefined) },
    );
    expect(css).not.toContain("Georgia");
    expect(css2).toContain("font-family: Georgia, serif");
    // 解析不到 → 不输出 font-family 声明
    const css3 = readingStyleToCss({ title: { fontFamily: "local:x" } });
    expect(css3).not.toContain("font-family");
  });

  it("非法值被 sanitize 后丢弃（超区间夹取）", () => {
    const css = readingStyleToCss({ title: { fontSize: 999 } });
    expect(css).toContain("font-size: 40px"); // title.fontSize 上限 40
  });


  it("图片 maxWidth 写进 @layer utilities 且带 !important（压过 prose-img:!max-w-full）", () => {
    const css = readingStyleToCss({ image: { maxWidth: 60 } });
    expect(css).toContain("@layer utilities");
    expect(css).toContain("max-width: 60% !important");
  });

  it("代码块底色带 !important（压过 shiki 的内联 background-color）", () => {
    const css = readingStyleToCss({ code: { backgroundColor: "#222222" } });
    expect(css).toContain("background-color: #222222 !important");
  });
});
