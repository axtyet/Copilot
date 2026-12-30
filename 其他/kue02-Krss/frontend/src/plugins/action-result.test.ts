import { describe, it, expect } from "vitest";
import { parseActionResult } from "./action-result";

describe("parseActionResult（§4.2 kind 分派 + 回退）", () => {
  it("空 kind = 旧动作：inline + message 兜底", () => {
    const result = parseActionResult({ message: "done" });
    expect(result).toEqual({ kind: "inline", message: "done" });
  });

  it("未知 kind：宿主错误态，不降级成 JSON 原文（K0 · F1 第 7 条）", () => {
    const result = parseActionResult({ kind: "weird", payload: { a: 1 } });
    expect(result).toEqual({ kind: "unknown", kindName: "weird" });
    // 插件的 payload 一个字都不带出去
    expect(JSON.stringify(result)).not.toContain("\"a\"");
  });

  it("K0 的 data / modal 落到旧挂点时同样按「不认识」处理", () => {
    expect(parseActionResult({ kind: "data", payload: { items: [], total: 0 } })).toEqual({
      kind: "unknown",
      kindName: "data",
    });
    expect(parseActionResult({ kind: "modal", payload: { body: [] } })).toEqual({
      kind: "unknown",
      kindName: "modal",
    });
  });

  it("toast：取 payload.message，缺省回退顶层 message", () => {
    expect(parseActionResult({ kind: "toast", message: "saved" })).toEqual({
      kind: "toast",
      message: "saved",
      level: undefined,
    });
    expect(
      parseActionResult({ kind: "toast", payload: { message: "warn", level: "error" } }),
    ).toEqual({ kind: "toast", message: "warn", level: "error" });
  });

  it("dialog：danger 透传", () => {
    const result = parseActionResult({
      kind: "dialog",
      payload: { title: "注意", body: "正文", danger: true },
    });
    expect(result).toEqual({ kind: "dialog", title: "注意", body: "正文", danger: true });
  });

  it("dialog 携带 copy 时保留；空串/非字符串回落为 undefined", () => {
    const withCopy = parseActionResult({
      kind: "dialog",
      payload: { title: "注意", body: "正文", copy: "https://e.x/share/abc" },
    });
    expect(withCopy).toEqual({
      kind: "dialog",
      title: "注意",
      body: "正文",
      danger: false,
      copy: "https://e.x/share/abc",
    });

    const blank = parseActionResult({
      kind: "dialog",
      payload: { title: "注意", body: "正文", copy: "" },
    });
    expect(blank).toEqual({ kind: "dialog", title: "注意", body: "正文", danger: false, copy: undefined });

    const nonString = parseActionResult({
      kind: "dialog",
      payload: { title: "注意", body: "正文", copy: 42 },
    });
    expect(nonString).toEqual({ kind: "dialog", title: "注意", body: "正文", danger: false, copy: undefined });
  });

  it("pageModal：解析 title/page/size/context；危险 page 路径回落 unknown", () => {
    const parsed = parseActionResult({
      kind: "pageModal",
      payload: {
        title: "分享文件夹",
        page: "dialog.html",
        size: "lg",
        context: { targetType: "folder", targetId: 12, targetName: "技术" },
      },
    });
    expect(parsed).toEqual({
      kind: "pageModal",
      title: "分享文件夹",
      page: "dialog.html",
      size: "lg",
      context: { targetType: "folder", targetId: 12, targetName: "技术" },
    });
    for (const bad of ["/abs.html", "../secret.html", "a/../b.html", "https://e.x/a.html", ""]) {
      expect(
        parseActionResult({ kind: "pageModal", payload: { title: "x", page: bad } }),
      ).toEqual({ kind: "unknown", kindName: "pageModal" });
    }
  });

  it("qr：保留 redirect（风控安全验证跳转）", () => {
    const result = parseActionResult({
      kind: "qr",
      payload: {
        image: "data:image/png;base64,AAAA",
        poll: { actionId: "login.poll", params: { k: "1" } },
        redirect: "https://www.zhihu.com/account/unhuman?x=1",
      },
    });
    expect(result.kind).toBe("qr");
    if (result.kind === "qr") {
      expect(result.redirect).toBe("https://www.zhihu.com/account/unhuman?x=1");
    }
  });

  it("preview：rows + diff 解析；非数组容错为空", () => {
    const result = parseActionResult({
      kind: "preview",
      payload: {
        title: "预览",
        rows: [{ label: "url", before: "a", after: "b", detail: "a → b 的完整说明" }],
        diff: [{ header: "h", lines: [{ kind: "add", text: "x" }] }],
      },
    });
    expect(result.kind).toBe("preview");
    if (result.kind === "preview") {
      expect(result.rows).toHaveLength(1);
      expect(result.rows[0]?.detail).toBe("a → b 的完整说明");
      expect(result.diff).toHaveLength(1);
    }
    const empty = parseActionResult({ kind: "preview", payload: { rows: "nope" } });
    if (empty.kind === "preview") expect(empty.rows).toEqual([]);
  });

  it("review：rows + submitAction（字符串动作 id）", () => {
    const result = parseActionResult({
      kind: "review",
      payload: {
        title: "请确认",
        rows: [{ id: "f1", label: "A", before: "1", after: "2", apply: true }],
        submitAction: "instance.apply",
      },
    });
    expect(result.kind).toBe("review");
    if (result.kind === "review") {
      expect(result.rows[0]?.id).toBe("f1");
      expect(result.submitAction).toBe("instance.apply");
    }
  });

  it("hostOps：回执 {ok,applied,errors}", () => {
    const result = parseActionResult({
      kind: "hostOps",
      payload: { ok: true, applied: 2, errors: [] },
    });
    expect(result).toEqual({ kind: "hostOps", ops: undefined, ok: true, applied: 2, errors: [] });
  });

  it("files：优先 payload.files，否则回退顶层 files", () => {
    const fromPayload = parseActionResult({
      kind: "files",
      payload: { files: [{ filename: "a.md", content: "x" }] },
    });
    expect(fromPayload.kind).toBe("files");
    if (fromPayload.kind === "files") expect(fromPayload.files).toHaveLength(1);

    const fromTop = parseActionResult({ kind: "files", files: [{ filename: "b.md", content: "y" }] });
    if (fromTop.kind === "files") expect(fromTop.files[0]?.filename).toBe("b.md");
  });
});
