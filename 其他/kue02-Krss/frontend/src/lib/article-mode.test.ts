import { describe, expect, it } from "vitest";
import { getFeedArticleMode, resolveFeedArticleMode } from "@/lib/article-mode";

describe("article-mode", () => {
  it("reads explicit articleMode first", () => {
    expect(getFeedArticleMode({ articleMode: "reader", readerMode: false })).toBe("reader");
    expect(getFeedArticleMode({ articleMode: "rss" })).toBe("rss");
    expect(getFeedArticleMode({ articleMode: "site" })).toBe("site");
  });

  it("falls back to legacy readerMode boolean", () => {
    expect(getFeedArticleMode({ readerMode: true })).toBe("reader");
    expect(getFeedArticleMode({ readerMode: false })).toBe("rss");
    expect(getFeedArticleMode({ articleMode: null, readerMode: null })).toBeNull();
    expect(getFeedArticleMode(undefined)).toBeNull();
  });

  it("resolves global fallback", () => {
    expect(resolveFeedArticleMode(undefined, true)).toBe("reader");
    expect(resolveFeedArticleMode(undefined, false)).toBe("rss");
    expect(resolveFeedArticleMode({ articleMode: "site" }, true)).toBe("site");
    expect(resolveFeedArticleMode({ articleMode: "rss" }, true)).toBe("rss");
  });
});
