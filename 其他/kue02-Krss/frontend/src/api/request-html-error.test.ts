import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ApiError, request } from "./index";

/**
 * 回归：反向代理 / 隧道返回 Cloudflare 502 HTML 页时，不能把整页源码拼进「安装失败：...」。
 * 应翻成带状态码的可读原因；后端返回的 JSON error 与普通文本错误保持原样。
 */
describe("request 对 HTML 错误页兜底", () => {
  beforeEach(() => {
    vi.stubGlobal("localStorage", {
      getItem: () => null,
      setItem: () => {},
      removeItem: () => {},
    });
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("502 Cloudflare HTML 页 → 可读中文原因，不含 HTML 源码", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () =>
        new Response(
          '<!DOCTYPE html><html><head><title>wxhdj.xyz | 502: Bad gateway</title></head><body>cloudflare</body></html>',
          { status: 502, headers: { "Content-Type": "text/html" } },
        ),
      ),
    );

    let caught: unknown;
    try {
      await request("/api/plugins/market/install", { method: "POST", body: "{}" });
    } catch (err) {
      caught = err;
    }
    expect(caught).toBeInstanceOf(ApiError);
    const message = (caught as ApiError).message;
    expect(message).toContain("HTTP 502");
    expect(message).toContain("稍后重试");
    expect(message).not.toContain("<!DOCTYPE");
    expect(message).not.toContain("<html");
  });

  it("英文界面下 502 HTML 兜底文案也走英文 i18n", async () => {
    vi.stubGlobal("localStorage", {
      getItem: (key: string) => (key === "krss-lang" ? "en" : null),
      setItem: () => {},
      removeItem: () => {},
    });
    vi.stubGlobal(
      "fetch",
      vi.fn(async () =>
        new Response(
          '<!DOCTYPE html><html><head><title>example | 502: Bad gateway</title></head><body>cloudflare</body></html>',
          { status: 502, headers: { "Content-Type": "text/html" } },
        ),
      ),
    );

    let caught: unknown;
    try {
      await request("/api/plugins/market/install", { method: "POST", body: "{}" });
    } catch (err) {
      caught = err;
    }
    expect(caught).toBeInstanceOf(ApiError);
    const message = (caught as ApiError).message;
    expect(message).toContain("HTTP 502");
    expect(message).toContain("Service unavailable");
    expect(message).not.toContain("服务暂时不可用");
    expect(message).not.toContain("<!DOCTYPE");
  });

  it("后端 JSON error 与普通文本错误保持原样", async () => {
    vi.stubGlobal(
      "fetch",
      vi
        .fn()
        .mockResolvedValueOnce(
          new Response(JSON.stringify({ error: "该插件尚未发布" }), {
            status: 502,
            headers: { "Content-Type": "application/json" },
          }),
        )
        .mockResolvedValueOnce(
          new Response("插件下载超时", { status: 504, headers: { "Content-Type": "text/plain" } }),
        ),
    );

    await expect(
      request("/api/plugins/market/install", { method: "POST", body: "{}" }),
    ).rejects.toMatchObject({ message: "该插件尚未发布" });
    await expect(
      request("/api/plugins/market/install", { method: "POST", body: "{}" }),
    ).rejects.toMatchObject({ message: "插件下载超时" });
  });
});
