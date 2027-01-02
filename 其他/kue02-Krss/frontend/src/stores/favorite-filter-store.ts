import { create } from "zustand";
import type {
  FavoriteAccountInfo,
  FavoriteKind,
  FavoriteScopeProgress,
  FavoriteFolderCount,
  FavoriteSource,
} from "@/types/favorites";

/**
 * 收藏视图的筛选状态。
 *
 * 收藏的第一栏在收藏模式下不再展示订阅源，而是展示「来源 + 收藏夹 + 内容形态」筛选；
 * 中栏列表按同一份条件请求 /api/favorites，所以状态放 store 里共享，而不是
 * 留在 FavoritesList 的局部 state 里。
 */

/** 收藏夹筛选值：名称绑定来源，同名收藏夹在 B站 / 知乎互不影响。 */
export interface FavoriteFolderSelection {
  source: FavoriteSource;
  folder: string;
}

interface FavoriteFilterStore {
  source: FavoriteSource | null;
  /** 来源下的账号筛选（空 = 该来源全部账号）；切换来源时自动清空 */
  account: string | null;
  /** 收藏夹筛选（空 = 全部收藏夹）；选中收藏夹时来源自动对齐到所属站点 */
  folder: FavoriteFolderSelection | null;
  /** 最近一次由用户主动选中的收藏夹（`source:folder`）：列表自动续拉只消费一次，重挂载不重复拉取 */
  scopeAutoLoadKey: string | null;
  kind: FavoriteKind | null;
  /** 每个来源下的账号（含头像/名称/计数），来自收藏状态接口 */
  accountsBySource: Record<string, FavoriteAccountInfo[]>;
  /** 来源展示名（source 键 → 插件声明的来源名称），来自收藏状态接口 */
  sourceNames: Record<string, string>;
  /** 当前来源/账号范围内的收藏夹分组计数，来自列表接口 */
  folders: FavoriteFolderCount[];
  /** 当前来源/账号范围内的分页抓取进度，每个收藏夹/列表的已加载数、总数与是否还有更多 */
  scopes: FavoriteScopeProgress[];
  /** 全局来源计数（后端返回的 counts，不受当前筛选影响） */
  counts: Record<string, number>;
  /** 全局内容形态计数（后端返回的 kindCounts，不受当前筛选影响） */
  kindCounts: Record<string, number>;
  total: number;
  loaded: boolean;
  setSource: (source: FavoriteSource | null) => void;
  setAccount: (account: string | null) => void;
  setFolder: (folder: FavoriteFolderSelection | null) => void;
  consumeScopeAutoLoad: (key: string) => void;
  setAccountsBySource: (accounts: Record<string, FavoriteAccountInfo[]>) => void;
  setSourceNames: (names: Record<string, string>) => void;
  setKind: (kind: FavoriteKind | null) => void;
  setCounts: (payload: {
    counts?: Record<string, number>;
    kindCounts?: Record<string, number>;
    folders?: FavoriteFolderCount[];
    scopes?: FavoriteScopeProgress[];
    total: number;
  }) => void;
  clearFilters: () => void;
}

function sameCounts(
  a: Record<string, number>,
  b: Record<string, number> | undefined,
): boolean {
  if (!b) return Object.keys(a).length === 0;
  const keys = Object.keys(a);
  if (keys.length !== Object.keys(b).length) return false;
  return keys.every((key) => a[key] === b[key]);
}

function sameFolders(a: FavoriteFolderCount[], b: FavoriteFolderCount[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i += 1) {
    if (
      a[i]!.source !== b[i]!.source ||
      a[i]!.folder !== b[i]!.folder ||
      a[i]!.count !== b[i]!.count
    ) {
      return false;
    }
  }
  return true;
}

function sameScopes(
  a: FavoriteScopeProgress[],
  b: FavoriteScopeProgress[],
): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i += 1) {
    const left = a[i]!;
    const right = b[i]!;
    if (
      left.id !== right.id ||
      left.source !== right.source ||
      left.kind !== right.kind ||
      left.folder !== right.folder ||
      left.title !== right.title ||
      left.loaded !== right.loaded ||
      left.total !== right.total ||
      left.hasMore !== right.hasMore ||
      left.lastError !== right.lastError ||
      left.cooldownUntil !== right.cooldownUntil
    ) {
      return false;
    }
  }
  return true;
}

export const useFavoriteFilterStore = create<FavoriteFilterStore>((set) => ({
  source: null,
  account: null,
  folder: null,
  scopeAutoLoadKey: null,
  kind: null,
  accountsBySource: {},
  sourceNames: {},
  folders: [],
  scopes: [],
  counts: {},
  kindCounts: {},
  total: 0,
  loaded: false,
  // 切来源/账号时清掉收藏夹与账号条件：收藏夹名称绑定站点，避免带着 B站收藏夹去筛知乎。
  setSource: (source) =>
    set({ source, account: null, folder: null, scopeAutoLoadKey: null }),
  setAccount: (account) =>
    set({ account, folder: null, scopeAutoLoadKey: null }),
  setFolder: (folder) =>
    set((state) => {
      if (!folder) return { folder: null, scopeAutoLoadKey: null };
      const nextKey = `${folder.source}:${folder.folder}`;
      const currentKey = state.folder
        ? `${state.folder.source}:${state.folder.folder}`
        : null;
      const scopeAutoLoadKey =
        nextKey !== currentKey ? nextKey : state.scopeAutoLoadKey;
      if (state.source === folder.source && state.account === null) {
        return { folder, scopeAutoLoadKey };
      }
      return {
        folder,
        source: folder.source,
        account: state.source === folder.source ? state.account : null,
        scopeAutoLoadKey,
      };
    }),
  consumeScopeAutoLoad: (key) =>
    set((state) =>
      state.scopeAutoLoadKey === key ? { scopeAutoLoadKey: null } : {},
    ),
  setAccountsBySource: (accountsBySource) => set({ accountsBySource }),
  setSourceNames: (sourceNames) => set({ sourceNames }),
  setKind: (kind) => set({ kind }),
  setCounts: ({ counts, kindCounts, folders, scopes, total }) =>
    set((state) => {
      const nextCounts = counts ?? {};
      const nextKindCounts = kindCounts ?? {};
      const nextFolders = folders ?? [];
      const nextScopes = scopes ?? [];
      if (
        state.loaded &&
        state.total === total &&
        sameCounts(state.counts, nextCounts) &&
        sameCounts(state.kindCounts, nextKindCounts) &&
        sameFolders(state.folders, nextFolders) &&
        sameScopes(state.scopes, nextScopes)
      ) {
        return {};
      }
      return {
        counts: nextCounts,
        kindCounts: nextKindCounts,
        folders: nextFolders,
        scopes: nextScopes,
        total,
        loaded: true,
      };
    }),
  clearFilters: () =>
    set({
      source: null,
      account: null,
      folder: null,
      scopeAutoLoadKey: null,
      kind: null,
    }),
}));