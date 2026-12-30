import { useCallback } from "react";
import { useTranslation } from "react-i18next";
import { useQueryClient } from "@tanstack/react-query";
import {
  ApiError,
  isRefreshInProgress,
  moveFeedToFolder,
  refreshFeeds,
} from "@/api";
import { showToast, showKeyedToast } from "@/stores/toast-store";
import { REFRESH_TOAST_KEY } from "@/stores/refresh-report-store";
import {
  useDeleteFeed,
  useFeeds,
  useUpdateFeedType,
} from "@/hooks/useFeeds";
import { useFolders } from "@/hooks/useFolders";
import { requestEntriesHeadSync } from "@/lib/entries-head-sync";
import { preflightEditFeed } from "@/lib/sync-source-metadata";
import { useEditingFeedStore } from "@/stores/editing-feed-store";
import type { FeedMenuActions } from "@/components/feed/FeedContextMenuItems";
import type { ContentType, Folder } from "@/types/api";

/**
 * 订阅右键菜单的**唯一一份行为**（卡 B：第一栏与第二栏共用）。
 *
 * 原来这五个函数只活在 `Sidebar.tsx` 里（作为 props 传给 FeedItem），
 * 第二栏要复用就得把实现抽出来 —— 与 `FeedContextMenuItems`（呈现）配对，
 * 两栏渲染同一份组件、调用同一份函数，不照抄第二份。
 */
export function useFeedMenuActions(): Required<FeedMenuActions> & {
  folders: Folder[];
} {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const { data: allFeeds = [] } = useFeeds();
  const { data: folders = [] } = useFolders();
  const { mutateAsync: deleteFeed } = useDeleteFeed();
  const { mutate: updateFeedType } = useUpdateFeedType();
  const openForFeed = useEditingFeedStore((state) => state.openForFeed);

  const handleEditFeed = useCallback(
    (feedId: string) => {
      const feed = allFeeds.find((item) => item.id === feedId);
      if (!feed) return;
      // 插件托管订阅：打开弹层前先跑轻量元数据同步（最多等 1.5s，超时/失败静默继续）；
      // 本地 RSS / MCP 预检直接 resolve，不发请求。
      void preflightEditFeed(feed, queryClient).then(() => openForFeed(feed));
    },
    [allFeeds, openForFeed, queryClient],
  );

  const handleDeleteFeed = useCallback(
    async (feedId: string) => {
      try {
        await deleteFeed(feedId);
      } catch (err) {
        // 同步源远端拒绝删除（规则 / 远端分类冲突等）时回显后端原文；失败条目保留本地。
        showToast(
          err instanceof ApiError && err.message
            ? err.message
            : t("feeds.delete_failed"),
        );
      }
    },
    [deleteFeed, t],
  );

  const handleMoveToFolder = useCallback(
    async (feedId: string, folderId: string | null) => {
      const feed = allFeeds.find((item) => item.id === feedId);
      if (!feed) return;

      // 本地订阅要求目标文件夹同类型；同步源托管订阅跳过类型校验（远端自己判分类 / 嵌套）。
      if (folderId !== null && feed.sourceType !== "plugin") {
        const folder = folders.find((item) => item.id === folderId);
        if (!folder || folder.type !== feed.type) {
          return;
        }
      }

      try {
        await moveFeedToFolder(feedId, folderId);
        queryClient.invalidateQueries({ queryKey: ["feeds"] });
        queryClient.invalidateQueries({ queryKey: ["folders"] });
        queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
      } catch (err) {
        // 远端拒绝移动（嵌套文件夹 / 根目录 / 分类不符等）时回显后端原文。
        showToast(
          err instanceof ApiError && err.message
            ? err.message
            : t("feeds.move_failed"),
        );
      }
    },
    [allFeeds, folders, queryClient, t],
  );

  const handleChangeFeedType = useCallback(
    (feedId: string, type: ContentType) => {
      updateFeedType({ id: feedId, type });
    },
    [updateFeedType],
  );

  // 侧栏右键「刷新」：只刷这一个源
  const handleRefreshFeed = useCallback(
    async (feedId: string) => {
      try {
        await refreshFeeds([feedId]);
        void requestEntriesHeadSync(queryClient);
        queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
        queryClient.invalidateQueries({ queryKey: ["feeds"] });
        // 12-10：立刻拉一次刷新状态，中栏进度条与结果弹框不用等下一轮轮询
        queryClient.invalidateQueries({ queryKey: ["refreshStatus"] });
        showKeyedToast(REFRESH_TOAST_KEY, t("entry.refreshing_n_feeds", { count: 1 }));
      } catch (err) {
        if (isRefreshInProgress(err)) {
          showToast(t("feeds.refresh_in_progress"));
          return;
        }
        showToast(t("entry.refresh_failed"));
      }
    },
    [queryClient, t],
  );

  return {
    folders,
    onRefresh: handleRefreshFeed,
    onEdit: handleEditFeed,
    onDelete: handleDeleteFeed,
    onMoveToFolder: handleMoveToFolder,
    onChangeType: handleChangeFeedType,
  };
}
