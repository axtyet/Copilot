import { describe, expect, it } from "vitest";
import { isSuspiciousTranslation } from "@/lib/translation-sanity";

describe("isSuspiciousTranslation", () => {
  it("命中提示词模板回吐的脏译文", () => {
    const leaked =
      "<article_title>标题</article_title><br/><input>正文</input>" +
      "<role>您是一位专业网页内容翻译专家</role>" +
      "<input_format>要翻译的HTML内容将包含在<input>...</input>标签内</input_format>";
    expect(isSuspiciousTranslation(leaked)).toBe(true);
  });

  it("正常译文 / 空值不误判", () => {
    expect(isSuspiciousTranslation("<p>这是正常的中文译文</p>")).toBe(false);
    // 模型回显了 <input> 包裹但仍带真实译文的，不算提示词脚手架
    expect(isSuspiciousTranslation("<input>第一段译文</input><p>第二段</p>")).toBe(
      false,
    );
    expect(isSuspiciousTranslation(null)).toBe(false);
    expect(isSuspiciousTranslation("")).toBe(false);
  });
});
