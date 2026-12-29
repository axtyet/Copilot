import { useState, useCallback } from "react";
import { useTranslation } from "react-i18next";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import {
  ApiError,
  createFeed,
  createFolder,
  getSyncAddPolicy,
  listFeeds,
  listFolders,
  moveFeedToFolder,
  previewFeed,
} from "@/api";
import { getErrorMessage } from "@/lib/errors";
import { useFeedUrlRewrite } from "@/plugins/useFeedUrlRewrite";
import { planDomainGroup } from "@/lib/feed-group";
import { showToast } from "@/stores/toast-store";
import type { TFunction } from "i18next";
import type {
  ContentType,
  FeedPreview,
  Folder,
  SyncSourceAddPolicy,
} from "@/types/api";
import { SYNC_ADD_POLICY_QUERY_KEY } from "@/plugins/syncSourceKeys";

/** 文件夹路径分段（`父 / 子` 或 `父/子`）；多于一段 = 嵌套文件夹。 */
function folderSegments(folderName: string): string[] {
  return folderName
    .split("/")
    .map((part) => part.trim())
    .filter((part) => part.length > 0);
}

/** 该输入是否指向嵌套文件夹（路径层级 > 1）。 */
export function isNestedFolderName(folderName: string): boolean {
  return folderSegments(folderName).length > 1;
}

export interface SubscribeOptions {
  folderName?: string;
  title?: string;
  targetFolderType?: ContentType;
  /** R18 内容：订阅后该源条目在列表/预览里整卡模糊 */
  isR18?: boolean;
  /** 同步源额外字段（contexts 含 create 的声明字段；后端暂未消费时忽略） */
  syncFields?: Record<string, string>;
}

interface UseAddFeedReturn {
  feedPreview: FeedPreview | null;
  isLoading: boolean;
  error: string | null;
  /** 用户输入的地址被插件改写到其它实例时，这里是原始地址 */
  rewrittenFrom: string | null;
  /** 当前新增订阅路由策略（是否由同步源插件接管、嵌套约束等）；未加载时为 undefined */
  addPolicy: SyncSourceAddPolicy | undefined;
  discoverFeed: (url: string) => Promise<void>;
  subscribeFeed: (
    feedUrl: string,
    options: SubscribeOptions,
  ) => Promise<boolean>;
  clearPreview: () => void;
  clearError: () => void;
}

/**
 * 52-5：添加成功后试着「按网站域名自动分组」。
 *
 * 只在调用方确认「用户没手选文件夹」后执行；判定逻辑在 `planDomainGroup`（纯函数、可单测），
 * 这里只负责取数、建文件夹、挪订阅、失效缓存、说一句人话。
 * 任何一步出错都吞掉（订阅已经成功了，不能因为收拾失败反过来报错）。
 */
async function maybeAutoGroupByDomain(
  feedId: string,
  contentType: ContentType,
  queryClient: ReturnType<typeof useQueryClient>,
  t: TFunction,
): Promise<void> {
  try {
    const feeds = await listFeeds();
    const plan = planDomainGroup(feeds, feedId, contentType);
    if (!plan) return;

    // 文件夹必须**按域名找、没有才建**：同名同层的文件夹后端回 409（folder_service.go:81），
    // 直接 createFolder 会在「用户早就有一个同名夹」时整个抛错、被下面的 catch 吞掉，
    // 表现成「分组静默没生效」（真机实测抓到：库里有 127.0.0.1 夹后，两次添加都没挪）。
    const folders = await listFolders();
    let folder = folders.find(
      (item) =>
        item.name.toLowerCase() === plan.name.toLowerCase() &&
        item.type === contentType &&
        !item.parentId,
    );
    if (!folder) {
      folder = await createFolder({ name: plan.name, type: contentType });
    }
    await Promise.all(
      plan.feedIds.map((id) => moveFeedToFolder(id, folder.id)),
    );
    await queryClient.invalidateQueries({ queryKey: ["folders"] });
    await queryClient.invalidateQueries({ queryKey: ["feeds"] });
    showToast(
      t("add_feed.auto_grouped", { name: plan.name, count: plan.feedIds.length }),
    );
  } catch (err) {
    console.warn("auto group by domain failed", err);
  }
}

async function findOrCreateFolder(
  folderName: string,
  existingFolders: Folder[],
  targetType: ContentType,
): Promise<string> {
  // 20-3：支持多层路径（`父 / 子` 或 `父/子`），逐层 find-or-create。
  // 不这么做的话，同名子文件夹会误匹配到别的层，新建也只能建在根目录。
  const segments = folderName
    .split("/")
    .map((part) => part.trim())
    .filter((part) => part.length > 0);
  if (segments.length === 0) {
    throw new Error("empty folder name");
  }
  const knownFolders = [...existingFolders];
  let parentId: string | undefined;
  for (const segment of segments) {
    const existing = knownFolders.find(
      (folder) =>
        folder.name.toLowerCase() === segment.toLowerCase() &&
        folder.type === targetType &&
        (folder.parentId ?? undefined) === parentId,
    );
    if (existing) {
      parentId = existing.id;
    } else {
      const created = await createFolder({
        name: segment,
        parentId,
        type: targetType,
      });
      knownFolders.push(created);
      parentId = created.id;
    }
  }
  return parentId as string;
}

