import { describe, expect, it, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import type { Entry, Feed } from "@/types/api";
import { RecommendSourceRow } from "./RecommendSourceRow";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

// 反馈按钮用轻量替身：只关心「是否渲染」，不拉进 mutation 依赖。
vi.mock("@/components/entry-list/EntryFeedbackButtons", () => ({
  EntryFeedbackButtons: () => <div data-testid="entry-feedback-actions" />,
  entryFeedbackHoverClass: "",
}));

vi.mock("@/components/entry-list/entry-source-jump", () => ({
  useEntrySourceJump: () => ({ sourceProps: undefined }),
}));

vi.mock("@/hooks/useFeedBadgeViewInStack", () => ({
  useFeedBadgeViewInStack: () => false,
}));

const feed: Feed = {
  id: "feed-1",
  title: "来源",
  url: "https://example.com",
  type: "article",
  createdAt: "",
  updatedAt: "",
};

const entry: Entry = {
  id: "entry-1",
  feedId: "feed-1",
  title: "标题",
  read: false,
  starred: false,
  muted: false,
  createdAt: "",
  updatedAt: "",
};

describe("RecommendSourceRow · 反馈按钮开关", () => {
  it("默认（showFeedback 缺省 = true）渲染反馈按钮", () => {
    render(<RecommendSourceRow entry={entry} feed={feed} isUnread />);
    expect(screen.getByTestId("entry-feedback-actions")).toBeTruthy();
  });

  it("showFeedback=false 时不渲染反馈按钮（全部视图用）", () => {
    render(
      <RecommendSourceRow entry={entry} feed={feed} isUnread showFeedback={false} />,
    );
    expect(screen.queryByTestId("entry-feedback-actions")).toBeNull();
  });

  it("showFeedback=true 时仍渲染反馈按钮（推荐视图用）", () => {
    render(
      <RecommendSourceRow entry={entry} feed={feed} isUnread showFeedback />,
    );
    expect(screen.getByTestId("entry-feedback-actions")).toBeTruthy();
  });
});
