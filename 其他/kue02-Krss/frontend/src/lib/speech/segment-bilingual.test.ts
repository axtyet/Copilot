import { describe, expect, it } from "vitest";
import { segmentArticle } from "./segment";

describe("segmentArticle · 双语对照（issue #31）", () => {
  it("只朗读译文块，跳过原文块", () => {
    const prose = document.createElement("div");
    prose.innerHTML = `
      <div class="bilingual-pair" data-bilingual-pair="">
        <div data-bilingual-role="source"><p>Original sentence.</p></div>
        <div data-bilingual-role="target"><p>Translated sentence.</p></div>
      </div>
      <p>Tail paragraph.</p>
    `;
    const segments = segmentArticle(prose);
    const texts = segments.map((segment) => segment.text);
    expect(texts).toContain("Translated sentence.");
    expect(texts).toContain("Tail paragraph.");
    expect(texts).not.toContain("Original sentence.");
  });
});
