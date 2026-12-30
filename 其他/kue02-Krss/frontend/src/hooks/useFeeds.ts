import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import {
  listFeeds,
  deleteFeed,
  updateFeed,
  updateFeedType,
  moveFeedToFolder,
  updateFeedAI,
  updateFeedProxy,
  updateFeedIconBadgeOverrides,
} from "@/api";
import type {
  ContentType,
  Feed,
  FeedArticleMode,
  FeedIconBadgeOverrides,
  ProxyMode,
} from "@/types/api";
import { PROXY_SOURCES_QUERY_KEY } from "@/hooks/useProxySources";

export function useFeeds() {
  return useQuery({
    queryKey: ["feeds"],
    queryFn: () => listFeeds(),
  });
}

export function useDeleteFeed() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (id: string) => deleteFeed(id),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
      queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
    },
  });
}

export function useUpdateFeed() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (payload: {
      id: string;
      title: string;
      folderId?: string;
      summaryPromptReminder?: string;
      sortOrder?: number;
      url?: string;
      syncFields?: Record<string, string>;
    }) =>
      updateFeed(payload.id, {
        title: payload.title,
        folderId: payload.folderId,
        summaryPromptReminder: payload.summaryPromptReminder,
        sortOrder: payload.sortOrder,
        url: payload.url,
        syncFields: payload.syncFields,
      }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
      // 保存后编辑弹窗顶部统计条要重取（名字/文件夹等改动保存一次就刷新）
      queryClient.invalidateQueries({ queryKey: ["feed-stats"] });
    },
  });
}

/** 只挪文件夹（即时保存用）：不触发标题重抓，写成功后刷新订阅列表/文件夹树/未读数 */
export function useMoveFeedToFolder() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (payload: { id: string; folderId: string | null }) =>
      moveFeedToFolder(payload.id, payload.folderId),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
      queryClient.invalidateQueries({ queryKey: ["folders"] });
      queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
      queryClient.invalidateQueries({ queryKey: ["feed-stats"] });
    },
  });
}

export function useUpdateFeedType() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (payload: { id: string; type: ContentType }) =>
      updateFeedType(payload.id, payload.type),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
    },
  });
}

/** 分类批量设置的结果：成功条数 + 失败条数（部分失败时两者都 > 0） */
export interface BulkOverridesResult {
  total: number;
  succeeded: number;
  failed: number;
}

/** 批量覆盖里单个订阅的插件字段局部更新（只含本次选中且值变化的字段） */
export interface BulkOverridePluginUpdate {
  id: string;
  title: string;
  /** 当前文件夹 id（根目录订阅省略），避免 PUT 时被后端当成「移到根」 */
  folderId?: string;
  syncFields: Record<string, string>;
}

/** 小并发执行：避免 68 个订阅同时请求打爆后端/上游，同时保持单条失败不中断其余 */
export async function runWithConcurrency<T>(
  items: T[],
  limit: number,
  worker: (item: T) => Promise<void>,
): Promise<void> {
  let index = 0;
  const runner = async () => {
    while (index < items.length) {
      const current = index;
      index += 1;
      await worker(items[current]!);
    }
  };
  const count = Math.min(Math.max(1, limit), items.length);
  await Promise.all(Array.from({ length: count }, () => runner()));
}

/**
 * 分类批量设置：把一个分类下所有订阅的覆盖项一次写完。
 * 标准 AI/代理覆盖与插件字段局部更新按订阅合并：同一条订阅里的多项变更依次落到该订阅；
 * 单条失败不中断其余；并发有上限，避免整棵子树几十条订阅同时打爆后端/上游。
 */
