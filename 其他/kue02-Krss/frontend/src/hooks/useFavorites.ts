import { useEffect } from "react";
import {
  useInfiniteQuery,
  useMutation,
  useQuery,
  useQueryClient,
} from "@tanstack/react-query";
import {
  getFavorite,
  getFavoriteAI,
  getFavoriteContent,
  getFavoriteCount,
  getFavoriteStatus,
  getSiteCredential,
  addFavoritePublicAccount,
  deleteFavoritePublicAccount,
  deleteSiteCredentialAccount,
  listFavoritePublicAccounts,
  listFavorites,
  loadMoreFavoriteScope,
  removeFavorite,
  saveSiteCredential,
  saveSiteCredentialFields,
  summarizeFavorite,
  syncFavoriteAccount,
  syncFavorites,
  translateFavorite,
  updateFavoriteKind,
} from "@/api";
import i18n from "@/i18n";
import { showToast } from "@/stores/toast-store";
import { favoriteScopePollingInterval } from "@/components/favorites/favorite-scope-progress";
import type {
  FavoriteAIState,
  FavoriteKind,
  FavoriteSource,
  FavoriteSyncResult,
} from "@/types/favorites";

const FAVORITE_PAGE_SIZE = 40;

/** 侧栏视图切换器上的收藏角标总数。 */
export function useFavoriteCount() {
  return useQuery({
    queryKey: ["favorites", "count"],
    queryFn: getFavoriteCount,
    staleTime: 30_000,
  });
}

/** 各来源的登录态 / 上次同步 / 错误（来源管理弹窗用）。 */
export function useFavoriteStatus(enabled = true) {
  return useQuery({
    queryKey: ["favorites", "status"],
    queryFn: getFavoriteStatus,
    staleTime: 10_000,
    enabled,
  });
}

/** 收藏列表（分页加载；source / kind / account / folder 为空 = 全部）。 */
export function useFavorites(params: {
  source?: FavoriteSource | null;
  kind?: FavoriteKind | null;
  account?: string | null;
  folder?: string | null;
  query?: string;
}) {
  const source = params.source ?? null;
  const kind = params.kind ?? null;
  const account = params.account ?? null;
  const folder = params.folder ?? null;
  const query = params.query?.trim() ?? "";
  return useInfiniteQuery({
    queryKey: [
      "favorites",
      "list",
      source ?? "all",
      kind ?? "all",
      account ?? "all",
      folder ?? "all",
      query,
    ],
    queryFn: ({ pageParam }) =>
      listFavorites({
        source,
        kind,
        account,
        folder,
        q: query,
        limit: FAVORITE_PAGE_SIZE,
        offset: pageParam,
      }),
    initialPageParam: 0,
    getNextPageParam: (lastPage, allPages) => {
      const loaded = allPages.reduce((sum, page) => sum + page.items.length, 0);
      if (lastPage.items.length === 0 || loaded >= lastPage.total) return undefined;
      return loaded;
    },
    // 首次同步后的后台补齐会自动逐页落库：还有活跃补齐范围时短间隔刷新进度；
    // 只有冷却中的范围时放慢到 5 秒，冷却结束后台自动续跑后界面也能跟上。
    refetchInterval: (query) =>
      favoriteScopePollingInterval(query.state.data?.pages[0]?.scopes ?? []),
  });
}

/** 单条收藏（详情栏用；列表页数据不传进去，避免刷新/直达链接拿不到）。 */
export function useFavorite(id: string | null) {
  return useQuery({
    queryKey: ["favorites", "item", id],
    queryFn: () => getFavorite(id!),
    enabled: id !== null,
    staleTime: 30_000,
  });
}

/** 收藏详情按形态解析内容（文章抓全文 / 音乐解析音频）；仅详情需要时启用。 */
export function useFavoriteContent(id: string | null, enabled: boolean) {
  return useQuery({
    queryKey: ["favorites", "content", id],
    queryFn: () => getFavoriteContent(id!),
    enabled: id !== null && enabled,
    staleTime: 5 * 60_000,
    retry: false,
    // 失败时不要每次切回窗口/重连就自动重打源站（知乎等平台风控会因重复请求加重）；
    // 成功内容已由后端落库，只有用户主动点「重试」才重新请求。
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
  });
}

