import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, render, waitFor } from "@testing-library/react";

/**
 * App（自定义 scheme）里 `<video src>` 带不上 Authorization 头、跨站也不带 cookie：
 * 视频地址改为把登录 token 附在代理 URL 查询串上直连（与音频同一先例），不再整段 fetch
 * 成 blob —— blob 拿不到流式/Range，拖动进度条会重新整段下载。这里锁住新播放器沿用这条
 * 直连路径。
 */
afterEach(() => {
  cleanup();
  localStorage.clear();
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  vi.resetModules();
});

describe("ArticleVideo · source-only（App 鉴权）", () => {
  it(
    "首个 source 解析成带 query token 的代理 URL 直连，不做鉴权 blob、不渲染 source 子节点",
    async () => {
      vi.stubEnv("VITE_API_URL", "http://192.168.1.5:8090");
      vi.resetModules();
      localStorage.setItem("krss_auth_token", "tok-app");

      const fetchSpy = vi.fn().mockResolvedValue({
        ok: true,
        blob: async () => new Blob(["video"], { type: "video/mp4" }),
      });
      vi.stubGlobal("fetch", fetchSpy);

      const { ArticleVideo } = await import("./article-video");
      const { container } = render(
        <ArticleVideo>
          <source src="https://example.com/v.mp4" type="video/mp4" />
        </ArticleVideo>,
      );

      await waitFor(
        () => {
          expect(container.querySelector("video")?.getAttribute("src")).toBeTruthy();
        },
        { timeout: 20000 },
      );
      const video = container.querySelector("video") as HTMLVideoElement;
      const src = video.getAttribute("src") ?? "";

      // App 基址前缀 + 媒体代理 + query token 直连
      expect(src.startsWith("http://192.168.1.5:8090/api/proxy/image/")).toBe(true);
      expect(src).toContain("token=tok-app");
      // 不再走整段 fetch blob
      expect(fetchSpy).not.toHaveBeenCalled();
      // App 内不再渲染带 http 地址的 source 子节点
      expect(video.querySelector("source")).toBeNull();
    },
    30000,
  );
});
