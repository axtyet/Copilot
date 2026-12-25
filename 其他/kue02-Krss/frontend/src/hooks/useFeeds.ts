import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import {
  listFeeds,
  deleteFeed,
  updateFeed,
  updateFeedType,
  updateFeedAI,
  updateFeedProxy,
} from "@/api";
import type { ContentType, ProxyMode } from "@/types/api";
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
    }) =>
      updateFeed(payload.id, {
        title: payload.title,
        folderId: payload.folderId,
        summaryPromptReminder: payload.summaryPromptReminder,
        sortOrder: payload.sortOrder,
      }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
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

/** 分类批量设置：把一个分类下所有订阅的覆盖项一次写完（逐条走同一个接口，并发） */
export function useUpdateFeedsOverrides() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (payload: {
      feedIds: string[];
      autoTranslate?: boolean | null;
      autoSummary?: boolean | null;
      /** null = 跟随全局；true / false = 覆盖 */
      qualityAutoScore?: boolean | null;
      readerMode?: boolean | null;
      /** undefined = 不修改（请求里不带该字段，后端保持原值） */
      isR18?: boolean;
      /** undefined = 不修改（不调用代理接口） */
      proxyMode?: "inherit" | "proxy" | "direct";
    }): Promise<BulkOverridesResult> => {
      // 每个订阅先写 AI 覆盖，代理非「不修改」时再写代理；单条失败不中断其余，
      // 用 allSettled 统计成功/失败条数，避免「改了一半却报整体失败」。
      //
      // 注意：后端 PATCH /ai 把 nil 解释为「清空覆盖 = 跟随全局」，所以四个 AI 字段
      // 全为「不修改」(undefined) 时**不能**发一个空对象过去，否则会把订阅原有的
      // 自动翻译/摘要/打开方式/质量覆盖全清掉。此时整条 AI 请求直接跳过。
      const hasAiChange =
        payload.autoTranslate !== undefined ||
        payload.autoSummary !== undefined ||
        payload.qualityAutoScore !== undefined ||
        payload.readerMode !== undefined;
      const outcomes = await Promise.allSettled(
        payload.feedIds.map(async (id) => {
          if (hasAiChange) {
            await updateFeedAI(id, {
              autoTranslate: payload.autoTranslate,
              autoSummary: payload.autoSummary,
              qualityAutoScore: payload.qualityAutoScore,
              readerMode: payload.readerMode,
              isR18: payload.isR18,
            });
          }
          if (payload.proxyMode !== undefined) {
            const mode: ProxyMode = payload.proxyMode;
            await updateFeedProxy(id, { mode });
          }
        }),
      );
      const failed = outcomes.filter((o) => o.status === "rejected").length;
      const total = payload.feedIds.length;
      return { total, succeeded: total - failed, failed };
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

export function useUpdateFeedAI() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (payload: {
      id: string;
      autoTranslate?: boolean | null;
      autoSummary?: boolean | null;
      qualityAutoScore?: boolean | null;
      readerMode?: boolean | null;
      isR18?: boolean | null;
    }) =>
      updateFeedAI(payload.id, {
        autoTranslate: payload.autoTranslate,
        autoSummary: payload.autoSummary,
        qualityAutoScore: payload.qualityAutoScore,
        readerMode: payload.readerMode,
        isR18: payload.isR18,
      }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
    },
  });
}
