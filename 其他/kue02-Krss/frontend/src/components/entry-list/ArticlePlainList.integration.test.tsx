import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, render, waitFor } from "@testing-library/react";
import { resetEntryCardDecorations } from "@/plugins/entry-card-decorations";
import { ArticlePlainListRow } from "./ArticlePlainList";
import type { Entry, Feed } from "@/types/api";

const requestMock = vi.hoisted(() => vi.fn());

vi.mock("@/api", () => ({
  request: requestMock,
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/hooks/useFeedMenuActions", () => ({
  useFeedMenuActions: () => ({ folders: [] }),
}));

vi.mock("@/hooks/useEntries", () => ({
  useSetNotInterested: () => ({ mutate: vi.fn() }),
  useSetInterested: () => ({ mutate: vi.fn() }),
  useRecommendedCount: () => ({ data: { count: 0 } }),
  useMarkAsRead: () => ({ mutate: vi.fn() }),
  useMarkAsStarred: () => ({ mutate: vi.fn() }),
  useMoreLikeEntry: () => ({ mutate: vi.fn() }),
}));

vi.mock("@/hooks/useFilters", () => ({
  useUnmuteEntry: () => ({ mutate: vi.fn() }),
  useCreateFilterException: () => ({ mutate: vi.fn(), isPending: false }),
  useFilters: () => ({ data: [], isLoading: false, isError: false }),
}));

vi.mock("@/plugins/useContributions", () => ({
  useContributions: () => [],
}));

vi.mock("@/plugins/useInvokePluginAction", () => ({
  useInvokePluginAction: () => ({ mutate: vi.fn(), isPending: false }),
}));

const entry = {
  id: "e-int",
  title: "集成测试标题",
  feedId: "f1",
  read: false,
  starred: false,
  muted: false,
  createdAt: "2026-11-20T00:00:00Z",
  updatedAt: "2026-11-20T00:00:00Z",
} as Entry;

const feed = { id: "f1", title: "示例来源" } as Feed;

beforeEach(() => {
  resetEntryCardDecorations();
  requestMock.mockReset();
});

afterEach(() => {
  cleanup();
  resetEntryCardDecorations();
});

describe("ArticlePlainListRow 装饰集成", () => {
  it("装饰 API 返回 blur 时整卡（含标题）渲染为同一层模糊", async () => {
    requestMock.mockResolvedValue({
      decorations: { "e-int": { kind: "blur" } },
    });

    render(<ArticlePlainListRow entry={entry} feed={feed} />);

    await waitFor(
      () => expect(document.querySelector("[data-entry-card-blur]")).not.toBeNull(),
      { timeout: 3000 },
    );

    const root = document.querySelector("[data-entry-card-blur]")!;
    // 标题落在模糊内层里，整卡只有一层装饰包裹
    expect(root.textContent).toContain("集成测试标题");
    expect(document.querySelectorAll("[data-entry-card-blur]")).toHaveLength(1);
  });

  it("装饰 API 无该条目时原样渲染，不套模糊层", async () => {
    requestMock.mockResolvedValue({ decorations: {} });

    render(<ArticlePlainListRow entry={entry} feed={feed} />);

    await waitFor(
      () => expect(document.querySelector("[data-entry-card-blur]")).toBeNull(),
      { timeout: 3000 },
    );
  });
});
