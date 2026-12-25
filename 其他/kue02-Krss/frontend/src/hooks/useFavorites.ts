import {
  useInfiniteQuery,
  useMutation,
  useQuery,
  useQueryClient,
} from "@tanstack/react-query";
import {
  getFavorite,
  getFavoriteContent,
  getFavoriteCount,
  getFavoriteStatus,
  getSiteCredential,
  addFavoritePublicAccount,
  deleteFavoritePublicAccount,
  deleteSiteCredentialAccount,
  listFavoritePublicAccounts,
  listFavorites,
  removeFavorite,
  saveSiteCredential,
  syncFavorites,
  updateFavoriteKind,
} from "@/api";
import { showToast } from "@/stores/toast-store";
import type {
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

/** 收藏列表（分页加载；source / kind / account 为空 = 全部）。 */
export function useFavorites(params: {
  source?: FavoriteSource | null;
  kind?: FavoriteKind | null;
  account?: string | null;
  query?: string;
}) {
  const source = params.source ?? null;
  const kind = params.kind ?? null;
  const account = params.account ?? null;
  const query = params.query?.trim() ?? "";
  return useInfiniteQuery({
    queryKey: ["favorites", "list", source ?? "all", kind ?? "all", account ?? "all", query],
    queryFn: ({ pageParam }) =>
      listFavorites({
        source,
        kind,
        account,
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
        showToast(`收藏已同步：新增 ${added} 条${removed > 0 ? `，移除 ${removed} 条` : ""}`);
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

/** 保存 / 清空站点 Cookie（B站 / 知乎 / X 共用，评论插件和播放器也会跟着生效）。 */
export function useSaveSiteCredential() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({
      site,
      cookie,
      label,
    }: {
      site: FavoriteSource;
      cookie: string;
      label?: string;
    }) => saveSiteCredential(site, cookie, label),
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
      void queryClient.invalidateQueries({ queryKey: ["favorites", "status"] });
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
    mutationFn: (payload: { source: FavoriteSource; input: string; label?: string }) =>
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
      void queryClient.invalidateQueries({ queryKey: ["favorites", "public-accounts"] });
      void queryClient.invalidateQueries({ queryKey: ["favorites", "status"] });
    },
  });
}
