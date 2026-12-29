import { afterEach, beforeEach, describe, expect, it, vi, type Mock } from "vitest";

import {
  isProxyImageUrl,
  resetProxyImageScheduler,
  scheduleProxyImage,
  setProxyImageConcurrency,
  type ProxyImageLoader,
} from "./proxy-image-scheduler";

/**
 * 代理图片并发调度器的单测：并发上限、两级优先级、去重、取消、非代理 URL 放行。
 * 用可控的 loader 替代真实 fetch / `new Image()`，方便断言在跑数量与取消信号。
 */

/** 把微任务队列推干净，让调度器的 pump / finish 链路跑完 */
async function flush(): Promise<void> {
  await Promise.resolve();
  await Promise.resolve();
}

interface ControlledLoader {
  loader: Mock<ProxyImageLoader>;
  /** 逐个释放在跑任务的收尾函数 */
  resolvers: Array<() => void>;
  stats: { active: number; maxActive: number };
}

function makeControlledLoader(onStart?: (url: string) => void): ControlledLoader {
  const resolvers: Array<() => void> = [];
  const stats = { active: 0, maxActive: 0 };
  const loader = vi.fn<ProxyImageLoader>((url, signal) => {
    onStart?.(url);
    stats.active += 1;
    stats.maxActive = Math.max(stats.maxActive, stats.active);
    return new Promise<boolean>((resolve) => {
      resolvers.push(() => {
        stats.active -= 1;
        resolve(true);
      });
      signal.addEventListener("abort", () => {
        stats.active -= 1;
        resolve(false);
      });
    });
  });
  return { loader, resolvers, stats };
}

describe("isProxyImageUrl", () => {
  it("识别同源相对路径与 App 绝对路径的代理图片", () => {
    expect(isProxyImageUrl("/api/proxy/image/abc?ref=xyz")).toBe(true);
    expect(
      isProxyImageUrl("http://192.168.1.5:8090/api/proxy/image/abc"),
    ).toBe(true);
  });

  it("放行 data: / blob: / 普通外链 / 图标", () => {
    expect(isProxyImageUrl("data:image/png;base64,iVBORw0KGgo=")).toBe(false);
    expect(isProxyImageUrl("blob:http://localhost/x")).toBe(false);
    expect(isProxyImageUrl("https://cdn.example.com/a.jpg")).toBe(false);
    expect(isProxyImageUrl("/icons/feed-icon.png")).toBe(false);
    expect(isProxyImageUrl(undefined)).toBe(false);
  });
});

