import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, cleanup, fireEvent, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { FeedbackAdjustDialog } from "./FeedbackAdjustDialog";
import type { Entry } from "@/types/api";

const hoisted = vi.hoisted(() => {
  const tFn = (key: string) => key;
  return {
    tFn,
    getRecommendFeedbackOptions: vi.fn(async () => ({
      entryId: "e1",
      feed: { id: "f1", title: "订阅 A" },
      author: { key: "author-key", label: "某作者" },
      tags: [
        { id: "t1", name: "营销推广", slug: "marketing" },
        { id: "t2", name: "独立游戏", slug: "indie" },
      ],
      notInterested: true,
      moreLike: false,
    })),
    createRecommendConstraint: vi.fn(async () => ({ id: "c9", dimension: "tag", value: "t1", label: "营销推广" })),
  };
});

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: hoisted.tFn,
  }),
}));

vi.mock("@/api", () => ({
  getRecommendFeedbackOptions: hoisted.getRecommendFeedbackOptions,
  createRecommendConstraint: hoisted.createRecommendConstraint,
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: vi.fn(),
}));

const entry: Entry = {
  id: "e1",
  feedId: "f1",
  title: "条目",
  content: "",
  read: false,
  starred: false,
  muted: false,
  publishedAt: "2026-12-31T00:00:00Z",
  createdAt: "2026-12-31T00:00:00Z",
  updatedAt: "2026-12-31T00:00:00Z",
};

function renderDialog(open: boolean) {
  return render(
    <QueryClientProvider client={new QueryClient()}>
      <FeedbackAdjustDialog entry={entry} open={open} onOpenChange={() => undefined} />
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("FeedbackAdjustDialog 调整反馈弹窗", () => {
  it("加载并列出全部标签、作者与订阅选项", async () => {
    renderDialog(true);
    await waitFor(() => expect(hoisted.getRecommendFeedbackOptions).toHaveBeenCalledWith("e1"));
    expect(screen.getByText("营销推广")).toBeTruthy();
    expect(screen.getByText("独立游戏")).toBeTruthy();
    expect(screen.getByText("feedback.adjust_author")).toBeTruthy();
    expect(screen.getByText("feedback.adjust_feed")).toBeTruthy();
  });

  it("勾选标签与作者后确认，逐项 POST 成约束", async () => {
    renderDialog(true);
    await waitFor(() => screen.getByText("营销推广"));

    const checkboxes = screen.getAllByRole("checkbox");
    // 第一个标签勾选
    fireEvent.click(checkboxes[0]!);
    // 少看作者（作者紧随标签之后）
    fireEvent.click(checkboxes[2]!);

    fireEvent.click(screen.getByText("feedback.adjust_confirm"));

    await waitFor(() =>
      expect(hoisted.createRecommendConstraint).toHaveBeenCalledTimes(2),
    );
    expect(hoisted.createRecommendConstraint).toHaveBeenCalledWith({
      dimension: "tag",
      value: "t1",
      label: "营销推广",
    });
    expect(hoisted.createRecommendConstraint).toHaveBeenCalledWith({
      dimension: "author",
      value: "author-key",
      label: "某作者",
    });
  });

  it("只选「只是这篇」时不 POST 任何约束", async () => {
    renderDialog(true);
    await waitFor(() => screen.getByText("feedback.adjust_only_this"));
    fireEvent.click(screen.getByText("feedback.adjust_only_this"));
    fireEvent.click(screen.getByText("feedback.adjust_confirm"));
    await waitFor(() =>
      expect(hoisted.createRecommendConstraint).not.toHaveBeenCalled(),
    );
  });
});
