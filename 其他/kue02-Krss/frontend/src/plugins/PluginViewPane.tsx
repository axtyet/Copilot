import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useInfiniteQuery, useQuery } from "@tanstack/react-query";
import { Button, Chip } from "@heroui/react";
import { X } from "lucide-react";
import { listEntries, searchEntries } from "@/api";
import type { Entry } from "@/types/api";
import { useFeeds } from "@/hooks/useFeeds";
import { EntryListItem } from "@/components/entry-list/EntryListItem";
import { useBottomScrollBlank } from "@/components/entry-list/useBottomScrollBlank";
import { NotificationTimeline } from "@/components/entry-list/NotificationTimeline";
import { VideoCard } from "@/components/video/VideoCard";
import { DEFAULT_TIMELINE_GRANULARITY } from "@/lib/timeline-model";
import { ViewIcon } from "@/components/automation/ViewIcon";
import { cn } from "@/lib/utils";
import { SandboxFrame } from "./SandboxFrame";
import { PluginEntryDetail } from "./PluginEntryDetail";
import { pluginViewKey } from "./usePluginViews";
import type { PluginViewResolution } from "./usePluginViews";
import type { PluginView } from "./types";
import {
  filterEntries,
  groupEntries,
  matchesViewQuery,
  pluginViewFetchPlan,
  resolveListViewSpec,
  shapeEntries,
  sortEntries,
  type EntryGroup,
} from "./view-plan";

/**
 * 插件视图的渲染（56-28 + 契约 v2 §5.2/§5.3，P3）。
 *
 * 两种形态（后端 56-27 的 `kind`）：
 *   - `declarative`：插件只声明「取哪些条目」，界面用宿主现成的条目组件画（`EntryListItem` /
 *     `VideoCard` / 现有时间线）。按 `view.list`（ListSpec）渲染 layout/card.kind/groupBy/
 *     sort/filter/density；有 `view.detail` 时点条目就地出详情（`PluginEntryDetail`）。
 *   - `custom`：插件自带 HTML（56-24 的 `/ui/*` + 56-25 的沙箱 iframe），宿主只给一块画布。
 *
 * 两种都在**视图壳**里：顶部一条有视图名、「插件视图」徽标和退出按钮。
 * 插件自带界面一旦铺满主区域，用户就没路回列表了 —— 所以这道壳是硬要求。
 * 取数与归一（`query`/`list` → 参数与渲染规格）在 `./view-plan`，纯函数、单独可验。
 */

/** 每个视图每页取多少条（与列表的缺省页大小一致，见 useEntries.ts） */
const PAGE_SIZE = 50;

export type PluginViewPaneProps = {
  view: PluginView;
  /** 当前条目（`?entry=<id>`）：自定义视图靠它按条目取数据，没有就是「没选条目」 */
  entry?: { id: string; title?: string; url?: string };
  /** 插件申请到的权限（转交给沙箱 bridge） */
  permissions?: readonly string[];
  /** 退出插件视图（回到内置视图） */
  onExit: () => void;
  /** 点条目：交回宿主（打开阅读器 = 离开插件视图），不传则行不可点开 */
  onSelectEntry?: (entryId: string) => void;
  /** 插件请求切视图 / 打开条目 / 打开宿主设置（沙箱 bridge 的 `plugin:navigate`） */
  onNavigate?: (target: {
    viewId?: string;
    entryId?: string;
    settings?: boolean;
  }) => void;
  /** 详情返回列表时清除地址栏 `?entry=`（有外部选中条目时用；缺省只清本地选中） */
  onCloseEntry?: () => void;
};

