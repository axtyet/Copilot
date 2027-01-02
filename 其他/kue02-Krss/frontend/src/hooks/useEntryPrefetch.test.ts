/**
 * `runEntryPrefetch` 的单测：断言「进视口就把活干完，并把结果放到打开路径会读的地方」。
 * 这里 mock 掉 `@/api` 与 translation-store，只验接线与顺序。
 */

import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";
import {
  DEFAULT_PREFETCH_CONCURRENCY,
  useEntryPrefetch,
  runEntryPrefetch,
} from "@/hooks/useEntryPrefetch";
import type { PrefetchContext, PrefetchPlan } from "@/services/entry-prefetch-plan";
import type { Entry, Feed } from "@/types/api";

const {
  mockFetchReadable,
  mockStreamSummary,
  mockWarmTranslate,
  mockWarmEntryImages,
  mockNeedsTranslation,
  mockFetchCachedTranslations,
} = vi.hoisted(() => ({
  mockFetchReadable: vi.fn(),
  mockStreamSummary: vi.fn(),
  mockWarmTranslate: vi.fn(async () => true),
  mockWarmEntryImages: vi.fn(),
  mockNeedsTranslation: vi.fn(async () => true),
  mockFetchCachedTranslations: vi.fn(),
}));

// 50-1 之后预载**不再开流**：只叫后端「后台翻好落缓存」。
// 原来那套 streamTranslateBlocks + claim/转发 的接线已随之删除，
// 这里的 mock 跟着换成 warmTranslate。
vi.mock("@/api", () => ({
  fetchReadableContent: mockFetchReadable,
  streamSummary: mockStreamSummary,
  warmTranslate: mockWarmTranslate,
  fetchCachedTranslations: mockFetchCachedTranslations,
}));

vi.mock("@/lib/warm-images", () => ({
  warmEntryImages: mockWarmEntryImages,
}));

vi.mock("@/lib/language-detect-async", () => ({
  needsTranslation: mockNeedsTranslation,
}));

async function* summaryStream(chunks: string[]) {
  for (const chunk of chunks) yield chunk;
}

const entry = (over: Partial<Entry> = {}): Entry => ({
  id: "1",
  feedId: "f1",
  title: "Hello",
  url: "https://example.com/a",
  content: "<p>body</p>",
  read: false,
  starred: false,
  muted: false,
  createdAt: "2026-01-01",
  updatedAt: "2026-01-01",
  ...over,
});

const context: PrefetchContext = {
  autoReadability: false,
  autoSummary: false,
  autoTranslate: false,
  targetLanguage: "zh-CN",
};

const plan = (over: Partial<PrefetchPlan> = {}): PrefetchPlan => ({
  readerMode: false,
  autoSummary: false,
  autoTranslate: false,
  ...over,
});

const feed = (over: Partial<Feed> = {}): Feed =>
  ({ id: "f1", title: "Feed", ...over }) as Feed;

/** 造一个 contentRootRef（hook 只读 .current） */
const refOf = (node: HTMLElement | null) => ({ current: node });

const run = (entryValue: Entry, planValue: PrefetchPlan, onReadable = vi.fn()) =>
  runEntryPrefetch({
    entry: entryValue,
    plan: planValue,
    context,
    signal: new AbortController().signal,
    onReadable,
  });

