import { describe, it, expect, vi, beforeEach } from "vitest";
import { act, renderHook, waitFor } from "@testing-library/react";
import type { Entry } from "@/types/api";
import { useAISummary } from "./useAISummary";

const {
  mockGetCachedSummary,
  mockStreamSummary,
  mockFetchCachedTranslations,
  mockSetSummaryStatus,
} = vi.hoisted(() => ({
  mockGetCachedSummary: vi.fn(),
  mockStreamSummary: vi.fn(),
  mockFetchCachedTranslations: vi.fn(() =>
    Promise.resolve({ translations: {}, language: "zh-CN" }),
  ),
  mockSetSummaryStatus: vi.fn(),
}));

vi.mock("@/api", () => ({
  getCachedSummary: mockGetCachedSummary,
  streamSummary: mockStreamSummary,
  fetchCachedTranslations: mockFetchCachedTranslations,
}));

vi.mock("@/stores/translation-store", () => ({
  translationActions: {
    setSummaryStatus: mockSetSummaryStatus,
  },
}));

const entry: Entry = {
  id: "entry-1",
  feedId: "feed-1",
  title: "Entry title",
  content: "<p>body</p>",
  read: false,
  starred: false,
  muted: false,
  publishedAt: "2024-01-01T09:00:00.000Z",
  createdAt: "2024-01-01T09:00:00.000Z",
  updatedAt: "2024-01-01T09:00:00.000Z",
};

function baseOptions(overrides: Record<string, unknown> = {}) {
  return {
    entry,
    isReadableActive: false,
    readableContent: null,
    autoSummary: false,
    targetLanguage: "zh-CN",
    ...overrides,
  };
}

beforeEach(() => {
  mockGetCachedSummary.mockReset();
  mockStreamSummary.mockReset();
  mockFetchCachedTranslations.mockReset();
  mockSetSummaryStatus.mockReset();
  mockFetchCachedTranslations.mockResolvedValue({
    translations: {},
    language: "zh-CN",
  });
});

describe("useAISummary 缓存预取（问题④）", () => {
  it("有缓存时恢复摘要态，且不触发 summarize 流", async () => {
    mockGetCachedSummary.mockResolvedValue("已缓存的摘要");

    const { result } = renderHook(() => useAISummary(baseOptions()));

    await waitFor(() => {
      expect(result.current.aiSummary).toBe("已缓存的摘要");
    });
    expect(mockGetCachedSummary).toHaveBeenCalledWith("entry-1", false);
    expect(mockStreamSummary).not.toHaveBeenCalled();
  });

  it("无缓存时保持未摘要，不自动生成（autoSummary=false）", async () => {
    mockGetCachedSummary.mockResolvedValue(null);

    const { result } = renderHook(() => useAISummary(baseOptions()));

    await waitFor(() => {
      expect(mockGetCachedSummary).toHaveBeenCalled();
    });
    expect(result.current.aiSummary).toBeNull();
    expect(mockStreamSummary).not.toHaveBeenCalled();
  });
});

async function* summaryChunks(chunks: string[]) {
  for (const chunk of chunks) yield chunk;
}

