import { render, screen } from "@testing-library/react";
import { useRef } from "react";
import { describe, expect, it, vi } from "vitest";
import { ArticleProse } from "./ArticleProse";
import {
  EntryVideoContext,
  useEntryVideoHost,
  type EntryVideoHost,
} from "@/components/ui/entry-video-context";
import { useEmbeddedVideoHost } from "@/components/video/use-embedded-video-host";
import { useVideoPlayerStore } from "@/stores/video-player-store";
import type { Entry } from "@/types/api";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/hooks/useCodeHighlight", () => ({
  useCodeHighlight: vi.fn(),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: () => [],
  getUISettings: () => ({}),
}));

vi.mock("@/api", () => ({
  updateEntryReadStatus: vi.fn().mockResolvedValue(undefined),
}));
vi.mock("@/hooks/useEntries", () => ({
  patchEntriesReadStatus: vi.fn(),
}));
vi.mock("@/components/entry-list/deferred-removal", () => ({
  deferUnreadRemovals: vi.fn(),
  patchDeferredEntry: vi.fn(),
}));
vi.mock("@/hooks/useEntryFeedback", () => ({
  markReadCompleteOnce: vi.fn(),
}));

const capturedHosts: (EntryVideoHost | null)[] = [];

vi.mock("@/components/ui/article-video", () => ({
  ArticleVideo: (props: { src?: string }) => {
    // 记录 ArticleVideo 实际读到的宿主 Context，验证 ArticleProse 没有把外层覆写成 null。
    const host = useEntryVideoHost();
    capturedHosts.push(host);
    // 走真实的内嵌宿主 hook，验证 Provider→ArticleProse→ArticleVideo 链路登记进 store。
    const ref = useRef<HTMLDivElement | null>(null);
    useEmbeddedVideoHost({ host, kind: "direct", src: props.src, containerRef: ref });
    return <div ref={ref} data-slot="test-article-video">{props.src}</div>;
  },
}));

vi.mock("@/components/ui/article-content", () => ({
  ArticleContent: ({ content }: { content?: string }) => <div>{content}</div>,
}));

function makeEntry(): Entry {
  return {
    id: "e-prose-1",
    feedId: "f1",
    title: "正文视频",
    url: "https://example.com/v.mp4",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
  };
}

function makeHost(): EntryVideoHost {
  return { entry: makeEntry(), feed: null, view: "article" };
}

describe("ArticleProse · 空正文兜底", () => {
  it("entry.url 是直接视频文件时用内置播放器", () => {
    capturedHosts.length = 0;
    render(<ArticleProse content="" articleUrl="https://cdn.example.com/a/b.mp4" />);
    expect(screen.getByText("https://cdn.example.com/a/b.mp4")).toBeTruthy();
    expect(screen.getByText("https://cdn.example.com/a/b.mp4").dataset.slot).toBe(
      "test-article-video",
    );
  });

  it("空正文 YouTube 文章兜底出内嵌播放器", () => {
    capturedHosts.length = 0;
    const { container } = render(
      <ArticleProse
        content=""
        articleUrl="https://www.youtube.com/watch?v=dQw4w9WgXcQ"
      />,
    );
    expect(container.querySelector("iframe")?.getAttribute("src")).toContain(
      "youtube.com/embed/dQw4w9WgXcQ",
    );
  });

  it("普通文章地址仍显示暂无内容", () => {
    capturedHosts.length = 0;
    render(<ArticleProse content="" articleUrl="https://example.com/post/1" />);
    expect(screen.getByText("entry.no_content")).toBeTruthy();
  });
});

describe("ArticleProse · 视频宿主 Context 透传（P1-1）", () => {
  it("未传 host 时继承外层 Context：内嵌视频拿到第三栏详情挂载的宿主", () => {
    capturedHosts.length = 0;
    const host = makeHost();
    render(
      <EntryVideoContext.Provider value={host}>
        <ArticleProse content="" articleUrl="https://cdn.example.com/a/b.mp4" />
      </EntryVideoContext.Provider>,
    );
    expect(capturedHosts.at(-1)).toBe(host);
  });

  it("显式传 host={null} 才覆盖外层 Context（纯展示）", () => {
    capturedHosts.length = 0;
    const host = makeHost();
    render(
      <EntryVideoContext.Provider value={host}>
        <ArticleProse
          content=""
          articleUrl="https://cdn.example.com/a/b.mp4"
          host={null}
        />
      </EntryVideoContext.Provider>,
    );
    expect(capturedHosts.at(-1)).toBeNull();
  });

  it("Provider→ArticleProse→ArticleVideo 端到端登记 store 会话", () => {
    useVideoPlayerStore.getState().close();
    capturedHosts.length = 0;
    const host = makeHost();
    render(
      <EntryVideoContext.Provider value={host}>
        <ArticleProse content="" articleUrl="https://cdn.example.com/a/b.mp4" />
      </EntryVideoContext.Provider>,
    );
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("e-prose-1");
    expect(useVideoPlayerStore.getState().session?.returnHref).toContain(
      "/all/e-prose-1",
    );
  });
});
