import { describe, expect, it } from "vitest";
import { render } from "@testing-library/react";
import { HighlightText, splitHighlight } from "./highlight";

describe("splitHighlight", () => {
  it("空文本返回空数组", () => {
    expect(splitHighlight("", "abc")).toEqual([]);
  });

  it("空关键词（或仅空白）整段算未命中", () => {
    expect(splitHighlight("hello", "")).toEqual([{ text: "hello", match: false }]);
    expect(splitHighlight("hello", "   ")).toEqual([
      { text: "hello", match: false },
    ]);
  });

  it("没有命中时返回整段未命中", () => {
    expect(splitHighlight("hello world", "xyz")).toEqual([
      { text: "hello world", match: false },
    ]);
  });

  it("命中中间片段", () => {
    expect(splitHighlight("Hello world", "world")).toEqual([
      { text: "Hello ", match: false },
      { text: "world", match: true },
    ]);
  });

  it("大小写不敏感，保留原文大小写", () => {
    expect(splitHighlight("Hello WORLD", "world")).toEqual([
      { text: "Hello ", match: false },
      { text: "WORLD", match: true },
    ]);
  });

  it("命中行首与行尾", () => {
    expect(splitHighlight("abcabc", "abc")).toEqual([
      { text: "abc", match: true },
      { text: "abc", match: true },
    ]);
  });

  it("多次命中，中间夹着未命中片段", () => {
    expect(splitHighlight("aXbXc", "x")).toEqual([
      { text: "a", match: false },
      { text: "X", match: true },
      { text: "b", match: false },
      { text: "X", match: true },
      { text: "c", match: false },
    ]);
  });

  it("关键词里的正则元字符按字面匹配", () => {
    expect(splitHighlight("a.b.c", ".")).toEqual([
      { text: "a", match: false },
      { text: ".", match: true },
      { text: "b", match: false },
      { text: ".", match: true },
      { text: "c", match: false },
    ]);
  });

  it("关键词首尾空白被裁剪", () => {
    expect(splitHighlight("hello world", "  world  ")).toEqual([
      { text: "hello ", match: false },
      { text: "world", match: true },
    ]);
  });
});

describe("HighlightText", () => {
  it("命中片段渲染为 <mark>，其余为普通文本", () => {
    const { container } = render(<HighlightText text="Hello world" query="world" />);
    const marks = container.querySelectorAll("mark");
    expect(marks).toHaveLength(1);
    expect(marks[0]?.textContent).toBe("world");
    expect(container.textContent).toBe("Hello world");
  });

  it("未命中时不产生 <mark>", () => {
    const { container } = render(<HighlightText text="Hello" query="zzz" />);
    expect(container.querySelectorAll("mark")).toHaveLength(0);
    expect(container.textContent).toBe("Hello");
  });

  it("HTML 片段按纯文本渲染，不注入标签（无 dangerouslySetInnerHTML）", () => {
    const { container } = render(
      <HighlightText text="a <b>bold</b> c" query="<b>" />,
    );
    // 不产生真正的 <b> 元素；命中内容保留为文本
    expect(container.querySelector("b")).toBeNull();
    expect(container.querySelectorAll("mark")).toHaveLength(1);
    expect(container.querySelector("mark")?.textContent).toBe("<b>");
    expect(container.textContent).toBe("a <b>bold</b> c");
  });
});