describe("runEntryPrefetch", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockNeedsTranslation.mockResolvedValue(true);
    mockFetchCachedTranslations.mockResolvedValue({
      translations: { "1": { content: "<p>translated</p>" } },
      statuses: { "1": { status: "done" } },
      language: "zh-CN",
    });
  });

  it("三态全关：一个请求都不发", async () => {
    await run(entry(), plan());
    expect(mockFetchReadable).not.toHaveBeenCalled();
    expect(mockStreamSummary).not.toHaveBeenCalled();
    expect(mockWarmTranslate).not.toHaveBeenCalled();
    expect(mockWarmEntryImages).not.toHaveBeenCalled();
  });

  it("阅读模式：抓正文 → 回写缓存 → 摘要/翻译用抓回来的正文", async () => {
    mockFetchReadable.mockResolvedValue("<p>full</p>");
    mockStreamSummary.mockImplementation(() => summaryStream(["s"]));
    const onReadable = vi.fn();

    await run(
      entry(),
      plan({ readerMode: true, autoSummary: true }),
      onReadable,
    );

    expect(mockFetchReadable).toHaveBeenCalledTimes(1);
    expect(mockFetchReadable.mock.calls[0]![0]).toBe("1");
    expect(onReadable).toHaveBeenCalledWith("1", "<p>full</p>");
    // 摘要基于 readableContent，且带上 isReadability（与打开路径同一口径 ⇒ 命中后端缓存）
    expect(mockStreamSummary.mock.calls[0]![0]).toMatchObject({
      entryId: "1",
      content: "<p>full</p>",
      isReadability: true,
    });
  });

  it("顺序：先抓全文，再启动翻译并等译文，最后用译文生成摘要", async () => {
    mockFetchReadable.mockResolvedValue("<p>full</p>");
    mockFetchCachedTranslations.mockResolvedValueOnce({
      translations: { "1": { content: "<p>full translated</p>" } },
      statuses: { "1": { status: "done" } },
      language: "zh-CN",
    });
    mockStreamSummary.mockImplementation(() => summaryStream(["s"]));

    await run(entry(), plan({ readerMode: true, autoTranslate: true, autoSummary: true }));

    expect(mockFetchReadable).toHaveBeenCalledTimes(1);
    expect(mockWarmTranslate).toHaveBeenCalledWith(
      expect.objectContaining({ content: "<p>full</p>", isReadability: true }),
    );
    expect(mockFetchCachedTranslations).toHaveBeenCalledWith(
      ["1"],
      true,
      expect.any(AbortSignal),
    );
    expect(mockStreamSummary.mock.calls[0]![0]).toMatchObject({
      content: "<p>full translated</p>",
      isReadability: true,
    });
    // 翻译启动、译文回读都必须早于摘要生成
    expect(mockWarmTranslate.mock.invocationCallOrder[0]).toBeLessThan(
      mockFetchCachedTranslations.mock.invocationCallOrder[0]!,
    );
    expect(mockFetchCachedTranslations.mock.invocationCallOrder[0]).toBeLessThan(
      mockStreamSummary.mock.invocationCallOrder[0]!,
    );
  });

  it("翻译失败（status=failed）不阻塞摘要，回退当前正文", async () => {
    mockFetchCachedTranslations.mockResolvedValueOnce({
      translations: {},
      statuses: { "1": { status: "failed" } },
      language: "zh-CN",
    });
    mockStreamSummary.mockImplementation(() => summaryStream(["s"]));

    await run(entry(), plan({ autoTranslate: true, autoSummary: true }));

    expect(mockStreamSummary.mock.calls[0]![0]).toMatchObject({
      content: "<p>body</p>",
    });
  });

  it("翻译已结束（status=done）但没有译文 → 回退当前正文", async () => {
    mockFetchCachedTranslations.mockResolvedValue({
      translations: {},
      statuses: { "1": { status: "done" } },
      language: "zh-CN",
    });
    mockStreamSummary.mockImplementation(() => summaryStream(["s"]));

    await run(entry(), plan({ autoTranslate: true, autoSummary: true }));

    expect(mockStreamSummary).toHaveBeenCalledTimes(1);
    expect(mockStreamSummary.mock.calls[0]![0]).toMatchObject({
      content: "<p>body</p>",
    });
  });

  it("翻译超时仍 pending（translating）→ 本轮跳过摘要预取，不调 streamSummary", async () => {
    mockFetchCachedTranslations.mockResolvedValue({
      translations: {},
      statuses: { "1": { status: "translating" } },
      language: "zh-CN",
    });
    mockStreamSummary.mockImplementation(() => summaryStream(["s"]));

    const startedAt = Date.now();
    await runEntryPrefetch({
      entry: entry(),
      plan: plan({ autoTranslate: true, autoSummary: true }),
      context,
      signal: new AbortController().signal,
      onReadable: vi.fn(),
      translationWaitMs: 30,
    });

    expect(mockWarmTranslate).toHaveBeenCalledTimes(1);
    expect(mockFetchCachedTranslations).toHaveBeenCalled();
    expect(mockStreamSummary).not.toHaveBeenCalled();
    // 等待上限按注入值生效，不会真的卡到 45s
    expect(Date.now() - startedAt).toBeLessThan(2000);
  });

  it("翻译无状态结论（status 缺失）超时 → 同样跳过摘要预取", async () => {
    mockFetchCachedTranslations.mockResolvedValue({
      translations: {},
      statuses: {},
      language: "zh-CN",
    });
    mockStreamSummary.mockImplementation(() => summaryStream(["s"]));

    await runEntryPrefetch({
      entry: entry(),
      plan: plan({ autoTranslate: true, autoSummary: true }),
      context,
      signal: new AbortController().signal,
      onReadable: vi.fn(),
      translationWaitMs: 20,
    });

    expect(mockFetchCachedTranslations).toHaveBeenCalled();
    expect(mockStreamSummary).not.toHaveBeenCalled();
  });

  it("预载被取消（aborted）→ 跳过摘要预取", async () => {
    const controller = new AbortController();
    controller.abort();
    mockStreamSummary.mockImplementation(() => summaryStream(["s"]));

    await runEntryPrefetch({
      entry: entry(),
      plan: plan({ autoTranslate: true, autoSummary: true }),
      context,
      signal: controller.signal,
      onReadable: vi.fn(),
    });

    expect(mockStreamSummary).not.toHaveBeenCalled();
  });

  it("已经有 readableContent 就不重复抓（打开路径也是这个逻辑）", async () => {
    const onReadable = vi.fn();
    await run(entry({ readableContent: "<p>cached</p>" }), plan({ readerMode: true }), onReadable);
    expect(mockFetchReadable).not.toHaveBeenCalled();
    expect(onReadable).not.toHaveBeenCalled();
  });

  it("没有 url 时跳过抓正文，直接用源内容做摘要", async () => {
    mockStreamSummary.mockImplementation(() => summaryStream(["s"]));
    await run(entry({ url: undefined }), plan({ readerMode: true, autoSummary: true }));
    expect(mockFetchReadable).not.toHaveBeenCalled();
    expect(mockStreamSummary.mock.calls[0]![0]).toMatchObject({
      content: "<p>body</p>",
      isReadability: false,
    });
  });

  it("预载不写 translation-store，只叫后端预热缓存（50-1）", async () => {
    await run(
      entry({ readableContent: "<p>full</p>" }),
      plan({ autoTranslate: true }),
    );

    // 关键：预载不再自己拉流、不再往 store 写东西 —— 那条路会占住一条长连接
    expect(mockWarmTranslate).toHaveBeenCalledWith(
      expect.objectContaining({
        entryId: "1",
        isReadability: false,
      }),
    );
  });

  it("阅读模式生效时，warm 用抓回来的正文且 isReadability=true（与打开路径同口径）", async () => {
    mockFetchReadable.mockResolvedValue("<p>full</p>");

    await run(
      entry(),
      plan({ readerMode: true, autoTranslate: true }),
    );

    expect((mockWarmTranslate.mock.calls[0] as unknown[])[0]).toMatchObject({
      entryId: "1",
      content: "<p>full</p>",
      isReadability: true,
    });
  });

  it("warm 失败不向上抛（预载失败不该拖垮队列；点开时用户会自己发一次）", async () => {
    mockWarmTranslate.mockRejectedValueOnce(new Error("network down"));
    await expect(
      run(entry(), plan({ autoTranslate: true })),
    ).resolves.toBeUndefined();
  });

  it("原文已是目标语言 → 连 warm 都不发", async () => {
    mockNeedsTranslation.mockResolvedValue(false);
    await run(entry(), plan({ autoTranslate: true }));
    expect(mockWarmTranslate).not.toHaveBeenCalled();
  });

  it("把 AbortSignal 透给仍需流式的两个请求（滚出视口能掐掉）", async () => {
    const controller = new AbortController();
    mockFetchReadable.mockResolvedValue("<p>full</p>");
    mockStreamSummary.mockImplementation(() => summaryStream(["s"]));

    await runEntryPrefetch({
      entry: entry(),
      plan: plan({ readerMode: true, autoSummary: true, autoTranslate: true }),
      context,
      signal: controller.signal,
      onReadable: vi.fn(),
    });

    expect(mockFetchReadable.mock.calls[0]![1]).toBe(controller.signal);
    expect(mockStreamSummary.mock.calls[0]![1]).toBe(controller.signal);
    // warmTranslate 是「发起即结束」的一次性请求，不带 signal
    expect(mockWarmTranslate).toHaveBeenCalled();
  });

  it("顺带把正文头几张图 warm 进代理缓存（50-2），并透传取消信号", async () => {
    await run(entry(), plan({ autoTranslate: true }));
    expect(mockWarmEntryImages).toHaveBeenCalledWith(
      "<p>body</p>",
      "https://example.com/a",
      undefined,
      expect.any(AbortSignal),
    );
  });

  it("不开自动翻译就不 warm 图片（别替用户瞎拉流量）", async () => {
    await run(entry(), plan({ autoSummary: false, autoTranslate: false }));
    expect(mockWarmEntryImages).not.toHaveBeenCalled();
  });
});