/** 同步收藏：成功后刷新列表/数量/状态，并提示结果。 */
export function useSyncFavorites() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (source?: FavoriteSource) => syncFavorites(source),
    onSuccess: (data) => {
      void queryClient.invalidateQueries({ queryKey: ["favorites"] });
      const results: FavoriteSyncResult[] = data.results ?? [];
      if (results.length === 0) return;
      const ok = results.filter((r) => !r.error);
      const failed = results.filter((r) => r.error);
      if (ok.length > 0) {
        const added = ok.reduce((sum, r) => sum + r.added, 0);
        const removed = ok.reduce((sum, r) => sum + r.removed, 0);
        const remaining = ok.reduce((sum, r) => sum + (r.remaining ?? 0), 0);
        showToast(
          i18n.t("favorites.sync_toast", {
            added,
            removed:
              removed > 0
                ? i18n.t("favorites.sync_toast_removed", { count: removed })
                : "",
            remaining:
              remaining > 0
                ? i18n.t("favorites.sync_toast_remaining", { count: remaining })
                : "",
          }),
        );
      }
      const firstWarning = ok.flatMap((r) => r.warnings ?? [])[0];
      if (firstWarning) {
        showToast(firstWarning);
      }
      if (failed.length > 0 && ok.length > 0) {
        showToast(`${failed.length} 个来源同步失败，点此查看`);
      }
    },
  });
}

/** 只刷新单个账号的收藏（独立 loading / 错误 toast 由调用方按账号维护）。 */
export function useSyncFavoriteAccount() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({
      source,
      accountId,
    }: {
      source: FavoriteSource;
      accountId: string;
    }) => syncFavoriteAccount(source, accountId),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ["favorites"] });
    },
  });
}

/** 按持久化游标继续加载某个收藏夹/列表下一页；成功后刷新列表与第一栏进度。 */
export function useLoadMoreFavoriteScope() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (scopeId: string) => loadMoreFavoriteScope(scopeId),
    // 失败（例如触发风控进入冷却）也刷新一次进度，让第一栏与底部看到冷却/错误状态。
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: ["favorites"] });
    },
  });
}

/** 手动标注收藏的内容形态（"auto" = 恢复自动识别）。 */
export function useUpdateFavoriteKind() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ id, kind }: { id: string; kind: FavoriteKind | "auto" }) =>
      updateFavoriteKind(id, kind),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ["favorites"] });
    },
  });
}

/** 取消收藏（先回原平台取消，成功后本地删除）。 */
export function useRemoveFavorite() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (id: string) => removeFavorite(id),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ["favorites"] });
    },
  });
}

/** 站点共享 Cookie（含同站点多账号列表）。 */
export function useSiteCredential(site: FavoriteSource, enabled = true) {
  return useQuery({
    queryKey: ["site-credentials", site],
    queryFn: () => getSiteCredential(site),
    staleTime: 15_000,
    enabled,
  });
}

/**
 * 保存 / 清空站点凭证：旧 Cookie 路径传 cookie，通用字段路径传 fields（token / apiKey …）；
 * B站 / 知乎 / X 共用，评论插件和播放器也会跟着生效。
 */
export function useSaveSiteCredential() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({
      site,
      cookie,
      fields,
      label,
    }: {
      site: FavoriteSource;
      cookie?: string;
      fields?: Record<string, string>;
      label?: string;
    }) =>
      fields !== undefined
        ? saveSiteCredentialFields(site, fields, label)
        : saveSiteCredential(site, cookie ?? "", label),
    onSuccess: (cred) => {
      void queryClient.invalidateQueries({
        queryKey: ["site-credentials", cred.site],
      });
      void queryClient.invalidateQueries({ queryKey: ["favorites", "status"] });
      // 评论插件读的是同一份 Cookie（后端会同步旧插件键），把它们的设置缓存也刷掉
      void queryClient.invalidateQueries({ queryKey: ["pluginSettings"] });
    },
  });
}

/** 删除站点下一个 Cookie 账号。 */
export function useDeleteSiteCredentialAccount() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ site, accountId }: { site: FavoriteSource; accountId: string }) =>
      deleteSiteCredentialAccount(site, accountId),
    onSuccess: (cred) => {
      void queryClient.invalidateQueries({ queryKey: ["site-credentials", cred.site] });
      // 删除账号会同时清理该账号名下的收藏与收藏夹，列表和收藏夹计数都要重新拉。
      void queryClient.invalidateQueries({ queryKey: ["favorites"] });
      void queryClient.invalidateQueries({ queryKey: ["pluginSettings"] });
    },
  });
}

