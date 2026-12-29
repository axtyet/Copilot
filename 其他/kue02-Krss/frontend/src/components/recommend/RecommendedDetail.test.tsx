import { render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

const readDecisionState = vi.hoisted(() => ({ recommended: "clickOnly" }));

vi.mock("@/hooks/useReadDecisionSetting", () => ({
  useReadDecisionSetting: () => ({
    getDecision: (view: string) =>
      view === "recommended" ? readDecisionState.recommended : "clickOnly",
  }),
}));

vi.mock("@/hooks/useEntries", () => ({
  useEntry: vi.fn(),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: vi.fn(),
}));

vi.mock("@/components/video", () => ({
  VideoDetail: (props: {
    entryId: string;
    readDecisionView?: string;
    pageActive?: boolean;
    arrivedBySwitch?: boolean;
  }) => (
    <div
      data-testid="video-detail"
      data-entry-id={props.entryId}
      data-read-decision-view={props.readDecisionView}
      data-page-active={String(props.pageActive)}
      data-arrived-switch={String(props.arrivedBySwitch)}
    />
  ),
}));

vi.mock("@/components/podcast", () => ({
  PodcastDetail: (props: {
    entryId: string;
    readDecisionView?: string;
    pageActive?: boolean;
    arrivedBySwitch?: boolean;
  }) => (
    <div
      data-testid="podcast-detail"
      data-entry-id={props.entryId}
      data-read-decision-view={props.readDecisionView}
      data-page-active={String(props.pageActive)}
      data-arrived-switch={String(props.arrivedBySwitch)}
    />
  ),
}));

vi.mock("@/components/entry-content/EntryContent", () => ({
  EntryContent: (props: {
    entryId: string;
    contentType?: string;
    readDecisionView?: string;
    pageActive?: boolean;
    arrivedBySwitch?: boolean;
  }) => (
    <div
      data-testid="entry-content-detail"
      data-entry-id={props.entryId}
      data-content-type={props.contentType}
      data-read-decision-view={props.readDecisionView}
      data-page-active={String(props.pageActive)}
      data-arrived-switch={String(props.arrivedBySwitch)}
    />
  ),
}));

import { useEntry } from "@/hooks/useEntries";
import { useFeeds } from "@/hooks/useFeeds";
import { RecommendedDetail } from "./RecommendedDetail";

function makeEntry(id: string, feedId: string): Entry {
  return {
    id,
    feedId,
    title: `entry ${id}`,
    url: `https://example.com/${id}`,
    content: "content",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-12-24T00:00:00Z",
    updatedAt: "2026-12-24T00:00:00Z",
  } as unknown as Entry;
}

function makeFeed(id: string, type: Feed["type"]): Feed {
  return {
    id,
    title: `feed ${id}`,
    url: `https://example.com/${id}.xml`,
    type,
  } as unknown as Feed;
}

function setup(kind: Feed["type"]) {
  const entry = makeEntry("e1", "f1");
  vi.mocked(useEntry).mockReturnValue({ data: entry, isError: false } as ReturnType<
    typeof useEntry
  >);
  vi.mocked(useFeeds).mockReturnValue({
    data: [makeFeed("f1", kind)],
  } as ReturnType<typeof useFeeds>);
}

describe("RecommendedDetail —— 按条目所属订阅类型复用对应视图的详情", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    readDecisionState.recommended = "clickOnly";
  });

  it("视频条目走 VideoDetail", async () => {
    setup("video");
    render(<RecommendedDetail entryId="e1" onBack={() => undefined} />);
    const detail = await screen.findByTestId("video-detail");
    expect(detail.getAttribute("data-entry-id")).toBe("e1");
    expect(detail.getAttribute("data-read-decision-view")).toBe("recommended");
    expect(screen.queryByTestId("entry-content-detail")).toBeNull();
  });

  it("播客条目走 PodcastDetail", async () => {
    setup("podcast");
    render(<RecommendedDetail entryId="e1" onBack={() => undefined} />);
    const detail = await screen.findByTestId("podcast-detail");
    expect(detail.getAttribute("data-entry-id")).toBe("e1");
    expect(detail.getAttribute("data-read-decision-view")).toBe("recommended");
  });

  it("社媒条目走 EntryContent 且 contentType 跟随条目自身类型", async () => {
    setup("social");
    render(<RecommendedDetail entryId="e1" onBack={() => undefined} />);
    const detail = await screen.findByTestId("entry-content-detail");
    expect(detail.getAttribute("data-content-type")).toBe("social");
    expect(detail.getAttribute("data-read-decision-view")).toBe("recommended");
  });

  it("文章条目走 EntryContent contentType=article", async () => {
    setup("article");
    render(<RecommendedDetail entryId="e1" onBack={() => undefined} />);
    const detail = await screen.findByTestId("entry-content-detail");
    expect(detail.getAttribute("data-content-type")).toBe("article");
    expect(detail.getAttribute("data-read-decision-view")).toBe("recommended");
  });

  it("推荐视图选「跟随所属视图」：详情按条目所属内容类型视图透传已读判定视图", async () => {
    readDecisionState.recommended = "followEntryView";
    for (const kind of [
      "video",
      "podcast",
      "social",
      "article",
      "picture",
      "notification",
    ] as const) {
      setup(kind);
      const { unmount } = render(
        <RecommendedDetail entryId="e1" onBack={() => undefined} />,
      );
      const detail = await screen.findByTestId(
        kind === "video"
          ? "video-detail"
          : kind === "podcast"
            ? "podcast-detail"
            : "entry-content-detail",
      );
      expect(detail.getAttribute("data-read-decision-view")).toBe(kind);
      unmount();
    }
  });
});

describe("RecommendedDetail —— Pager 邻页状态透传", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    readDecisionState.recommended = "clickOnly";
  });

  it.each(["video", "podcast", "article"] as const)(
    "%s 条目把 pageActive / arrivedBySwitch 透传给具体详情组件",
    async (kind) => {
      setup(kind);
      render(
        <RecommendedDetail
          entryId="e1"
          pageActive={false}
          arrivedBySwitch
          onBack={() => undefined}
        />,
      );
      const detail = await screen.findByTestId(
        kind === "video"
          ? "video-detail"
          : kind === "podcast"
            ? "podcast-detail"
            : "entry-content-detail",
      );
      expect(detail.getAttribute("data-page-active")).toBe("false");
      expect(detail.getAttribute("data-arrived-switch")).toBe("true");
    },
  );
});
