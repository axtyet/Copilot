import { describe, expect, it } from "vitest";
import { renderToString } from "react-dom/server";
import type { Element, Root } from "hast";
import { parseHtml } from "@/lib/parse-html";

const VOID = new Set([
  "area",
  "base",
  "br",
  "col",
  "embed",
  "hr",
  "img",
  "input",
  "link",
  "meta",
  "param",
  "source",
  "track",
  "wbr",
]);

function findVoidWithChildren(node: Root | Element): Element | null {
  if (node.type === "element" && VOID.has(node.tagName)) {
    if (node.children && node.children.length > 0) return node;
  }
  if (Array.isArray((node as Element).children)) {
    for (const child of (node as Element).children) {
      if (child.type === "element") {
        const hit = findVoidWithChildren(child);
        if (hit) return hit;
      }
    }
  }
  return null;
}

describe("parseHtml void 元素兜底（React #137 白屏回归）", () => {
  it("脏数据里 <code><pre><input>文本</input></pre></code> 不再抛 #137", () => {
    // 仿真 AI 译文回吐的提示词模板：未闭合 <code>/<pre> 把后面的 <input> 包进 pre，
    // 且 <input> 带了文本子节点 —— 这正是线上白屏条目 2126223001635524608 的结构。
    const dirty =
      "<article_title>标题</article_title><br/>" +
      "<code><pre>" +
      "<input>\n  第一行译文\n</input><br/>" +
      "<input>\n  第二行译文\n</input>" +
      "</pre></code>" +
      "<br/><input>\n  顶层译文\n</input>";

    const { hastTree, toContent } = parseHtml(dirty);

    // 1) 净化后的 hast 里不应残留任何「带子节点的 void 元素」
    expect(findVoidWithChildren(hastTree as Root)).toBeNull();

    // 2) 用服务端渲染跑一遍：净化前会抛 #137，净化后必须正常
    const html = renderToString(toContent());
    expect(html).toContain("第一行译文");
    expect(html).toContain("第二行译文");
    expect(html).toContain("顶层译文");
  });

  it("合法的空 void 元素（<br>/<img>/任务列表 checkbox）保持原样", () => {
    const content =
      'a<br>b<img src="https://e.com/x.png" alt="x"/>' +
      '<input type="checkbox" disabled> 任务';
    const { hastTree, toContent } = parseHtml(content);
    expect(findVoidWithChildren(hastTree as Root)).toBeNull();
    const html = renderToString(toContent());
    expect(html).toContain("<br");
    expect(html).toContain("<img");
    expect(html).toContain('type="checkbox"');
  });
});
