import { describe, it, expect } from "vitest";

import {
  buildEntryDeepLink,
  buildShareMarkdown,
  buildShareTargets,
  buildWechatShareText,
  shareHref,
} from "@/lib/share";

describe("buildShareTargets", () => {
  it("没有可用链接时只保留复制链接", () => {
    const targets = buildShareTargets({ url: undefined });
    expect(targets.map((t) => t.id)).toEqual(["copy_link"]);
  });

  it("非 http(s) 链接同样只保留复制链接", () => {
    const targets = buildShareTargets({ url: "javascript:alert(1)" });
    expect(targets.map((t) => t.id)).toEqual(["copy_link"]);
  });

  it("有 http(s) 链接时提供各平台分享", () => {
    const targets = buildShareTargets({ url: "https://example.com/a" });
    expect(targets.map((t) => t.id)).toEqual([
      "copy_link",
      "x",
      "weibo",
      "telegram",
      "email",
      "wechat",
      "copy_markdown",
    ]);
    // 每项都带 i18n key
    for (const t of targets) expect(t.labelKey.startsWith("entry.share_")).toBe(true);
  });
});

describe("buildShareTargets 深链", () => {
  it("带 id 时追加「复制 App 深链」", () => {
    const targets = buildShareTargets({ url: "https://e.com/a", id: 42 });
    expect(targets.map((t) => t.id)).toContain("copy_deeplink");
    expect(buildEntryDeepLink(42)).toBe("krss://entry/42");
  });

  it("无 id 时不含深链", () => {
    const targets = buildShareTargets({ url: "https://e.com/a" });
    expect(targets.map((t) => t.id)).not.toContain("copy_deeplink");
  });
});

describe("buildWechatShareText", () => {
  it("拼成「标题 链接」", () => {
    expect(buildWechatShareText("https://e.com", "标题")).toBe("标题 https://e.com");
  });
});

describe("shareHref", () => {
  it("对 url 与 title 做 encodeURIComponent 编码", () => {
    const href = shareHref("x", "https://example.com/a b", "标题 & test");
    expect(href).toContain(encodeURIComponent("https://example.com/a b"));
    expect(href).toContain(encodeURIComponent("标题 & test"));
    expect(href.startsWith("https://twitter.com/intent/tweet?")).toBe(true);
  });

  it("weibo / telegram 使用各自域名", () => {
    expect(shareHref("weibo", "https://e.com", "t")).toContain(
      "service.weibo.com/share/share.php",
    );
    expect(shareHref("telegram", "https://e.com", "t")).toContain(
      "t.me/share/url",
    );
  });

  it("email 用 mailto: 且编码标题与正文", () => {
    const href = shareHref("email", "https://e.com", "标题");
    expect(href.startsWith("mailto:?")).toBe(true);
    expect(href).toContain(encodeURIComponent("标题"));
  });
});

describe("buildShareMarkdown", () => {
  it("生成 [title](url)", () => {
    expect(buildShareMarkdown("https://e.com", "标题")).toBe(
      "[标题](https://e.com)",
    );
  });

  it("缺标题时用 url 兜底", () => {
    expect(buildShareMarkdown("https://e.com")).toBe("[https://e.com](https://e.com)");
  });
});