export function useUpdateFeedsOverrides() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (payload: {
      feedIds: string[];
      autoTranslate?: boolean | null;
      autoSummary?: boolean | null;
      /** null = 跟随全局；true / false = 覆盖 */
      qualityAutoScore?: boolean | null;
      articleMode?: FeedArticleMode | null;
      /** undefined = 不修改（请求里不带该字段，后端保持原值） */
      isR18?: boolean;
      /** undefined = 不修改（不调用代理接口） */
      proxyMode?: "inherit" | "proxy" | "direct";
      /** 插件字段逐订阅局部 PUT；只传本订阅真实变化的字段，保留其它字段不动 */
      pluginUpdates?: BulkOverridePluginUpdate[];
      /** 订阅图标角标覆盖逐订阅局部 PATCH；只传真实变化的订阅 */
      badgeUpdates?: { id: string; overrides: FeedIconBadgeOverrides | null }[];
    }): Promise<BulkOverridesResult> => {
      // 每个订阅先写 AI 覆盖，代理非「不修改」时再写代理；单条失败不中断其余，
      // 用逐项捕获统计成功/失败条数，避免「改了一半却报整体失败」。
      //
      // 注意：PATCH /ai 的字段是「缺省=保持、显式 null=清空」，所以所有可写字段
      // （含 isR18）都为「不修改」(undefined) 时**不能**发空请求；反过来只改 R18
      // 也必须发出 AI 请求，否则用户只选 R18 时会静默成功却没有任何写入。
      const hasAiChange =
        payload.autoTranslate !== undefined ||
        payload.autoSummary !== undefined ||
        payload.qualityAutoScore !== undefined ||
        payload.articleMode !== undefined ||
        payload.isR18 !== undefined;
      const pluginUpdateById = new Map(
        (payload.pluginUpdates ?? []).map((update) => [update.id, update]),
      );
      const badgeUpdateById = new Map(
        (payload.badgeUpdates ?? []).map((update) => [update.id, update]),
      );
      // feedIds 可能包含只改插件字段的订阅；pluginUpdates 里也可能有只改插件字段、
      // 不在 feedIds 里的订阅：按订阅 id 合并成唯一任务列表。
      const standardIds = new Set(payload.feedIds);
      const taskIds = [
        ...new Set([
          ...payload.feedIds,
          ...(payload.pluginUpdates ?? []).map((u) => u.id),
          ...(payload.badgeUpdates ?? []).map((u) => u.id),
        ]),
      ];
      let succeeded = 0;
      const runFeed = async (id: string) => {
        let failed = false;
        if (hasAiChange && standardIds.has(id)) {
          try {
            await updateFeedAI(id, {
              autoTranslate: payload.autoTranslate,
              autoSummary: payload.autoSummary,
              qualityAutoScore: payload.qualityAutoScore,
              articleMode: payload.articleMode,
              isR18: payload.isR18,
            });
          } catch {
            failed = true;
          }
        }
        if (payload.proxyMode !== undefined && standardIds.has(id)) {
          const mode: ProxyMode = payload.proxyMode;
          try {
            await updateFeedProxy(id, { mode });
          } catch {
            failed = true;
          }
        }
        const pluginUpdate = pluginUpdateById.get(id);
        if (pluginUpdate) {
          try {
            await updateFeed(id, {
              title: pluginUpdate.title,
              // folderId 缺省在后端表示移到根；带上当前文件夹才能保持原分组不动
              ...(pluginUpdate.folderId ? { folderId: pluginUpdate.folderId } : {}),
              syncFields: pluginUpdate.syncFields,
            });
          } catch {
            failed = true;
          }
        }
        const badgeUpdate = badgeUpdateById.get(id);
        if (badgeUpdate) {
          try {
            await updateFeedIconBadgeOverrides(id, badgeUpdate.overrides);
          } catch {
            failed = true;
          }
        }
        if (!failed) succeeded += 1;
      };
      await runWithConcurrency(taskIds, 4, runFeed);
      const total = taskIds.length;
      return { total, succeeded, failed: total - succeeded };
    },
    // 无论整体成功还是部分失败，服务端都可能已改了一部分，必须刷新缓存，
    // 否则界面仍是旧值、用户会误判「什么都没变」。
    onSettled: () => {
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
      // 代理改动后，代理来源一览 / 文件夹树也要一起刷新（与 useUpdateFeedProxy 保持一致）
      queryClient.invalidateQueries({ queryKey: PROXY_SOURCES_QUERY_KEY });
      queryClient.invalidateQueries({ queryKey: ["folders"] });
    },
  });
}

/** 编辑订阅：即时保存订阅级图标角标覆盖（null = 跟随全局） */
export function useUpdateFeedIconBadgeOverrides() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (payload: {
      id: string;
      overrides: FeedIconBadgeOverrides | null;
    }) => updateFeedIconBadgeOverrides(payload.id, payload.overrides),
    onSuccess: (feed) => {
      queryClient.setQueryData<Feed[]>(["feeds"], (old) =>
        old?.map((item) => (item.id === feed.id ? { ...item, ...feed } : item)),
      );
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
    },
  });
}

export function useUpdateFeedAI() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (payload: {
      id: string;
      autoTranslate?: boolean | null;
      autoSummary?: boolean | null;
      qualityAutoScore?: boolean | null;
      articleMode?: FeedArticleMode | null;
      isR18?: boolean | null;
    }) =>
      updateFeedAI(payload.id, {
        autoTranslate: payload.autoTranslate,
        autoSummary: payload.autoSummary,
        qualityAutoScore: payload.qualityAutoScore,
        articleMode: payload.articleMode,
        isR18: payload.isR18,
      }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
    },
  });
}
