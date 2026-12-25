/**
 * `useListTitleTranslations` 的行为单测。
 *
 * 只钉最要紧、最容易翻车的语义：
 *   1. 只翻「自动翻译开启 + 语言检测说需要翻」的条目；
 *   2. 用户手动关闭 / store 已有译文的条目跳过；
 *   3. 不同 poolKey 的实例各带各的池、互不取消；
 *   4. resetKey 变化取消本池在飞批次；
 *   5. 无 containerRef 时最多翻前 20 条。
 *
 * 用真实 translation-store（断言 isDisabled / 已有译文这些门），只 mock 掉
 * 网络层 `translateArticlesBatch` 与异步语言检测。
 */

import { beforeEach, describe, expect, it, vi } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";
import type { Entry, Feed } from "@/types/api";
import {
  useListTitleTranslations,
  type UseListTitleTranslationsOptions,
} from "./useListTitleTranslations";
import {
  translationActions,
  useTranslationStore,
} from "@/stores/translation-store";

const {
  mockTranslateArticlesBatch,
  mockCancelBatchTranslations,
  mockNeedsListTranslation,
} = vi.hoisted(() => ({
  mockTranslateArticlesBatch: vi.fn<
    (
      articles: Array<{ id: string; title: string; summary: string | null }>,
      targetLanguage: string,
      poolKey?: string,
    ) => Promise<void>
  >(() => Promise.resolve()),
  mockCancelBatchTranslations: vi.fn<(poolKey: string) => void>(),
  mockNeedsListTranslation: vi.fn<
    (
      title: string | null | undefined,
      summary: string | null | undefined,
      targetLanguage: string,
    ) => Promise<boolean>
  >(async () => true),
}));

vi.mock("@/services/translation-service", () => ({
  translateArticlesBatch: mockTranslateArticlesBatch,
  cancelBatchTranslations: mockCancelBatchTranslations,
}));

vi.mock("@/lib/language-detect-async", () => ({
  needsListTranslation: mockNeedsListTranslation,
}));

function entry(id: string, over: Partial<Entry> = {}): Entry {
  return {
    id,
    feedId: "f1",
    title: `title-${id}`,
    content: "<p>body</p>",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...over,
  } as Entry;
}

function feed(id: string, over: Partial<Feed> = {}): Feed {
  return {
    id,
    title: id,
    url: "",
    type: "rss",
    createdAt: "2026-01-01T00:00:00Z",
    ...over,
  } as Feed;
}

function options(
  over: Partial<UseListTitleTranslationsOptions> = {},
): UseListTitleTranslationsOptions {
  return {
    entries: [],
    feedsById: new Map<string, Feed>(),
    autoTranslate: true,
    targetLanguage: "zh-CN",
    enabled: true,
    resetKey: "r1",
    poolKey: "list",
    ...over,
  };
}

/** 取最近一次 translateArticlesBatch 送出的条目 id 列表 */
function lastBatchIds(): string[] {
  const calls = mockTranslateArticlesBatch.mock.calls;
  const last = calls[calls.length - 1];
  const items = last?.[0] as Array<{ id: string }> | undefined;
  return (items ?? []).map((item) => item.id);
}

beforeEach(() => {
  vi.clearAllMocks();
  mockTranslateArticlesBatch.mockImplementation(() => Promise.resolve());
  mockCancelBatchTranslations.mockReset();
  mockNeedsListTranslation.mockReset();
  mockNeedsListTranslation.mockResolvedValue(true);
  useTranslationStore.setState({
    data: {},
    disabled: new Set<string>(),
    statuses: {},
    aiSummaryStatuses: {},
  });
});

describe("useListTitleTranslations：候选门", () => {
  it("只翻自动翻译开启且需要翻译的条目", async () => {
    // feed-2 订阅级关掉；e2 因三态门被挡在语言检测之前
    const feeds = new Map<string, Feed>([
      ["f2", feed("f2", { autoTranslate: false })],
    ]);
    // 只有 title-1 需要翻
    mockNeedsListTranslation.mockImplementation(async (title) =>
      title === "title-1",
    );
    const entries = [entry("1"), entry("2", { feedId: "f2" })];

    renderHook(() =>
      useListTitleTranslations(options({ entries, feedsById: feeds })),
    );

    await waitFor(() =>
      expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1),
    );
    expect(lastBatchIds()).toEqual(["1"]);
  });

  it("跳过被用户手动关闭（isDisabled）的条目", async () => {
    translationActions.disable("2");
    const entries = [entry("1"), entry("2")];

    renderHook(() => useListTitleTranslations(options({ entries })));

    await waitFor(() =>
      expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1),
    );
    expect(lastBatchIds()).toEqual(["1"]);
  });

  it("跳过 store 里已有译文标题的条目", async () => {
    translationActions.set("2", "zh-CN", { title: "已翻好的标题" });
    const entries = [entry("1"), entry("2")];

    renderHook(() => useListTitleTranslations(options({ entries })));

    await waitFor(() =>
      expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1),
    );
    expect(lastBatchIds()).toEqual(["1"]);
  });
});

describe("useListTitleTranslations：池隔离", () => {
  it("不同 poolKey 的实例各带自己的池、互不取消", async () => {
    const entries = [entry("1")];

    const picture = renderHook(
      ({ resetKey }) =>
        useListTitleTranslations(
          options({ entries, poolKey: "picture", resetKey }),
        ),
      { initialProps: { resetKey: "r1" } },
    );
    renderHook(() =>
      useListTitleTranslations(options({ entries, poolKey: "video" })),
    );

    await waitFor(() => {
      expect(mockTranslateArticlesBatch).toHaveBeenCalledWith(
        expect.anything(),
        "zh-CN",
        "picture",
      );
      expect(mockTranslateArticlesBatch).toHaveBeenCalledWith(
        expect.anything(),
        "zh-CN",
        "video",
      );
    });

    // picture 重置只应取消自己的池，不动 video
    mockCancelBatchTranslations.mockClear();
    picture.rerender({ resetKey: "r2" });
    await waitFor(() =>
      expect(mockCancelBatchTranslations).toHaveBeenCalledWith("picture"),
    );
    expect(mockCancelBatchTranslations).not.toHaveBeenCalledWith("video");
  });
});

describe("useListTitleTranslations：取消与退化为前 20", () => {
  it("resetKey 变化会取消本池在飞批次", async () => {
    const { rerender } = renderHook(
      ({ resetKey }) =>
        useListTitleTranslations(
          options({ entries: [entry("1")], poolKey: "rows", resetKey }),
        ),
      { initialProps: { resetKey: "a" } },
    );

    await waitFor(() =>
      expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1),
    );

    mockCancelBatchTranslations.mockClear();
    rerender({ resetKey: "b" });
    await waitFor(() =>
      expect(mockCancelBatchTranslations).toHaveBeenCalledWith("rows"),
    );
  });

  it("无 containerRef 时最多翻前 20 条", async () => {
    const entries = Array.from({ length: 25 }, (_, i) => entry(String(i + 1)));

    renderHook(() => useListTitleTranslations(options({ entries })));

    await waitFor(() =>
      expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1),
    );
    expect(lastBatchIds()).toEqual(entries.slice(0, 20).map((e) => e.id));
  });
});