describe("scheduleProxyImage", () => {
  beforeEach(() => {
    resetProxyImageScheduler();
    setProxyImageConcurrency(2);
  });

  afterEach(() => {
    resetProxyImageScheduler();
  });

  it("并发严格不超过配置值：6 个任务最多 2 个在跑", async () => {
    const { loader, resolvers, stats } = makeControlledLoader();
    const urls = Array.from({ length: 6 }, (_, i) => `/api/proxy/image/${i}`);

    const promises = urls.map((url) => scheduleProxyImage(url, { load: loader }));
    await flush();

    expect(stats.active).toBe(2);
    expect(stats.maxActive).toBe(2);
    expect(loader).toHaveBeenCalledTimes(2);

    // 逐个释放在跑任务，确认后续依次补槽、全程不冒出超并发
    while (resolvers.length > 0) {
      resolvers.shift()!();
      await flush();
    }
    await Promise.all(promises);
    expect(stats.maxActive).toBe(2);
    expect(loader).toHaveBeenCalledTimes(6);
  });

  it("同一 URL 去重：在途合并，loader 只发一次", async () => {
    const { loader, resolvers } = makeControlledLoader();

    const p1 = scheduleProxyImage("/api/proxy/image/same", { load: loader });
    const p2 = scheduleProxyImage("/api/proxy/image/same", { load: loader });
    await flush();
    expect(loader).toHaveBeenCalledTimes(1);

    resolvers[0]!();
    await expect(p1).resolves.toBe("/api/proxy/image/same");
    await expect(p2).resolves.toBe("/api/proxy/image/same");

    // 已加载集合命中：第二次全新调度不再进池
    const second = makeControlledLoader();
    await expect(
      scheduleProxyImage("/api/proxy/image/same", { load: second.loader }),
    ).resolves.toBe("/api/proxy/image/same");
    expect(second.loader).not.toHaveBeenCalled();
  });

  it("渲染（high）优先于预热（low）：都在排队时 high 先占槽", async () => {
    setProxyImageConcurrency(1);
    const blocker = makeControlledLoader();
    const started: string[] = [];
    const tracked = makeControlledLoader((url) => started.push(url));

    // 先占住唯一槽位
    const blocking = scheduleProxyImage("/api/proxy/image/block", {
      load: blocker.loader,
    });
    await flush();

    // 槽位满着时再入队：low 先、high 后
    const low = scheduleProxyImage("/api/proxy/image/low", {
      priority: "low",
      load: tracked.loader,
    });
    const high = scheduleProxyImage("/api/proxy/image/high", {
      priority: "high",
      load: tracked.loader,
    });
    await flush();
    expect(started).toEqual([]);

    // 释放 blocker：high 应先于 low 启动
    blocker.resolvers.shift()!();
    await flush();
    expect(started[0]).toBe("/api/proxy/image/high");

    tracked.resolvers.shift()!();
    await flush();
    expect(started).toEqual(["/api/proxy/image/high", "/api/proxy/image/low"]);
    tracked.resolvers.shift()!();
    await Promise.all([low, high, blocking]);
  });

  it("低优先级预热走同一并发池，不绕过信号量", async () => {
    const { loader, resolvers } = makeControlledLoader();

    // 占满两个 high 槽位
    const high1 = scheduleProxyImage("/api/proxy/image/h1", { load: loader });
    const high2 = scheduleProxyImage("/api/proxy/image/h2", { load: loader });
    const low1 = scheduleProxyImage("/api/proxy/image/warm", {
      priority: "low",
      load: loader,
    });
    await flush();
    expect(loader).toHaveBeenCalledTimes(2);

    resolvers.shift()!();
    resolvers.shift()!();
    await flush();
    expect(loader).toHaveBeenCalledTimes(3);

    while (resolvers.length > 0) resolvers.shift()!();
    await Promise.all([high1, high2, low1]);
  });

  it("取消排队中的任务：移出队列，resolve null，不发请求", async () => {
    const blocker = makeControlledLoader();
    const { loader, resolvers } = makeControlledLoader();
    const controller = new AbortController();

    // 占满两个槽位
    const b1 = scheduleProxyImage("/api/proxy/image/b1", { load: blocker.loader });
    const b2 = scheduleProxyImage("/api/proxy/image/b2", { load: blocker.loader });
    await flush();

    const pending = scheduleProxyImage("/api/proxy/image/cancel", {
      signal: controller.signal,
      load: loader,
    });
    controller.abort();
    await expect(pending).resolves.toBeNull();
    expect(loader).not.toHaveBeenCalled();

    blocker.resolvers.forEach((r) => r());
    await Promise.all([b1, b2]);
    expect(resolvers).toHaveLength(0);
  });

  it("取消在跑任务：abort 信号透传给 loader，任务收口让出槽位", async () => {
    const { loader } = makeControlledLoader();
    const controller = new AbortController();

    const running = scheduleProxyImage("/api/proxy/image/abort", {
      signal: controller.signal,
      load: loader,
    });
    await flush();
    expect(loader).toHaveBeenCalledTimes(1);
    const signal = loader.mock.calls[0]![1] as AbortSignal;
    expect(signal.aborted).toBe(false);

    controller.abort();
    await expect(running).resolves.toBeNull();
    expect(signal.aborted).toBe(true);
  });

  it("非代理 URL 不进池：原样返回，loader 不被调用", async () => {
    const { loader } = makeControlledLoader();

    await expect(
      scheduleProxyImage("data:image/png;base64,AAA", { load: loader }),
    ).resolves.toBe("data:image/png;base64,AAA");
    await expect(
      scheduleProxyImage("https://cdn.example.com/a.jpg", { load: loader }),
    ).resolves.toBe("https://cdn.example.com/a.jpg");
    await expect(
      scheduleProxyImage("/icons/feed.png", { load: loader }),
    ).resolves.toBe("/icons/feed.png");
    expect(loader).not.toHaveBeenCalled();
  });
});
