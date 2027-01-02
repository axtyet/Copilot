import { describe, it, expect } from "vitest";
import { parseRoute, buildPath, isAddFeedPath } from "./router";

describe("router", () => {
  describe("parseRoute", () => {
    it("should parse root path as all", () => {
      const result = parseRoute("/", "");
      expect(result).toEqual({
        selection: { type: "all" },
        entryId: null,
        unreadOnly: true,
        contentType: "article",
      });
    });

    it("should parse /all path", () => {
      const result = parseRoute("/all", "");
      expect(result).toEqual({
        selection: { type: "all" },
        entryId: null,
        unreadOnly: true,
        contentType: "article",
      });
    });

    it("should parse /all with entry id", () => {
      const result = parseRoute("/all/123", "");
      expect(result).toEqual({
        selection: { type: "all" },
        entryId: "123",
        unreadOnly: true,
        contentType: "article",
      });
    });

    it("should parse /feed/:feedId", () => {
      const result = parseRoute("/feed/456", "");
      expect(result).toEqual({
        selection: { type: "feed", feedId: "456" },
        entryId: null,
        unreadOnly: true,
        contentType: "article",
      });
    });

    it("should parse /feed/:feedId/:entryId", () => {
      const result = parseRoute("/feed/456/789", "");
      expect(result).toEqual({
        selection: { type: "feed", feedId: "456" },
        entryId: "789",
        unreadOnly: true,
        contentType: "article",
      });
    });

    it("should parse /folder/:folderId", () => {
      const result = parseRoute("/folder/111", "");
      expect(result).toEqual({
        selection: { type: "folder", folderId: "111" },
        entryId: null,
        unreadOnly: true,
        contentType: "article",
      });
    });

    it("should parse /folder/:folderId/:entryId", () => {
      const result = parseRoute("/folder/111/222", "");
      expect(result).toEqual({
        selection: { type: "folder", folderId: "111" },
        entryId: "222",
        unreadOnly: true,
        contentType: "article",
      });
    });

    it("legacy /starred 解析成「全部」+ 星标叠加（当前列表范围）", () => {
      const result = parseRoute("/starred", "");
      expect(result).toEqual({
        selection: { type: "all", starred: true, starredAll: false },
        entryId: null,
        unreadOnly: false,
        contentType: "article",
      });
    });

    it("legacy /starred/:entryId", () => {
      const result = parseRoute("/starred/333", "");
      expect(result).toEqual({
        selection: { type: "all", starred: true, starredAll: false },
        entryId: "333",
        unreadOnly: false,
        contentType: "article",
      });
    });

    it("新口径：/feed/:id 上叠星标", () => {
      const result = parseRoute("/feed/456", "starred=true");
      expect(result.selection).toEqual({
        type: "feed",
        feedId: "456",
        starred: true,
        starredAll: false,
      });
    });

    it("新口径：/all?starred=true&starredScope=all 为全局全部星标", () => {
      const result = parseRoute("/all", "starred=true&starredScope=all");
      expect(result.selection).toEqual({
        type: "all",
        starred: true,
        starredAll: true,
      });
    });

    it("should parse unread query parameter", () => {
      const result = parseRoute("/all", "unread=true");
      expect(result.unreadOnly).toBe(true);
    });

    // 47-1（用户 2026-10-12）：默认开 + 记住上次选择 —— 地址栏缺席时由调用方传进来的
    // 「上次那档」兜底；显式参数两种写法都要认。
    it("47-1：地址栏没带 unread 时用调用方给的默认档", () => {
      expect(parseRoute("/all", "").unreadOnly).toBe(true);
      expect(parseRoute("/all", "", false).unreadOnly).toBe(false);
      expect(parseRoute("/all", "type=social", false).unreadOnly).toBe(false);
    });

    it("47-1：显式 unread=true / unread=false 压过默认档", () => {
      expect(parseRoute("/all", "unread=true", false).unreadOnly).toBe(true);
      expect(parseRoute("/all", "unread=false", true).unreadOnly).toBe(false);
    });

    it("should parse type query parameter", () => {
      expect(parseRoute("/all", "type=picture").contentType).toBe("picture");
      expect(parseRoute("/all", "type=notification").contentType).toBe(
        "notification",
      );
      expect(parseRoute("/all", "type=recommended").contentType).toBe(
        "recommended",
      );
      expect(parseRoute("/all", "type=allview").contentType).toBe("allview");
      expect(parseRoute("/all", "type=invalid").contentType).toBe("article");
    });

    it("should fallback to all for unknown paths", () => {
      const result = parseRoute("/unknown/path", "");
      expect(result.selection).toEqual({ type: "all" });
    });
  });

  describe("buildPath", () => {
    it("should build /all path", () => {
      expect(buildPath({ type: "all" })).toBe("/all");
    });

    it("should build /all with entry id", () => {
      expect(buildPath({ type: "all" }, "123")).toBe("/all/123");
    });

    it("should build /feed path", () => {
      expect(buildPath({ type: "feed", feedId: "456" })).toBe("/feed/456");
    });

    it("should build /feed with entry id", () => {
      expect(buildPath({ type: "feed", feedId: "456" }, "789")).toBe(
        "/feed/456/789",
      );
    });

    it("should build /folder path", () => {
      expect(buildPath({ type: "folder", folderId: "111" })).toBe(
        "/folder/111",
      );
    });

    it("should build /folder with entry id", () => {
      expect(buildPath({ type: "folder", folderId: "111" }, "222")).toBe(
        "/folder/111/222",
      );
    });

    it("应该在 /all 上叠星标参数", () => {
      expect(buildPath({ type: "all", starred: true }, null, false, "article")).toBe(
        "/all?unread=false&starred=true&type=article",
      );
    });

    it("应该在 /all 上叠星标参数并带 entry id", () => {
      expect(buildPath({ type: "all", starred: true }, "333", false, "article")).toBe(
        "/all/333?unread=false&starred=true&type=article",
      );
    });

    it("starredScope=all 时写全局全部星标参数", () => {
      expect(
        buildPath({ type: "all", starred: true, starredAll: true }, null, false, "article"),
      ).toBe("/all?unread=false&starred=true&starredScope=all&type=article");
    });

    it("should add unread query parameter", () => {
      expect(buildPath({ type: "all" }, null, true)).toBe("/all?unread=true");
    });

    // 47-1：地址栏缺席会按「记住的那一档」兜底，所以「关」也必须显式写出来
    it("47-1：unreadOnly=false 也要显式写进地址栏", () => {
      expect(buildPath({ type: "all" }, null, false)).toBe("/all?unread=false");
      expect(buildPath({ type: "all" }, null, undefined)).toBe("/all");
    });

    it("should add type query parameter", () => {
      expect(buildPath({ type: "all" }, null, false, "picture")).toBe(
        "/all?unread=false&type=picture",
      );
    });

    it("should combine query parameters", () => {
      const path = buildPath({ type: "all" }, null, true, "notification");
      expect(path).toContain("unread=true");
      expect(path).toContain("type=notification");
    });

    it("should always include contentType in URL when provided", () => {
      expect(buildPath({ type: "all" }, null, false, "article")).toBe(
        "/all?unread=false&type=article",
      );
      expect(
        buildPath({ type: "feed", feedId: "123" }, null, false, "picture"),
      ).toBe("/feed/123?unread=false&type=picture");
      expect(
        buildPath(
          { type: "folder", folderId: "456" },
          null,
          false,
          "notification",
        ),
      ).toBe("/folder/456?unread=false&type=notification");
    });

    it("should include contentType with entry id", () => {
      expect(buildPath({ type: "all" }, "789", false, "picture")).toBe(
        "/all/789?unread=false&type=picture",
      );
      expect(
        buildPath({ type: "feed", feedId: "123" }, "789", false, "picture"),
      ).toBe("/feed/123/789?unread=false&type=picture");
    });

    it("should combine all parameters correctly", () => {
      const path = buildPath(
        { type: "folder", folderId: "111" },
        "222",
        true,
        "notification",
      );
      expect(path).toBe("/folder/111/222?unread=true&type=notification");
    });

    // BUG regression: contentType reset when adding feed
    describe("BUG #1d95079: contentType preservation in navigation", () => {
      it("should always include type parameter even for article (was omitting article before fix)", () => {
        // Before fix: buildPath would not include type=article, causing contentType to reset
        const articlePath = buildPath({ type: "all" }, null, false, "article");
        expect(articlePath).toContain("type=article");
      });

      it("should preserve picture type when navigating", () => {
        const path = buildPath(
          { type: "feed", feedId: "123" },
          null,
          false,
          "picture",
        );
        expect(path).toBe("/feed/123?unread=false&type=picture");
      });

      it("should preserve notification type when navigating", () => {
        const path = buildPath(
          { type: "folder", folderId: "456" },
          null,
          false,
          "notification",
        );
        expect(path).toBe("/folder/456?unread=false&type=notification");
      });

      it("should preserve contentType when combined with unread filter", () => {
        const path = buildPath({ type: "all" }, null, true, "picture");
        expect(path).toContain("type=picture");
        expect(path).toContain("unread=true");
      });
    });
  });

  describe("isAddFeedPath", () => {
    it("should return true for /add-feed", () => {
      expect(isAddFeedPath("/add-feed")).toBe(true);
    });

    it("should return false for other paths", () => {
      expect(isAddFeedPath("/")).toBe(false);
      expect(isAddFeedPath("/all")).toBe(false);
      expect(isAddFeedPath("/feed/123")).toBe(false);
      expect(isAddFeedPath("/add-feed/extra")).toBe(false);
    });
  });
});

  it("legacy /starred?scope=view 解析成当前列表范围的星标", () => {
    const result = parseRoute("/starred", "?scope=view&type=social");
    expect(result.selection).toEqual({
      type: "all",
      starred: true,
      starredAll: false,
    });
    expect(result.contentType).toBe("social");
  });

  it("legacy /starred?scope=all 解析成全局全部星标", () => {
    const result = parseRoute("/starred", "?scope=all");
    expect(result.selection).toEqual({
      type: "all",
      starred: true,
      starredAll: true,
    });
  });
