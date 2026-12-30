import { describe, expect, it } from "vitest";
import { buildBilingualBlocks, splitHtmlBlocks } from "./translation-blocks";

describe("splitHtmlBlocks", () => {
  it("拆开块级元素，wrapper 只递归其块级子元素，跳过图片等不可译节点", () => {
    const html = `
      <p>First paragraph</p>
      <div><p>Nested one</p><p>Nested two</p></div>
      <blockquote><p>Quoted whole</p></blockquote>
      <img src="https://example.com/a.png" />
      <ul><li>Item A</li><li>Item B</li></ul>
    `;
    const blocks = splitHtmlBlocks(html);
    expect(blocks).toHaveLength(5);
    expect(blocks[0]).toContain("First paragraph");
    expect(blocks[1]).toContain("Nested one");
    expect(blocks[2]).toContain("Nested two");
    expect(blocks[3]).toContain("Quoted whole");
    expect(blocks[4]).toContain("Item A");
  });

  it("空内容返回空数组", () => {
    expect(splitHtmlBlocks("")).toEqual([]);
    expect(splitHtmlBlocks("   ")).toEqual([]);
  });
});

describe("buildBilingualBlocks", () => {
  it("块数一致时逐块配原文，译文与原文相同的块不重复显示原文", () => {
    const blocks = buildBilingualBlocks(
      "e1",
      "<p>Hello world</p><p>Krss</p>",
      "<p>你好，世界</p><p>Krss</p>",
    );
    expect(blocks).not.toBeNull();
    expect(blocks).toHaveLength(2);
    expect(blocks?.[0]?.originalHtml).toContain("Hello world");
    expect(blocks?.[0]?.html).toContain("你好，世界");
    expect(blocks?.[1]?.originalHtml).toBeUndefined();
  });

  it("块数不一致返回 null，回退仅译文，不错位硬拼", () => {
    const blocks = buildBilingualBlocks(
      "e1",
      "<p>One</p><p>Two</p>",
      "<p>一</p>",
    );
    expect(blocks).toBeNull();
  });

  it("译文为空返回 null", () => {
    expect(buildBilingualBlocks("e1", "<p>One</p>", "")).toBeNull();
  });
});
