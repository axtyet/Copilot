import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * 50-2：预载时顺手把正文头几张图 warm 进（浏览器 + 后端代理）缓存。
 *
 * 改走代理图片调度器的低优先级队列：这里 mock 调度器，断言
 *  - 只 warm 前 N 张、走代理 URL；
 *  - 优先级为 low，且透传取消信号；
 *  - data: 跳过、limit=0 不做事、App 构建跳过。
 */

const { mockScheduleProxyImage } = vi.hoisted(() => ({
  mockScheduleProxyImage: vi.fn(),
}));

vi.mock("./proxy-image-scheduler", () => ({
  scheduleProxyImage: mockScheduleProxyImage,
}));

describe("warmEntryImages", () => {
  beforeEach(() => {
    mockScheduleProxyImage.mockReset();
    vi.resetModules();
    vi.stubEnv("VITE_API_URL", "");
  });

  afterEach(() => {
    vi.unstubAllEnvs();
  });

  const html = (srcs: string[]) =>
    `<p>x</p>${srcs.map((s) => `<img src="${s}">`).join("")}`;

  it("只 warm 前 N 张，低优先级排队，走 /api/proxy/image 地址", async () => {
    const { warmEntryImages: warm } = await import("./warm-images");
    warm(
      html([
        "https://cdn.example.com/1.png",
        "https://cdn.example.com/2.png",
        "https://cdn.example.com/3.png",
        "https://cdn.example.com/4.png",
      ]),
      "https://example.com/post",
      3,
    );

    expect(mockScheduleProxyImage).toHaveBeenCalledTimes(3);
    for (const call of mockScheduleProxyImage.mock.calls) {
      expect(call[0]).toContain("/api/proxy/image/");
      expect(call[1]).toMatchObject({ priority: "low" });
    }
    // 第 4 张不该被拉
    expect(
      mockScheduleProxyImage.mock.calls.some((c) => c[0].includes("4.png")),
    ).toBe(false);
  });

  it("透传取消信号给调度器", async () => {
    const { warmEntryImages: warm } = await import("./warm-images");
    const controller = new AbortController();
    warm(
      html(["https://cdn.example.com/a.png"]),
      "https://example.com/post",
      undefined,
      controller.signal,
    );
    expect(mockScheduleProxyImage).toHaveBeenCalledWith(
      expect.any(String),
      expect.objectContaining({ priority: "low", signal: controller.signal }),
    );
  });

  it("正文没有图 / content 为空 → 一个都不入队", async () => {
    const { warmEntryImages: warm } = await import("./warm-images");
    warm(html([]), "https://example.com/post");
    warm(null, "https://example.com/post");
    warm(undefined, undefined);
    expect(mockScheduleProxyImage).not.toHaveBeenCalled();
  });

  it("data: 图跳过（没有出网取的必要）", async () => {
    const { warmEntryImages: warm } = await import("./warm-images");
    warm(
      '<img src="data:image/png;base64,iVBORw0KGgo="><img src="https://cdn.example.com/a.png">',
      "https://example.com/post",
    );
    expect(mockScheduleProxyImage).toHaveBeenCalledTimes(1);
    expect(mockScheduleProxyImage.mock.calls[0]![0]).toContain(
      "/api/proxy/image/",
    );
  });

  it("limit=0 时不做事", async () => {
    const { warmEntryImages: warm } = await import("./warm-images");
    warm(html(["https://cdn.example.com/1.png"]), "https://e.com", 0);
    expect(mockScheduleProxyImage).not.toHaveBeenCalled();
  });

  it("App 构建（VITE_API_URL 非空）跳过预热：Image 带不了 Authorization", async () => {
    vi.stubEnv("VITE_API_URL", "http://192.168.1.5:8090");
    const { warmEntryImages: warm } = await import("./warm-images");
    warm(html(["https://cdn.example.com/a.png"]), "https://example.com/post");
    expect(mockScheduleProxyImage).not.toHaveBeenCalled();
  });
});