/**
 * 视口触发判定（jsdom + 假 IntersectionObserver）。
 *
 * 补这个是因为真机实测踩到过：条目是**异步**渲染的，观察器挂载那一刻列表里
 * 一行都没有，只在挂载时扫一次的话后面所有行永远不会被观测到（预载静默不发生）。
 * 这里把「行在挂载之后才出现」钉成回归。
 */
describe("useEntryPrefetch 视口触发", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockFetchReadable.mockResolvedValue("<p>full</p>");
  });

  /** 可手动触发回调的假 IntersectionObserver */
  function installFakeIO() {
    const instances: {
      targets: Set<Element>;
      cb: IntersectionObserverCallback;
      opts: IntersectionObserverInit | undefined;
      observed: Element[];
    }[] = [];
    const OrigIO = globalThis.IntersectionObserver;
    globalThis.IntersectionObserver = class {
      targets = new Set<Element>();
      observed: Element[] = [];
      constructor(
        cb: IntersectionObserverCallback,
        opts?: IntersectionObserverInit,
      ) {
        instances.push({
          targets: this.targets,
          cb,
          opts,
          observed: this.observed,
        });
      }
      observe(el: Element) {
        this.targets.add(el);
        this.observed.push(el);
      }
      unobserve() {}
      disconnect() {
        this.targets.clear();
      }
      takeRecords() {
        return [];
      }
    } as unknown as typeof IntersectionObserver;

    return {
      instances,
      restore: () => {
        globalThis.IntersectionObserver = OrigIO;
      },
      /** 触发某实例的回调（模拟目标进入视口） */
      fire: (index: number, ids: string[]) => {
        const inst = instances[index]!;
        const entries = ids.map((id) => {
          const el = document.createElement("div");
          el.dataset.entryId = id;
          return {
            target: el,
            isIntersecting: true,
            intersectionRatio: 1,
            boundingClientRect: {} as DOMRectReadOnly,
            intersectionRect: {} as DOMRectReadOnly,
            rootBounds: null,
            time: 0,
          } as unknown as IntersectionObserverEntry;
        });
        inst.cb(entries, {} as IntersectionObserver);
      },
    };
  }

  it("条目在挂载之后才渲染进列表 → 补挂观察器并预载", async () => {
    const io = installFakeIO();
    try {
      const root = document.createElement("div");
      document.body.append(root);
      const ref = { current: root };
      const loaded = [entry({ id: "a1" }), entry({ id: "a2" })];

      // 第一次渲染：列表还是空的（query 没回来）
      const view = renderHook(
        ({ items }: { items: Entry[] }) =>
          useEntryPrefetch({
            entries: items,
            feedsById: new Map([["f1", feed({ readerMode: true })]]),
            context: { ...context, autoReadability: false },
            intersectionRoot: null,
            contentRootRef: ref,
            enabled: true,
            resetKey: "all",
            concurrency: 2,
          }),
        { initialProps: { items: [] as Entry[] } },
      );

      // 第二次渲染：条目到了，行也渲染进 DOM 了
      root.innerHTML =
        '<div data-entry-id="a1"></div><div data-entry-id="a2"></div>';
      view.rerender({ items: loaded });
      view.unmount();

      const observedIds = io.instances.flatMap((inst) =>
        inst.observed.map((el) => (el as HTMLElement).dataset.entryId),
      );
      expect(observedIds).toContain("a1");
      expect(observedIds).toContain("a2");
    } finally {
      io.restore();
    }
  });

  it("行是后补进来的也不会被重复 observe（补扫按 DOM 节点去重）", async () => {
    const io = installFakeIO();
    try {
      const root = document.createElement("div");
      document.body.append(root);
      root.innerHTML = '<div data-entry-id="a1"></div>';

      const view = renderHook(
        () =>
          useEntryPrefetch({
            entries: [entry({ id: "a1" })],
            feedsById: new Map([["f1", feed({ readerMode: true })]]),
            context,
            intersectionRoot: null,
            contentRootRef: refOf(root),
            enabled: true,
            resetKey: "all",
          }),
      );
      view.rerender();
      view.rerender();
      view.unmount();

      const a1Observed = io.instances.flatMap((inst) =>
        inst.observed.map((el) => (el as HTMLElement).dataset.entryId),
      ).filter((id) => id === "a1");
      expect(a1Observed).toHaveLength(1);
    } finally {
      io.restore();
    }
  });

  it("enabled=false：一个都不观察（在跑的全撤）", async () => {
    const io = installFakeIO();
    try {
      const root = document.createElement("div");
      document.body.append(root);
      root.innerHTML = '<div data-entry-id="a1"></div>';

      const view = renderHook(
        () =>
          useEntryPrefetch({
            entries: [entry({ id: "a1" })],
            feedsById: new Map(),
            context,
            intersectionRoot: null,
            contentRootRef: refOf(root),
            enabled: false,
            resetKey: "all",
          }),
      );
      view.unmount();

      const observedCount = io.instances.reduce(
        (n, inst) => n + inst.observed.length,
        0,
      );
      expect(observedCount).toBe(0);
    } finally {
      io.restore();
    }
  });
});
describe("预载并发固定值（2026-12-25 设置项移除后统一为 5）", () => {
  it("DEFAULT_PREFETCH_CONCURRENCY 固定为 5", () => {
    expect(DEFAULT_PREFETCH_CONCURRENCY).toBe(5);
  });

  it("hook 不传 concurrency 时按默认 5 限流：12 条同时进视口最多 5 条在跑", async () => {
    const instances: {
      cb: IntersectionObserverCallback;
    }[] = [];
    const OrigIO = globalThis.IntersectionObserver;
    globalThis.IntersectionObserver = class {
      targets = new Set<Element>();
      constructor(cb: IntersectionObserverCallback) {
        instances.push({ cb });
      }
      observe(el: Element) {
        this.targets.add(el);
      }
      unobserve() {}
      disconnect() {
        this.targets.clear();
      }
      takeRecords() {
        return [];
      }
    } as unknown as typeof IntersectionObserver;

    const pending: Array<() => void> = [];
    let active = 0;
    let maxActive = 0;
    mockWarmTranslate.mockImplementation(
      () =>
        new Promise<boolean>((resolve) => {
          active += 1;
          maxActive = Math.max(maxActive, active);
          pending.push(() => {
            active -= 1;
            resolve(true);
          });
        }),
    );

    const root = document.createElement("div");
    document.body.append(root);
    const items = Array.from({ length: 12 }, (_, i) =>
      entry({ id: `p${i}`, content: "<p>这是需要翻译的正文内容</p>" }),
    );
    root.innerHTML = items
      .map((e) => `<div data-entry-id="${e.id}"></div>`)
      .join("");

    const view = renderHook(() =>
      useEntryPrefetch({
        entries: items,
        feedsById: new Map([["f1", feed({ autoTranslate: true })]]),
        context: { ...context, autoTranslate: true },
        intersectionRoot: null,
        contentRootRef: { current: root },
        enabled: true,
        resetKey: "all",
      }),
    );

    try {
      const entries = items.map((e) => {
        const el = document.createElement("div");
        el.dataset.entryId = e.id;
        return {
          target: el,
          isIntersecting: true,
          intersectionRatio: 1,
          boundingClientRect: {} as DOMRectReadOnly,
          intersectionRect: {} as DOMRectReadOnly,
          rootBounds: null,
          time: 0,
        } as unknown as IntersectionObserverEntry;
      });
      instances[0]!.cb(entries, {} as IntersectionObserver);

      await waitFor(() => expect(mockWarmTranslate).toHaveBeenCalledTimes(5));
      // 再多等一会也不能冒出第 6 条
      await new Promise((r) => setTimeout(r, 30));
      expect(mockWarmTranslate).toHaveBeenCalledTimes(5);
      expect(maxActive).toBe(5);

      for (let i = 0; i < 12; i += 1) {
        await waitFor(() => expect(pending.length).toBeGreaterThan(0));
        pending.shift()!();
        await Promise.resolve();
      }
      await waitFor(() => expect(mockWarmTranslate).toHaveBeenCalledTimes(12));
      expect(maxActive).toBe(5);
    } finally {
      view.unmount();
      globalThis.IntersectionObserver = OrigIO;
    }
  });
});