export function PluginViewPane({
  view,
  entry,
  permissions,
  onExit,
  onSelectEntry,
  onNavigate,
  onCloseEntry,
}: PluginViewPaneProps) {
  const { t } = useTranslation();
  const [unreadCount, setUnreadCount] = useState<number | null>(null);

  // 自定义视图不能替宿主算未读，清空 badge，避免残留上一个视图的数字。
  const showUnreadBadge =
    view.chrome === "badge" && unreadCount !== null && unreadCount > 0;

  return (
    <div
      className="flex h-full min-h-0 flex-col bg-background"
      data-plugin-view={pluginViewKey(view)}
    >
      {/* 视图壳：无论插件画什么，这一条都在 —— 用户随时能切走 */}
      <header className="flex h-12 shrink-0 items-center gap-2 border-b border-border/60 px-4">
        <ViewIcon icon={view.icon} />
        <span className="min-w-0 truncate text-sm font-semibold">
          {view.label}
        </span>
        <Chip
          size="sm"
          variant="tertiary"
          className="shrink-0 border border-border text-muted-foreground"
        >
          {t("plugins.plugin_view_badge")}
        </Chip>
        {showUnreadBadge && (
          <Chip
            size="sm"
            variant="primary"
            className="shrink-0"
            data-plugin-view-unread={unreadCount}
          >
            {t("plugins.plugin_view_unread", { count: unreadCount })}
          </Chip>
        )}
        <span className="grow" />
        <Button
          size="sm"
          variant="ghost"
          className="shrink-0 gap-1"
          onPress={onExit}
          aria-label={t("plugins.plugin_view_exit")}
        >
          <X className="size-4" />
          {t("plugins.plugin_view_exit")}
        </Button>
      </header>

      <div className="min-h-0 flex-1 overflow-hidden">
        {view.kind === "custom" ? (
          <SandboxFrame
            pluginId={view.plugin}
            page={view.entry || "index.html"}
            title={view.label}
            permissions={permissions ?? view.permissions}
            view={{ id: view.id, title: view.label }}
            entry={entry}
            onNavigate={onNavigate}
          />
        ) : (
          <DeclarativePluginView
            // 切视图必须重挂载，清空本地选中（否则上一视图的详情会残留到新视图）
            key={pluginViewKey(view)}
            view={view}
            externalEntryId={entry?.id}
            onSelectEntry={onSelectEntry}
            onUnreadCount={setUnreadCount}
            onCloseEntry={onCloseEntry}
          />
        )}
      </div>
    </div>
  );
}

/**
 * 声明式视图：翻页走 `/api/entries` 的 offset/limit，同一个视图 id 一份缓存。
 *
 * 检索（`query.search`）是另一条接口（`/api/entries/search?q=`，不分页），
 * 所以两条钩子都挂着、用 `enabled` 二选一 —— 钩子不能条件调用。
 *
 * P3 渲染链：接口取数 → `shapeEntries`（接口表达不了的集合条件）→ 视图级匹配
 * （types/feedIds/hosts）→ ListSpec filter → ListSpec sort → ListSpec groupBy。
 */
