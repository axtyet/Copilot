import { useCallback, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useQueryClient } from "@tanstack/react-query";
import { getRefreshStatus, isRefreshInProgress, refreshAllFeeds, refreshFeeds } from "@/api";
import { useFeeds } from "@/hooks/useFeeds";
import { useFolders } from "@/hooks/useFolders";
import { showToast, showKeyedToast } from "@/stores/toast-store";
import { REFRESH_TOAST_KEY } from "@/stores/refresh-report-store";
import { collectDescendantFolderIds } from "@/lib/folder-tree";
import { isStarredAll, type SelectionType } from "@/hooks/useSelection";
import type { ContentType } from "@/types/api";

/** 触发后等后端真正进入刷新态的最短时间（避免 POST 刚回来就误判「已结束」） */
const START_GRACE_MS = 2_500;
/** 兜底最长等待，避免后端状态接口异常时按钮一直转 */
const MAX_WAIT_MS = 5 * 60 * 1000;

/**
 * 图片 / 视频这类非 EntryList 的视图共用的「刷新当前范围」小钩子。
 *
 * 语义与文章列表一致：选中单个源刷该源、文件夹刷整棵子树、全部刷当前内容类型的全部源，
 * 星标或算不出范围时刷新全部。刷新进度沿用全局 `refreshStatus`，按钮转圈直到后端跑完。
 */
export function useViewRefresh(selection: SelectionType, contentType: ContentType) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const { data: feeds = [] } = useFeeds();
  const { data: folders = [] } = useFolders();
  const [localRefreshing, setLocalRefreshing] = useState(false);
  const [progress, setProgress] = useState<{ total: number; completed: number } | null>(null);
  const startedAtRef = useRef(0);
  const sawRefreshingRef = useRef(false);
  const pollRef = useRef<number | null>(null);

  const stopPolling = useCallback(() => {
    if (pollRef.current !== null) {
      window.clearInterval(pollRef.current);
      pollRef.current = null;
    }
  }, []);

  useEffect(() => stopPolling, [stopPolling]);

  const handleRefresh = useCallback(async () => {
    if (localRefreshing) return;

    let ids: string[] = [];
    if (isStarredAll(selection)) {
      // 全局全部星标：刷新范围是全部订阅（ids 为空即刷新全部）
    } else if (selection.type === "feed") {
      ids = [selection.feedId];
    } else if (selection.type === "folder") {
      const folderIds = collectDescendantFolderIds(folders, selection.folderId);
      ids = feeds
        .filter((feed) => feed.folderId && folderIds.has(feed.folderId))
        .map((feed) => feed.id);
    } else if (selection.type === "all") {
      ids = feeds
        .filter((feed) => (feed.type ?? "article") === contentType)
        .map((feed) => feed.id);
    }

    setLocalRefreshing(true);
    startedAtRef.current = Date.now();
    sawRefreshingRef.current = false;
    stopPolling();

    pollRef.current = window.setInterval(() => {
      void getRefreshStatus()
        .then((status) => {
          setProgress({
            total: status.total || 0,
            completed: status.completed || 0,
          });
          if (status.isRefreshing) {
            sawRefreshingRef.current = true;
            return;
          }
          const settled =
            sawRefreshingRef.current ||
            Date.now() - startedAtRef.current > START_GRACE_MS;
          if (settled || Date.now() - startedAtRef.current > MAX_WAIT_MS) {
            stopPolling();
            setLocalRefreshing(false);
            setProgress(null);
          }
        })
        .catch(() => {
          /* 进度接口只是显示用，失败就继续等下一轮 */
        });
    }, 500);

    showKeyedToast(
      REFRESH_TOAST_KEY,
      ids.length > 0
        ? t("entry.refreshing_n_feeds", { count: ids.length })
        : t("entry.refreshing_all"),
    );

    try {
      if (ids.length > 0) await refreshFeeds(ids);
      else await refreshAllFeeds();
      // 让 watcher 立刻进入快轮询，完成反馈不用等空闲 5 秒
      queryClient.invalidateQueries({ queryKey: ["refreshStatus"] });
    } catch (err) {
      if (isRefreshInProgress(err)) {
        // 已有一轮在跑：进度轮询继续跟着它显示，不当作失败、也别清本地状态
        return;
      }
      stopPolling();
      setLocalRefreshing(false);
      setProgress(null);
      showToast(t("entry.refresh_failed"));
    }
  }, [
    contentType,
    feeds,
    folders,
    localRefreshing,
    selection,
    stopPolling,
    t,
    queryClient,
  ]);

  return {
    onRefresh: handleRefresh,
    isRefreshing: localRefreshing,
    refreshTotal: progress?.total ?? 0,
    refreshCompleted: progress?.completed ?? 0,
  };
}