/** RSSHub 公开主页 / 收藏夹来源。 */
export function useFavoritePublicAccounts(enabled = true) {
  return useQuery({
    queryKey: ["favorites", "public-accounts"],
    queryFn: listFavoritePublicAccounts,
    staleTime: 15_000,
    enabled,
  });
}

/** 添加公开主页来源（RSSHub 免登录拉取）。 */
export function useAddFavoritePublicAccount() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (payload: { source?: FavoriteSource; input: string; label?: string }) =>
      addFavoritePublicAccount(payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ["favorites", "public-accounts"] });
      void queryClient.invalidateQueries({ queryKey: ["favorites", "status"] });
    },
  });
}

/** 删除公开主页来源。 */
export function useDeleteFavoritePublicAccount() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (accountId: string) => deleteFavoritePublicAccount(accountId),
    onSuccess: () => {
      // 删除公开账号会立即清掉它的收藏与范围，前缀失效同时刷新列表、状态与账号列表。
      void queryClient.invalidateQueries({ queryKey: ["favorites"] });
    },
  });
}

/** 收藏详情 AI：读取已有缓存，提供手动翻译 / 总结；成功后回填同一缓存。 */
export function useFavoriteAI(id: string | null) {
  const queryClient = useQueryClient();
  const aiQuery = useQuery({
    queryKey: ["favorites", "ai", id],
    queryFn: () => getFavoriteAI(id!),
    enabled: id !== null,
    staleTime: 5 * 60_000,
    retry: false,
  });

  const translateMutation = useMutation<FavoriteAIState, Error, boolean>({
    mutationFn: (force) => translateFavorite(id!, force),
    onSuccess: (data) => {
      queryClient.setQueryData<FavoriteAIState>(["favorites", "ai", id], (prev) => ({
        ...prev,
        ...data,
      }));
    },
  });

  const summarizeMutation = useMutation<{ summary: string }, Error, boolean>({
    mutationFn: (force) => summarizeFavorite(id!, force),
    onSuccess: (data) => {
      queryClient.setQueryData<FavoriteAIState>(["favorites", "ai", id], (prev) => ({
        ...prev,
        summary: data.summary,
      }));
    },
  });

  return {
    ai: aiQuery.data,
    isTranslating: translateMutation.isPending,
    isSummarizing: summarizeMutation.isPending,
    translateError:
      translateMutation.error instanceof Error
        ? translateMutation.error.message
        : null,
    summaryError:
      summarizeMutation.error instanceof Error
        ? summarizeMutation.error.message
        : null,
    translate: translateMutation.mutate,
    summarize: summarizeMutation.mutate,
  };
}

/** 列表自动翻译：在途集合做并发上限控制，避免首屏一次性打满 AI 请求。 */
const favoriteAiInFlight = new Set<string>();
const MAX_FAVORITE_AI_CONCURRENCY = 3;

/**
 * 列表条目自动翻译：先读 `/ai` 缓存；缓存没有译文标题 / 摘要且开关开启时，
 * 串行受并发上限地触发一次翻译，成功后回填缓存。失败静默回退原文。
 */
export function useFavoriteItemAI(id: string, enabled: boolean): FavoriteAIState | undefined {
  const queryClient = useQueryClient();
  const aiQuery = useQuery({
    queryKey: ["favorites", "ai", id],
    queryFn: () => getFavoriteAI(id),
    enabled: enabled && Boolean(id),
    staleTime: 5 * 60_000,
    retry: false,
  });

  const translateMutation = useMutation<FavoriteAIState, Error, boolean>({
    mutationFn: () => translateFavorite(id, false),
    onSuccess: (data) => {
      queryClient.setQueryData<FavoriteAIState>(["favorites", "ai", id], (prev) => ({
        ...prev,
        ...data,
      }));
    },
  });

  useEffect(() => {
    if (!enabled || !id || !aiQuery.isSuccess) return;
    const ai = aiQuery.data;
    if (ai?.translatedTitle || ai?.translatedSummary) return;
    if (favoriteAiInFlight.has(id)) return;
    if (favoriteAiInFlight.size >= MAX_FAVORITE_AI_CONCURRENCY) return;
    favoriteAiInFlight.add(id);
    translateMutation.mutate(false, {
      onSettled: () => favoriteAiInFlight.delete(id),
    });
  }, [enabled, id, aiQuery.isSuccess, aiQuery.data, translateMutation]);

  return aiQuery.data;
}