function DeclarativePluginView({
  view,
  externalEntryId,
  onSelectEntry,
  onUnreadCount,
  onCloseEntry,
}: {
  view: PluginView;
  externalEntryId?: string;
  onSelectEntry?: (entryId: string) => void;
  onUnreadCount?: (count: number) => void;
  onCloseEntry?: () => void;
}) {
  const { t } = useTranslation();
  const plan = useMemo(() => pluginViewFetchPlan(view), [view]);
  const spec = useMemo(() => resolveListViewSpec(view), [view]);
  const search = plan.search ?? "";
  const key = pluginViewKey(view);
  const hasDetail = Boolean(view.detail);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const detailEntryId = externalEntryId ?? selectedId;

  const listQuery = useInfiniteQuery({
    queryKey: ["pluginViewEntries", key, plan.params],
    queryFn: ({ pageParam }) =>
      listEntries({ ...plan.params, limit: PAGE_SIZE, offset: pageParam }),
    initialPageParam: 0,
    getNextPageParam: (lastPage, allPages) =>
      lastPage.hasMore ? allPages.length * PAGE_SIZE : undefined,
    enabled: !search,
  });

  const searchQuery = useQuery({
    queryKey: ["pluginViewSearch", key, search],
    queryFn: () => searchEntries(search, { limit: PAGE_SIZE }),
    enabled: Boolean(search),
  });

  const { data: feeds = [] } = useFeeds();
  const feedsById = useMemo(
    () => new Map(feeds.map((feed) => [feed.id, feed])),
    [feeds],
  );

  const entries = useMemo(() => {
    const raw = search
      ? (searchQuery.data?.entries ?? [])
      : (listQuery.data?.pages.flatMap((page) => page.entries) ?? []);
    // `/api/entries` 的 entry 没有 contentType（真实 API 为 null）。在下游的类型匹配 /
    // 过滤之前，先按订阅源类型补上，否则 `query.types:["video"]` 会把视频条目全滤掉。
    const typed: Entry[] = raw.map((item) => {
      if ((item as Entry & { contentType?: string }).contentType) return item;
      const feedType = feedsById.get(item.feedId)?.type;
      if (!feedType) return item;
      return { ...item, contentType: feedType } as Entry & { contentType?: string };
    });
    let shaped = shapeEntries(typed, plan);
    shaped = shaped.filter((entry) => matchesViewQuery(entry, view.query));
    shaped = filterEntries(shaped, view.list?.filter);
    if (view.list?.sort) shaped = sortEntries(shaped, spec.sort);
    return shaped;
  }, [search, searchQuery.data, listQuery.data, plan, view.query, view.list, spec.sort]);

  // 报告未读条数给视图壳 badge（用真实的 Entry.read，不造数据）。
  useEffect(() => {
    onUnreadCount?.(entries.filter((entry) => !entry.read).length);
  }, [entries, onUnreadCount]);

  const isLoading = search ? searchQuery.isLoading : listQuery.isLoading;

  const timelineScrollRef = useRef<HTMLDivElement | null>(null);
  const listScrollRef = useRef<HTMLDivElement | null>(null);
  const entriesKey = entries.map((item) => item.id).join(",");
  const scrollDepsKey = `${spec.layout}:${search}:${isLoading}:${entriesKey}`;
  const timelineBlank = useBottomScrollBlank({
    scrollRef: timelineScrollRef,
    depsKey: scrollDepsKey,
    enabled: spec.layout === "timeline" && !isLoading && entries.length > 0,
  });
  const listBlank = useBottomScrollBlank({
    scrollRef: listScrollRef,
    depsKey: scrollDepsKey,
    enabled: spec.layout !== "timeline" && !isLoading && entries.length > 0,
  });

  const handleOpen = useCallback(
    (entryId: string) => {
      if (hasDetail) {
        setSelectedId(entryId);
        return;
      }
      onSelectEntry?.(entryId);
    },
    [hasDetail, onSelectEntry],
  );

  const handleBackFromDetail = useCallback(() => {
    setSelectedId(null);
    onCloseEntry?.();
  }, [onCloseEntry]);

  if (hasDetail && detailEntryId) {
    return (
      <PluginEntryDetail
        entryId={detailEntryId}
        detail={view.detail}
        onBack={handleBackFromDetail}
      />
    );
  }

  if (isLoading) {
    return (
      <div className="flex h-full items-center justify-center text-sm text-muted-foreground">
        {t("entry.loading")}
      </div>
    );
  }

  if (entries.length === 0) {
    return (
      <div className="flex h-full items-center justify-center px-6 text-center text-sm text-muted-foreground">
        {t("plugins.plugin_view_empty")}
      </div>
    );
  }

  const groups = groupEntries(entries, spec.groupBy, feedsById);
  const compact = spec.density === "compact";

  // 视频网格：断点列数与主树 VideoGrid.tsx 一致（base1 / sm2 / lg3 / xl4），
  // 尺寸/间距也照抄；compact 只缩 gap/padding，不改列数。外层不再叠 padding，避免比主树窄。
  const isVideoGrid = spec.layout === "grid" && spec.cardKind === "video";

  const renderAtoms = (group: EntryGroup) => {
    if (spec.layout === "timeline") {
      return (
        <NotificationTimeline
          entries={group.entries}
          feeds={feedsById}
          selectedEntryId={null}
          onSelectEntry={handleOpen}
          granularity={DEFAULT_TIMELINE_GRANULARITY}
          autoTranslate={false}
          targetLanguage="zh-CN"
        />
      );
    }
    const containerClass = isVideoGrid
      ? cn(
          "grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4",
          compact ? "gap-2 p-2 sm:gap-3 sm:p-3" : "gap-3 p-3 sm:gap-4 sm:p-4",
        )
      : spec.layout === "grid"
        ? compact
          ? "grid gap-1 sm:grid-cols-2 2xl:grid-cols-3"
          : "grid gap-2 sm:grid-cols-2 2xl:grid-cols-3"
        : compact
          ? "space-y-0.5"
          : "space-y-1";
    return (
      <div className={containerClass}>
        {group.entries.map((entry) =>
          spec.cardKind === "video" ? (
            <VideoCard
              key={entry.id}
              entry={entry}
              feed={feedsById.get(entry.feedId)}
              onOpen={handleOpen}
            />
          ) : (
            <EntryListItem
              key={entry.id}
              entry={entry}
              feed={feedsById.get(entry.feedId)}
              isSelected={false}
              onClick={handleOpen}
            />
          ),
        )}
      </div>
    );
  };

  const bottomBlank = spec.layout === "timeline" ? timelineBlank : listBlank;
  return (
    <div
      ref={spec.layout === "timeline" ? timelineScrollRef : listScrollRef}
      className={cn(
        "h-full overflow-y-auto",
        isVideoGrid ? "" : compact ? "p-1" : "p-2",
      )}
    >
      {groups.map((group) => (
        <section key={group.key} className={compact ? "mb-2" : "mb-4"}>
          {group.label && (
            <h3 className="sticky top-0 z-10 mb-1 bg-background/90 px-1 py-1 text-xs font-medium text-muted-foreground backdrop-blur">
              {group.label}
            </h3>
          )}
          {renderAtoms(group)}
        </section>
      ))}
      {bottomBlank > 0 && (
        <div
          data-testid="scroll-bottom-blank"
          aria-hidden="true"
          style={{ height: bottomBlank }}
        />
      )}
    </div>
  );
}

