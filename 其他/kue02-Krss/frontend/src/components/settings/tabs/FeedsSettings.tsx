import { useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { useQueryClient } from "@tanstack/react-query";
import { RefreshCw, Search, Trash2 } from "lucide-react";
import { Button } from "@heroui/react";
import { useFeeds } from "@/hooks/useFeeds";
import { deleteFeeds, refreshAllFeeds, ApiError } from "@/api";
import { cn } from "@/lib/utils";
import { preflightEditFeed } from "@/lib/sync-source-metadata";
import {
  formatDate,
  formatDateTime,
  compareStrings,
  getSortIcon,
} from "@/lib/table-utils";
import { EditFeedDialog } from "./EditFeedDialog";
import type { Feed } from "@/types/api";
import { FeedIconWithSyncSourceBadge } from "@/components/feed/FeedIconWithSyncSourceBadge";

type SortField = "title" | "createdAt" | "updatedAt";
type SortDirection = "asc" | "desc";

export function FeedsSettings() {
  const { t } = useTranslation();
  const { data: feeds = [], isLoading, refetch } = useFeeds();
  const queryClient = useQueryClient();
  const [selectedIds, setSelectedIds] = useState<Set<string>>(new Set());
  const [isRefreshing, setIsRefreshing] = useState(false);
  const [isDeleting, setIsDeleting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [sortField, setSortField] = useState<SortField>("title");
  const [sortDirection, setSortDirection] = useState<SortDirection>("asc");
  /** 筛选：全部 / 只显示有自定义设置的 / 只显示没自定义设置的 */
  const [overrideFilter, setOverrideFilter] = useState<
    "all" | "custom" | "plain"
  >("all");
  /** 按名称 / URL 搜索订阅源（与自定义筛选叠加，不区分大小写） */
  const [searchQuery, setSearchQuery] = useState("");
  const [editingFeed, setEditingFeed] = useState<Feed | null>(null);

  // 弹层显示对象取 feeds 查询里的最新版本：预检 / 晚到 refetch 后缓存更新，prop 跟着刷新
  const editingFeedLatest = editingFeed
    ? feeds.find((item) => item.id === editingFeed.id) ?? editingFeed
    : null;

  const handleOpenEdit = (feed: Feed) => {
    // 插件托管订阅先跑轻量元数据同步（最多等 1.5s，超时/失败静默继续）；本地 RSS 不发请求
    void preflightEditFeed(feed, queryClient).then(() => setEditingFeed(feed));
  };

  const sortedFeeds = useMemo(() => {
    return [...feeds].sort((a, b) => {
      let cmp = 0;
      if (sortField === "title") {
        cmp = compareStrings(a.title, b.title);
      } else if (sortField === "createdAt") {
        cmp = new Date(a.createdAt).getTime() - new Date(b.createdAt).getTime();
      } else if (sortField === "updatedAt") {
        cmp = new Date(a.updatedAt).getTime() - new Date(b.updatedAt).getTime();
      }
      return sortDirection === "asc" ? cmp : -cmp;
    });
  }, [feeds, sortField, sortDirection]);

  const handleSort = (field: SortField) => {
    if (sortField === field) {
      setSortDirection((d) => (d === "asc" ? "desc" : "asc"));
    } else {
      setSortField(field);
      setSortDirection("asc");
    }
  };

  const renderSortIcon = (field: SortField) => {
    const icon = getSortIcon(sortField, field, sortDirection);
    const className =
      sortField === field ? "ml-1" : "ml-1 text-muted-foreground/50";
    return <span className={className}>{icon}</span>;
  };

  // 只看「有/没有自定义设置」的订阅：自动翻译、自动摘要、阅读模式、摘要提示词、质量打分、代理、R18 任一被单独设过就算有
  const isCustomFeed = (feed: Feed) =>
    feed.autoTranslate != null ||
    feed.autoSummary != null ||
    feed.readerMode != null ||
    feed.qualityAutoScore != null ||
    (feed.proxyMode != null && feed.proxyMode !== "inherit") ||
    feed.isR18 === true ||
    !!feed.summaryPromptReminder;

  const customCount = useMemo(
    () => feeds.filter(isCustomFeed).length,
    [feeds],
  );

  const visibleFeeds = useMemo(() => {
    const query = searchQuery.trim().toLowerCase();
    return sortedFeeds.filter((feed) => {
      if (overrideFilter !== "all") {
        const custom = isCustomFeed(feed);
        if (overrideFilter === "custom" ? !custom : custom) return false;
      }
      if (!query) return true;
      return (
        feed.title.toLowerCase().includes(query) ||
        feed.url.toLowerCase().includes(query)
      );
    });
  }, [overrideFilter, searchQuery, sortedFeeds]);

  // 托管订阅（同步源插件拉入）与本地订阅一样可勾选 / 单删 / 批量删除；远端失败时保留本地并回显错误。
  const selectableVisibleFeeds = visibleFeeds;
  const visibleSelectedIds = selectableVisibleFeeds.filter((feed) =>
    selectedIds.has(feed.id),
  );
  const isAllSelected =
    selectableVisibleFeeds.length > 0 &&
    visibleSelectedIds.length === selectableVisibleFeeds.length;
  const isPartialSelected =
    visibleSelectedIds.length > 0 &&
    visibleSelectedIds.length < selectableVisibleFeeds.length;

  const handleSelectAll = () => {
    if (isAllSelected) {
      // 只取消当前可见且可勾选项，被筛选 / 搜索隐藏的已选项保持不变
      const next = new Set(selectedIds);
      selectableVisibleFeeds.forEach((feed) => next.delete(feed.id));
      setSelectedIds(next);
    } else {
      const next = new Set(selectedIds);
      selectableVisibleFeeds.forEach((feed) => next.add(feed.id));
      setSelectedIds(next);
    }
  };

  const handleSelect = (id: string) => {
    const newSelected = new Set(selectedIds);
    if (newSelected.has(id)) {
      newSelected.delete(id);
    } else {
      newSelected.add(id);
    }
    setSelectedIds(newSelected);
  };

  const handleRefreshAll = async () => {
    setError(null);
    setIsRefreshing(true);
    try {
      await refreshAllFeeds();
      queryClient.invalidateQueries({ queryKey: ["entries"] });
      queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
    } catch (err) {
      if (err instanceof ApiError && err.status === 409) {
        setError(t("feeds.refresh_in_progress"));
      } else {
        setError(t("feeds.refresh_failed"));
      }
    } finally {
      setIsRefreshing(false);
    }
  };

  const handleDeleteSelected = async () => {
    // 只删除当前可见且已勾选的项，避免误删被筛选 / 搜索隐藏的订阅；
    // 远端失败的条目保留本地，错误原文回显。
    const idsToDelete = visibleSelectedIds.map((feed) => feed.id);
    if (idsToDelete.length === 0) return;

    setError(null);
    setIsDeleting(true);
    try {
      await deleteFeeds(idsToDelete);
      setSelectedIds(new Set());
      await refetch();
      queryClient.invalidateQueries({ queryKey: ["folders"] });
      queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
    } catch (err) {
      setError(
        err instanceof ApiError && err.message
          ? err.message
          : t("feeds.delete_failed"),
      );
    } finally {
      setIsDeleting(false);
    }
  };

  if (isLoading) {
    return (
      <div className="flex h-40 items-center justify-center">
        <div className="size-6 animate-spin rounded-full border-2 border-primary border-t-transparent" />
      </div>
    );
  }

  return (
    <div className="space-y-3">
      {/* 顶栏：数量文字 + 筛选胶囊 + 搜索框 + 全部更新 + 批量删除（草图 B `.mg-bar`，窄屏换行不溢出） */}
      <div className="flex flex-wrap items-center gap-2 px-1">
        <span className="mr-1 shrink-0 text-[12.5px] tabular-nums text-muted-foreground">
          {t("feeds.subscribed_feeds", { count: feeds.length })}
        </span>
        <div className="flex shrink-0 gap-1 rounded-full border border-border p-0.5">
          {(
            [
              { value: "all" as const, label: t("feeds.filter_all") },
              {
                value: "custom" as const,
                label: t("feeds.filter_custom", { count: customCount }),
              },
              {
                value: "plain" as const,
                label: t("feeds.filter_plain"),
              },
            ]
          ).map((option) => (
            <button
              key={option.value}
              type="button"
              onClick={() => setOverrideFilter(option.value)}
              className={cn(
                "rounded-full px-2.5 py-0.5 text-xs transition-colors duration-200",
                overrideFilter === option.value
                  ? "bg-item-active text-foreground"
                  : "text-muted-foreground hover:text-foreground",
              )}
            >
              {option.label}
            </button>
          ))}
        </div>

        <div className="min-w-0 flex-1" />

        <div className="relative w-40 max-w-full">
          <Search
            aria-hidden="true"
            className="pointer-events-none absolute left-2.5 top-1/2 size-3.5 -translate-y-1/2 text-muted-foreground"
          />
          <input
            type="text"
            value={searchQuery}
            onChange={(event) => setSearchQuery(event.target.value)}
            placeholder={t("feeds.search_placeholder")}
            aria-label={t("feeds.search_placeholder")}
            spellCheck={false}
            autoComplete="off"
            className={cn(
              "w-full rounded-field border border-border bg-background py-1.5 pl-8 pr-3 text-sm",
              "focus:outline-none focus:ring-2 focus:ring-primary/50",
              "placeholder:text-muted-foreground",
            )}
          />
        </div>

        <Button
          type="button"
          size="sm"
          variant="outline"
          isDisabled={isRefreshing}
          onPress={() => void handleRefreshAll()}
        >
          <RefreshCw
            className={cn("size-3.5", isRefreshing && "animate-spin")}
          />
          {isRefreshing ? t("feeds.refreshing") : t("feeds.refresh_all")}
        </Button>
        <Button
          type="button"
          size="sm"
          variant="danger"
          isDisabled={visibleSelectedIds.length === 0 || isDeleting}
          onPress={() => void handleDeleteSelected()}
        >
          <Trash2 className="size-3.5" />
          {isDeleting
            ? t("feeds.deleting")
            : t("feeds.delete_count", { count: visibleSelectedIds.length })}
        </Button>
      </div>

      {/* Error message */}
      {error && (
        <div className="rounded-md bg-destructive/10 px-3 py-2 text-sm text-destructive">
          {error}
        </div>
      )}

      {/* Table */}
      {feeds.length === 0 ? (
        <div className="rounded-2xl border border-dashed border-border bg-secondary/20 p-8 text-center">
          <p className="text-sm text-muted-foreground">
            {t("feeds.no_feeds")}
          </p>
        </div>
      ) : visibleFeeds.length === 0 ? (
        <div className="rounded-2xl border border-dashed border-border bg-secondary/20 p-8 text-center">
          <p className="text-sm text-muted-foreground">
            {t("feeds.no_matches")}
          </p>
        </div>
      ) : (
        <div className="overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm">
          <div className="overflow-x-auto">
            <table className="w-full min-w-[600px] text-sm">
              <thead className="bg-secondary/50">
                <tr>
                  <th className="w-10 px-3 py-2 text-left">
                    <button
                      type="button"
                      onClick={handleSelectAll}
                      className={cn(
                        "flex size-4 items-center justify-center rounded border transition-colors",
                        isAllSelected
                          ? "border-primary bg-primary text-primary-foreground"
                          : isPartialSelected
                            ? "border-primary bg-primary/50 text-primary-foreground"
                            : "border-border bg-background hover:border-primary/50",
                      )}
                    >
                      {(isAllSelected || isPartialSelected) && (
                        <svg
                          className="size-3"
                          fill="none"
                          stroke="currentColor"
                          viewBox="0 0 24 24"
                        >
                          <path
                            strokeLinecap="round"
                            strokeLinejoin="round"
                            strokeWidth={3}
                            d={
                              isPartialSelected ? "M5 12h14" : "M5 13l4 4L19 7"
                            }
                          />
                        </svg>
                      )}
                    </button>
                  </th>
                  <th className="px-3 py-2 text-left font-medium text-muted-foreground">
                    <button
                      type="button"
                      onClick={() => handleSort("title")}
                      className="flex items-center hover:text-foreground transition-colors"
                    >
                      {t("feeds.name")}
                      {renderSortIcon("title")}
                    </button>
                  </th>
                  <th className="hidden sm:table-cell w-28 px-3 py-2 text-left font-medium text-muted-foreground">
                    <button
                      type="button"
                      onClick={() => handleSort("createdAt")}
                      className="flex items-center hover:text-foreground transition-colors"
                    >
                      {t("feeds.subscribe_date")}
                      {renderSortIcon("createdAt")}
                    </button>
                  </th>
                  <th className="hidden sm:table-cell w-36 px-3 py-2 text-left font-medium text-muted-foreground">
                    <button
                      type="button"
                      onClick={() => handleSort("updatedAt")}
                      className="flex items-center hover:text-foreground transition-colors"
                    >
                      {t("feeds.last_update")}
                      {renderSortIcon("updatedAt")}
                    </button>
                  </th>
                  <th className="w-16 px-3 py-2 text-left font-medium text-muted-foreground">
                    {t("feeds.actions")}
                  </th>
                </tr>
              </thead>
              <tbody className="divide-y divide-border">
                {visibleFeeds.map((feed: Feed) => {
                  const isSelected = selectedIds.has(feed.id);
                  return (
                    <tr
                      key={feed.id}
                      className={cn(
                        "transition-colors",
                        isSelected ? "bg-primary/5" : "hover:bg-secondary/30",
                      )}
                    >
                      <td className="px-3 py-2">
                        <button
                          type="button"
                          onClick={() => handleSelect(feed.id)}
                          aria-label={t("feeds.sync_source_badge")}
                          className={cn(
                            "flex size-4 items-center justify-center rounded border transition-colors",
                            isSelected
                              ? "border-primary bg-primary text-primary-foreground"
                              : "border-border bg-background hover:border-primary/50",
                          )}
                        >
                          {isSelected && (
                            <svg
                              className="size-3"
                              fill="none"
                              stroke="currentColor"
                              viewBox="0 0 24 24"
                            >
                              <path
                                strokeLinecap="round"
                                strokeLinejoin="round"
                                strokeWidth={3}
                                d="M5 13l4 4L19 7"
                              />
                            </svg>
                          )}
                        </button>
                      </td>
                      <td className="max-w-[200px] px-3 py-2">
                        <div className="flex items-center gap-2">
                          <FeedIconWithSyncSourceBadge
                            iconPath={feed.iconPath}
                            syncSource={feed.syncSource}
                            className="size-4 shrink-0 items-center justify-center rounded bg-secondary"
                            imageClassName="size-4 rounded-[var(--ui-icon-radius,4px)] object-contain"
                            placeholderClassName="size-3 text-muted-foreground"
                          />
                          <span
                            className="truncate font-medium"
                            title={feed.title}
                          >
                            {feed.title}
                          </span>
                        </div>
                      </td>
                      <td className="hidden sm:table-cell px-3 py-2 text-muted-foreground">
                        {formatDate(feed.createdAt)}
                      </td>
                      <td className="hidden sm:table-cell px-3 py-2 text-muted-foreground">
                        {formatDateTime(feed.updatedAt)}
                      </td>
                      <td className="px-3 py-2">
                        <button
                          type="button"
                          onClick={() => handleOpenEdit(feed)}
                          className={cn(
                            "flex size-7 items-center justify-center rounded transition-colors",
                            "text-muted-foreground hover:bg-secondary hover:text-foreground",
                          )}
                          title={t("feeds.edit")}
                        >
                          <svg
                            className="size-4"
                            fill="none"
                            stroke="currentColor"
                            viewBox="0 0 24 24"
                          >
                            <path
                              strokeLinecap="round"
                              strokeLinejoin="round"
                              strokeWidth={2}
                              d="M11 5H6a2 2 0 00-2 2v11a2 2 0 002 2h11a2 2 0 002-2v-5m-1.414-9.414a2 2 0 112.828 2.828L11.828 15H9v-2.828l8.586-8.586z"
                            />
                          </svg>
                        </button>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </div>
      )}

      <EditFeedDialog
        feed={editingFeedLatest}
        open={editingFeedLatest !== null}
        onOpenChange={(open) => !open && setEditingFeed(null)}
      />
    </div>
  );
}