export function useAddFeed(
  contentType: ContentType = "article",
): UseAddFeedReturn {
  const [feedPreview, setFeedPreview] = useState<FeedPreview | null>(null);
  const [isLoading, setIsLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  // 新增订阅路由策略：是否有同步源插件接管、是否允许嵌套文件夹等（后端兜底报错）。
  // 策略随插件启用状态 / 设置开关变化，进入新增页始终拉最新：staleTime 0 + 每次挂载重取。
  const { data: addPolicy } = useQuery({
    queryKey: SYNC_ADD_POLICY_QUERY_KEY,
    queryFn: getSyncAddPolicy,
    staleTime: 0,
    refetchOnMount: "always",
  });
  // 地址改写 hook：已启用且声明了 urlRewrite 动作的插件可把地址改写到自有实例；未命中保持原样。
  const { rewrite } = useFeedUrlRewrite();
  const [rewrittenFrom, setRewrittenFrom] = useState<string | null>(null);

  const applyUrlRewrite = useCallback(
    async (rawUrl: string): Promise<string> => {
      const outcome = await rewrite(rawUrl);
      if (!outcome) return rawUrl;

      setRewrittenFrom(outcome.original);
      return outcome.url;
    },
    [rewrite],
  );

  const clearPreview = useCallback(() => {
    setFeedPreview(null);
    setRewrittenFrom(null);
  }, []);

  const clearError = useCallback(() => {
    setError(null);
  }, []);

  const discoverFeed = useCallback(async (url: string) => {
    setIsLoading(true);
    setError(null);
    setFeedPreview(null);
    setRewrittenFrom(null);

    try {
      const rewritten = await applyUrlRewrite(url);
      const data = await previewFeed(rewritten);
      setFeedPreview(data);
    } catch (err) {
      setError(
        getErrorMessage(
          err,
          "Failed to fetch feed. Please check the URL and try again.",
        ),
      );
    } finally {
      setIsLoading(false);
    }
  }, [applyUrlRewrite]);

  const subscribeFeed = useCallback(
    async (feedUrl: string, options: SubscribeOptions): Promise<boolean> => {
      setIsLoading(true);
      setError(null);

      try {
        // 同步源不允许嵌套文件夹时，自由输入的多层路径在前端先拦一道（后端 400 仍兜底）。
        if (
          addPolicy?.active &&
          addPolicy.allowNestedFolders === false &&
          options.folderName &&
          isNestedFolderName(options.folderName)
        ) {
          setError(
            t("add_feed.sync_nested_folder_unsupported", {
              plugin: addPolicy.pluginName ?? "",
            }),
          );
          return false;
        }

        let folderId: string | undefined;
        let feedType: ContentType = contentType;

        if (options.folderName) {
          const folders = await listFolders();
          const targetType = options.targetFolderType || contentType;
          folderId = await findOrCreateFolder(
            options.folderName,
            folders,
            targetType,
          );
          feedType = targetType;
          await queryClient.invalidateQueries({ queryKey: ["folders"] });
        }

        const subscribedUrl = await applyUrlRewrite(feedUrl);
        const created = await createFeed({
          url: subscribedUrl,
          folderId,
          title: options.title,
          type: feedType,
          isR18: options.isR18,
          syncFields: options.syncFields,
        });
        await queryClient.invalidateQueries({ queryKey: ["feeds"] });
        await queryClient.invalidateQueries({ queryKey: ["folders"] });
        await queryClient.invalidateQueries({ queryKey: ["entries"] });
        await queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });

        // 52-5：这条也没进文件夹时，试着按网站域名自动分组（口径与触发条件见 lib/feed-group.ts）。
        // 失败不影响订阅本身 —— 已经订阅成功了，分组只是顺手收拾。
        // 同步源托管订阅跳过自动分组：自动建文件夹 / 挪动会回写远端分类，可能触发根目录 / 嵌套拒绝。
        if (!folderId && created.sourceType !== "plugin") {
          await maybeAutoGroupByDomain(
            created.id,
            feedType,
            queryClient,
            t,
          );
        }
        return true;
      } catch (err) {
        if (err instanceof ApiError && err.message === "feed_exists") {
          setError(t("add_feed.feed_exists"));
        } else if (err instanceof ApiError && err.message) {
          // 同步源远端拒绝的原文（含上游返回文本）直接回显，不一律兜底
          setError(err.message);
        } else {
          setError(getErrorMessage(err, "Failed to subscribe to feed."));
        }
        return false;
      } finally {
        setIsLoading(false);
      }
    },
    [applyUrlRewrite, queryClient, contentType, t, addPolicy],
  );

  return {
    feedPreview,
    isLoading,
    error,
    rewrittenFrom,
    addPolicy,
    discoverFeed,
    subscribeFeed,
    clearPreview,
    clearError,
  };
}
