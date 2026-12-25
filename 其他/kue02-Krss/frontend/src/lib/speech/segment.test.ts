import { describe, it, expect } from "vitest";

import { chunkText, segmentArticle } from "@/lib/speech/segment";

function makeProse(html: string): HTMLElement {
  const el = document.createElement("div");
  el.setAttribute("data-slot", "article-prose");
  el.innerHTML = html;
  return el;
}

describe("chunkText", () => {
  it("短文本原样返回一段", () => {
    expect(chunkText("一句话。", 200)).toEqual(["一句话。"]);
  });

  it("空文本返回空数组", () => {
    expect(chunkText("", 200)).toEqual([]);
  });

  it("超长且无标点时会硬切成多块，每块不超过上限", () => {
    const long = "字".repeat(500);
    const chunks = chunkText(long, 200);
    expect(chunks.length).toBeGreaterThan(1);
    for (const c of chunks) expect(c.length).toBeLessThanOrEqual(200);
    expect(chunks.join("")).toBe(long);
  });

  it("按句末标点聚合，尽量不切断句子", () => {
    const sentence = "这是一个用于测试切分的句子。";
    const text = sentence.repeat(30); // 远超 200 字
    const chunks = chunkText(text, 200);
    expect(chunks.length).toBeGreaterThan(1);
    for (const c of chunks) {
      expect(c.length).toBeLessThanOrEqual(200);
      // 每一块都以完整句号结尾（没有从句中截断）
      expect(c.endsWith("。")).toBe(true);
    }
  });
});

describe("segmentArticle", () => {
  it("null 容器返回空数组", () => {
    expect(segmentArticle(null)).toEqual([]);
  });

  it("按块级元素切段、跳过 pre/code、丢弃空串", () => {
    const longParagraph = "这是用来测试超长段落切分的完整句子。".repeat(20);
    const prose = makeProse(
      `<h2>标题一</h2>
       <p>短段落。</p>
       <p>${longParagraph}</p>
       <ul><li>列表一</li><li>列表二</li></ul>
       <pre><code>不要读这段代码</code></pre>`,
    );

    const segments = segmentArticle(prose);

    // 至少：h2 + 短段 + 长段(多块) + 两个 li
    expect(segments.length).toBeGreaterThanOrEqual(5);
    for (const seg of segments) {
      expect(seg.text.length).toBeGreaterThan(0);
      expect(seg.text.length).toBeLessThanOrEqual(200);
    }
    // 长段落被切成多块
    expect(
      segments.filter((s) => s.text.includes("这是用来测试超长段落切分")).length,
    ).toBeGreaterThan(1);
    // pre/code 不参与朗读
    expect(segments.some((s) => s.text.includes("不要读这段代码"))).toBe(false);
  });

  it("折叠空白并保留文档顺序", () => {
    const prose = makeProse(
      `<h2>  第一节  </h2>\n\n<p>  正文   第一段  </p>`,
    );
    const segments = segmentArticle(prose);
    expect(segments.map((s) => s.text)).toEqual(["第一节", "正文 第一段"]);
  });

  it("没有标准块级元素时退化成整段正文", () => {
    const prose = makeProse(`<div><span>纯文字内容</span></div>`);
    const segments = segmentArticle(prose);
    expect(segments.length).toBe(1);
    expect(segments[0]?.text).toBe("纯文字内容");
  });
  it("每个片段带回对应的块级元素（供朗读高亮/滚动）", () => {
    const prose = makeProse(`<h2>标题</h2><p>段落一</p><blockquote><p>引用</p></blockquote>`);
    const segments = segmentArticle(prose);
    expect(segments.map((s) => s.element?.tagName)).toEqual(["H2", "P", "BLOCKQUOTE"]);
    for (const seg of segments) expect(seg.element).toBeTruthy();
  });

});