describe("useAISummary 处理顺序（全文 → 翻译 → 摘要）", () => {
  it("全文/翻译未收敛时不生成；收敛后用译文和译文标题生成", async () => {
    mockGetCachedSummary.mockResolvedValue(null);
    mockStreamSummary.mockImplementation(() => summaryChunks(["目标语言摘要"]));

    type OrderProps = {
      readabilityPending: boolean;
      translationSettled: boolean;
      translatedContent?: string | null;
      translatedTitle?: string | null;
      isTranslating?: boolean;
      isReadableLoading?: boolean;
    };
    const { result, rerender } = renderHook(
      (overrides: OrderProps) =>
        useAISummary(
          baseOptions({
            autoSummary: true,
            ...overrides,
          }),
        ),
      {
        initialProps: {
          readabilityPending: true,
          translationSettled: false,
        } as OrderProps,
      },
    );

    await waitFor(() => {
      expect(mockGetCachedSummary).toHaveBeenCalled();
    });
    // 全文还没抓完、翻译还没结论：不能先拿源内容抢跑
    expect(mockStreamSummary).not.toHaveBeenCalled();

    rerender({
      readabilityPending: false,
      translationSettled: true,
      translatedContent: "<p>这是目标语言译文正文</p>",
      translatedTitle: "目标语言译文标题",
      isTranslating: false,
      isReadableLoading: false,
    });

    await waitFor(() => {
      expect(mockStreamSummary).toHaveBeenCalledTimes(1);
    });
    expect(mockStreamSummary.mock.calls[0]![0]).toMatchObject({
      entryId: "entry-1",
      content: "<p>这是目标语言译文正文</p>",
      title: "目标语言译文标题",
      isReadability: false,
    });
    await waitFor(() => {
      expect(result.current.aiSummary).toBe("目标语言摘要");
    });
  });

  it("没有译文时回退当前正文生成，不会一直等", async () => {
    mockGetCachedSummary.mockResolvedValue(null);
    mockStreamSummary.mockImplementation(() => summaryChunks(["摘要"]));

    renderHook(() =>
      useAISummary(
        baseOptions({
          autoSummary: true,
          readabilityPending: false,
          translationSettled: true,
          isReadableLoading: false,
          translatedContent: null,
        }),
      ),
    );

    await waitFor(() => {
      expect(mockStreamSummary).toHaveBeenCalledTimes(1);
    });
    expect(mockStreamSummary.mock.calls[0]![0]).toMatchObject({
      content: "<p>body</p>",
      title: "Entry title",
    });
  });
});

describe("useAISummary 右键重新摘要", () => {
  it("跳过缓存强制重新生成，替换旧摘要", async () => {
    mockGetCachedSummary.mockResolvedValue("旧摘要");
    mockStreamSummary.mockImplementation(() => summaryChunks(["新摘要"]));

    const { result } = renderHook(() =>
      useAISummary(baseOptions({ autoSummary: true })),
    );
    await waitFor(() => {
      expect(result.current.aiSummary).toBe("旧摘要");
    });

    await act(async () => {
      await result.current.handleRegenerateSummary();
    });

    expect(mockStreamSummary).toHaveBeenCalledTimes(1);
    expect(mockStreamSummary.mock.calls[0]![0]).toMatchObject({
      entryId: "entry-1",
      force: true,
    });
    await waitFor(() => {
      expect(result.current.aiSummary).toBe("新摘要");
    });
  });

  it("全文/翻译未收敛时先排队，收敛后再带 force 生成", async () => {
    mockGetCachedSummary.mockResolvedValue("旧摘要");
    mockStreamSummary.mockImplementation(() => summaryChunks(["基于译文的新摘要"]));

    const { result, rerender } = renderHook(
      (props: { translationSettled: boolean }) =>
        useAISummary(
          baseOptions({
            autoSummary: true,
            translationSettled: props.translationSettled,
            translatedContent: "<p>译文</p>",
          }),
        ),
      { initialProps: { translationSettled: false } },
    );
    await waitFor(() => {
      expect(result.current.aiSummary).toBe("旧摘要");
    });

    await act(async () => {
      await result.current.handleRegenerateSummary();
    });
    expect(mockStreamSummary).not.toHaveBeenCalled();

    rerender({ translationSettled: true });
    await waitFor(() => {
      expect(mockStreamSummary).toHaveBeenCalledTimes(1);
    });
    expect(mockStreamSummary.mock.calls[0]![0]).toMatchObject({
      content: "<p>译文</p>",
      force: true,
    });
    await waitFor(() => {
      expect(result.current.aiSummary).toBe("基于译文的新摘要");
    });
  });
});