export type PluginViewOutletProps = {
  resolution: PluginViewResolution;
  /** `?entry=<id>`：透传给插件视图（按条目看数据） */
  entry?: { id: string; title?: string; url?: string };
  /** 回落用的内置视图（也就是「文章」那一套列表）—— 认不出的 `?view=` 交给它 */
  fallback: React.ReactNode;
  permissions?: readonly string[];
  onExit: () => void;
  onSelectEntry?: (entryId: string) => void;
  onNavigate?: (target: {
    viewId?: string;
    entryId?: string;
    settings?: boolean;
  }) => void;
  onCloseEntry?: () => void;
};

/**
 * 主内容区的分流：插件视图 / 加载中 / 回落内置视图。
 *
 * 单独抽成一个组件，是为了让「回落」这条**没有插件也走得通**的路也能被测试，
 * 而不是散在 App 的几处 early return 里（那几处只有整页渲染才测得到）。
 */
export function PluginViewOutlet({
  resolution,
  entry,
  fallback,
  permissions,
  onExit,
  onSelectEntry,
  onNavigate,
  onCloseEntry,
}: PluginViewOutletProps) {
  if (resolution.status === "resolved") {
    return (
      <PluginViewPane
        view={resolution.view}
        entry={entry}
        permissions={permissions}
        onExit={onExit}
        onSelectEntry={onSelectEntry}
        onNavigate={onNavigate}
        onCloseEntry={onCloseEntry}
      />
    );
  }
  if (resolution.status === "loading") {
    // 清单还在路上：先给一块空底，别先画内置列表再跳（会看见内容闪一下）
    return (
      <div
        className="h-full w-full bg-background"
        data-plugin-view-loading=""
      />
    );
  }
  return <>{fallback}</>;
}
