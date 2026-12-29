import { afterEach, describe, expect, it, vi } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  vi.resetModules();
});

/** 假 `Image`：按静态行为异步触发 onload / onerror，模拟浏览器图片加载 */
class FakeImage {
  static behavior: "load" | "error" = "load";
  static instances: FakeImage[] = [];
  onload: (() => void) | null = null;
  onerror: (() => void) | null = null;
  src = "";
  decoding = "";
  fetchPriority = "";

  constructor() {
    FakeImage.instances.push(this);
    const behavior = FakeImage.behavior;
    setTimeout(() => {
      if (behavior === "load") this.onload?.();
      else this.onerror?.();
    }, 0);
  }
}

describe("useAuthedImageUrl", () => {
  it("Web 代理图：经调度器预载成功后返回原始 URL，不走 fetch", async () => {
    vi.stubEnv("VITE_API_URL", "");
    vi.resetModules();
    FakeImage.instances = [];
    FakeImage.behavior = "load";
    vi.stubGlobal("Image", FakeImage);
    const fetchSpy = vi.fn();
    vi.stubGlobal("fetch", fetchSpy);

    const { useAuthedImageUrl } = await import("./use-authed-image");
    const { result } = renderHook(() =>
      useAuthedImageUrl("/api/proxy/image/abc"),
    );
    await waitFor(() =>
      expect(result.current).toBe("/api/proxy/image/abc"),
    );
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it("Web 代理图预载失败：返回 undefined，且不重复预载", async () => {
    vi.stubEnv("VITE_API_URL", "");
    vi.resetModules();
    FakeImage.instances = [];
    FakeImage.behavior = "error";
    vi.stubGlobal("Image", FakeImage);

    const { useAuthedImageUrl } = await import("./use-authed-image");
    const { result } = renderHook(() =>
      useAuthedImageUrl("/api/proxy/image/fail"),
    );
    await waitFor(() => expect(result.current).toBeUndefined());
    // 失败后不再发第二次预载（避免 <img> 重复触发慢请求）
    expect(FakeImage.instances).toHaveLength(1);
  });

  it("非代理地址（图标 / data: / 普通外链）同步原样返回，不进调度池", async () => {
    vi.stubEnv("VITE_API_URL", "");
    vi.resetModules();
    FakeImage.instances = [];
    vi.stubGlobal("Image", FakeImage);

    const { useAuthedImageUrl } = await import("./use-authed-image");
    const icons = ["/icons/feed.png", "data:image/png;base64,AAA"];
    const { result } = renderHook(() =>
      useAuthedImageUrl(icons[0]),
    );
    expect(result.current).toBe("/icons/feed.png");
    const { result: result2 } = renderHook(() =>
      useAuthedImageUrl(icons[1]),
    );
    expect(result2.current).toBe("data:image/png;base64,AAA");
    expect(FakeImage.instances).toHaveLength(0);
  });

  it("App 模式带 Bearer token 取图并返回 blob URL", async () => {
    vi.stubEnv("VITE_API_URL", "http://192.168.1.5:8090");
    vi.resetModules();
    localStorage.setItem("krss_auth_token", "tok-123");
    const blob = new Blob(["img"], { type: "image/png" });
    const fetchSpy = vi.fn().mockResolvedValue({ ok: true, blob: async () => blob });
    vi.stubGlobal("fetch", fetchSpy);
    vi.stubGlobal(
      "URL",
      Object.assign(URL, {
        createObjectURL: vi.fn(() => "blob:mock-1"),
        revokeObjectURL: vi.fn(),
      }),
    );
    const { useAuthedImageUrl } = await import("./use-authed-image");
    const { result } = renderHook(() =>
      useAuthedImageUrl("http://192.168.1.5:8090/api/proxy/image/abc"),
    );
    await waitFor(() => expect(result.current).toBe("blob:mock-1"));
    expect(fetchSpy).toHaveBeenCalledWith(
      "http://192.168.1.5:8090/api/proxy/image/abc",
      expect.objectContaining({ headers: { Authorization: "Bearer tok-123" } }),
    );
    localStorage.removeItem("krss_auth_token");
  });

  it("blob 缓存有上限：超出后回收最旧的 URL（复审 P2）", async () => {
    vi.stubEnv("VITE_API_URL", "http://192.168.1.5:8090");
    vi.resetModules();
    localStorage.setItem("krss_auth_token", "tok-123");
    let n = 0;
    const revoke = vi.fn();
    const fetchSpy = vi.fn().mockImplementation(async () => ({
      ok: true,
      blob: async () => new Blob(["img"], { type: "image/png" }),
    }));
    vi.stubGlobal("fetch", fetchSpy);
    vi.stubGlobal(
      "URL",
      Object.assign(URL, {
        createObjectURL: vi.fn(() => `blob:lru-${++n}`),
        revokeObjectURL: revoke,
      }),
    );
    const { getAuthedImageUrl } = await import("./use-authed-image");
    for (let i = 0; i < 70; i++) {
      await getAuthedImageUrl(
        `http://192.168.1.5:8090/api/proxy/image/${i}`,
      );
    }
    // 上限 64：至少回收 6 个，且回收的是最早那批
    expect(revoke.mock.calls.length).toBeGreaterThanOrEqual(6);
    expect(revoke).toHaveBeenCalledWith("blob:lru-1");
    localStorage.removeItem("krss_auth_token");
  });

  it("clearAuthedImageCache 会 revoke 全部 blob URL（登出清理，复审 P2）", async () => {
    vi.stubEnv("VITE_API_URL", "http://192.168.1.5:8090");
    vi.resetModules();
    localStorage.setItem("krss_auth_token", "tok-123");
    const revoke = vi.fn();
    const fetchSpy = vi.fn().mockResolvedValue({
      ok: true,
      blob: async () => new Blob(["img"], { type: "image/png" }),
    });
    vi.stubGlobal("fetch", fetchSpy);
    vi.stubGlobal(
      "URL",
      Object.assign(URL, {
        createObjectURL: vi.fn(() => "blob:clear-me"),
        revokeObjectURL: revoke,
      }),
    );
    const { getAuthedImageUrl, clearAuthedImageCache } = await import(
      "./use-authed-image"
    );
    await getAuthedImageUrl("http://192.168.1.5:8090/api/proxy/image/a");
    clearAuthedImageCache();
    expect(revoke).toHaveBeenCalledWith("blob:clear-me");
    localStorage.removeItem("krss_auth_token");
  });

  it("批量图集：App 模式逐张取回 blob URL，保持顺序", async () => {
    vi.stubEnv("VITE_API_URL", "http://192.168.1.5:8090");
    vi.resetModules();
    localStorage.setItem("krss_auth_token", "tok-123");
    let n = 0;
    const fetchSpy = vi.fn().mockImplementation(async () => ({
      ok: true,
      blob: async () => new Blob(["img"], { type: "image/png" }),
    }));
    vi.stubGlobal("fetch", fetchSpy);
    vi.stubGlobal(
      "URL",
      Object.assign(URL, {
        createObjectURL: vi.fn(() => `blob:mock-${++n}`),
        revokeObjectURL: vi.fn(),
      }),
    );
    const { useAuthedImageUrls } = await import("./use-authed-image");
    const { result } = renderHook(() =>
      useAuthedImageUrls([
        "http://192.168.1.5:8090/api/proxy/image/a",
        "http://192.168.1.5:8090/api/proxy/image/b",
      ]),
    );
    await waitFor(() =>
      expect(result.current).toEqual(["blob:mock-1", "blob:mock-2"]),
    );
    expect(fetchSpy).toHaveBeenCalledTimes(2);
    localStorage.removeItem("krss_auth_token");
  });
});
