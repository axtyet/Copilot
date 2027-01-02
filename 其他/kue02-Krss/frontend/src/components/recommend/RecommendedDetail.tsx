import { lazy, Suspense, useMemo } from "react";
import { useEntry } from "@/hooks/useEntries";
import { useFeeds } from "@/hooks/useFeeds";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import type { ListViewType } from "@/types/api";
import { VideoDetail } from "@/components/video";
import { PodcastDetail } from "@/components/podcast";
import { recommendEntryKind } from "./RecommendEntryCard";

const LazyEntryContent = lazy(async () => {
  const mod = await import("@/components/entry-content/EntryContent");
  return { default: mod.EntryContent };
});

interface RecommendedDetailProps {
  entryId: string;
  onBack: () => void;
  /**
   * 当前混排视图：推荐 / 全部。决定详情按哪个视图的「已读判定」解析；
   * 缺省 recommended（推荐视图）。全部视图没有推荐专属逻辑，仅复用同一套混排详情。
   */
  view?: "recommended" | "allview";
  isMobile?: boolean;
  /** 是否当前激活页（pager 邻页为 false），透传给对应详情组件 */
  pageActive?: boolean;
  /** 是否由滑动切篇进入，透传给对应详情组件 */
  arrivedBySwitch?: boolean;
  onSelectFeedFromEntry?: (feedId: string) => void;
  tocSide?: "left" | "right";
  tocDefaultExpanded?: boolean;
  tocOffsetY?: number;
  tocPinned?: boolean;
  onTocChange?: (next: {
    side?: "left" | "right";
    offsetY?: number;
    pinned?: boolean;
  }) => void;
}

function RecommendedDetailFallback() {
  return (
    <div className="relative flex h-full flex-col animate-pulse">
      <div className="h-12" />
      <div className="mx-auto w-full max-w-[720px] space-y-4 px-6 pt-12">
        <div className="h-9 w-2/3 rounded bg-secondary" />
        <div className="h-4 w-40 rounded bg-secondary" />
        <div className="h-4 w-full rounded bg-secondary" />
        <div className="h-4 w-5/6 rounded bg-secondary" />
        <div className="h-4 w-full rounded bg-secondary" />
      </div>
    </div>
  );
}

/**
 * 推荐视图点击条目后的详情：按被点条目所属订阅类型，复用该类型视图的详情样式——
 * 视频 → VideoDetail；播客 → PodcastDetail；文章 / 社媒 / 通知 / 图片 → EntryContent
 * （contentType 传条目自身类型决定页头与排版；已读判定默认传 readDecisionView="recommended"
 *  按推荐视图自己的「已读判定」解析；推荐视图选「跟随所属视图」时改传条目所属类型视图，
 *  让详情按该类型视图自己的已读判定解析）。
 */
export function RecommendedDetail({
  entryId,
  onBack,
  view = "recommended",
  isMobile = false,
  pageActive = true,
  arrivedBySwitch = false,
  onSelectFeedFromEntry,
  tocSide,
  tocDefaultExpanded,
  tocOffsetY,
  tocPinned,
  onTocChange,
}: RecommendedDetailProps) {
  const { data: entry, isError } = useEntry(entryId);
  const { data: feeds = [] } = useFeeds();
  const { getDecision } = useReadDecisionSetting();
  const feed = useMemo(
    () => (entry ? feeds.find((item) => item.id === entry.feedId) : undefined),
    [entry, feeds],
  );

  if (!entry) {
    if (isError) {
      return (
        <Suspense fallback={<RecommendedDetailFallback />}>
          <LazyEntryContent
            entryId={entryId}
            contentType="article"
            readDecisionView={view}
            isMobile={isMobile}
            pageActive={pageActive}
            arrivedBySwitch={arrivedBySwitch}
            onBack={onBack}
            tocSide={tocSide}
            tocDefaultExpanded={tocDefaultExpanded}
            tocOffsetY={tocOffsetY}
            tocPinned={tocPinned}
            onTocChange={onTocChange}
          />
        </Suspense>
      );
    }
    return <RecommendedDetailFallback />;
  }

  const kind = recommendEntryKind(feed);
  // 混排视图选「跟随所属视图」→ 详情按条目所属内容类型视图自己的已读判定解析；
  // 其它档位仍按当前混排视图自己的已读判定解析。
  const detailReadDecisionView: ListViewType =
    getDecision(view) === "followEntryView" ? kind : view;
  if (kind === "video") {
    return (
      <VideoDetail
        entryId={entryId}
        onBack={onBack}
        isMobile={isMobile}
        pageActive={pageActive}
        arrivedBySwitch={arrivedBySwitch}
        readDecisionView={detailReadDecisionView}
      />
    );
  }
  if (kind === "podcast") {
    return (
      <PodcastDetail
        entryId={entryId}
        onBack={onBack}
        isMobile={isMobile}
        pageActive={pageActive}
        arrivedBySwitch={arrivedBySwitch}
        onSelectFeedFromEntry={onSelectFeedFromEntry}
        readDecisionView={detailReadDecisionView}
      />
    );
  }

  return (
    <Suspense fallback={<RecommendedDetailFallback />}>
      <LazyEntryContent
        key={kind}
        entryId={entryId}
        contentType={kind}
        readDecisionView={detailReadDecisionView}
        isMobile={isMobile}
        pageActive={pageActive}
        arrivedBySwitch={arrivedBySwitch}
        onBack={onBack}
        tocSide={tocSide}
        tocDefaultExpanded={tocDefaultExpanded}
        tocOffsetY={tocOffsetY}
        tocPinned={tocPinned}
        onTocChange={onTocChange}
      />
    </Suspense>
  );
}
