import { create } from "zustand";
import type {
  FavoriteAccountInfo,
  FavoriteKind,
  FavoriteSource,
} from "@/types/favorites";

/**
 * 收藏视图的筛选状态。
 *
 * 收藏的第一栏在收藏模式下不再展示订阅源，而是展示「来源 + 内容形态」筛选；
 * 中栏列表按同一份条件请求 /api/favorites，所以状态放 store 里共享，而不是
 * 留在 FavoritesList 的局部 state 里。
 */
interface FavoriteFilterStore {
  source: FavoriteSource | null;
  /** 来源下的账号筛选（空 = 该来源全部账号）；切换来源时自动清空 */
  account: string | null;
  kind: FavoriteKind | null;
  /** 每个来源下的账号（含头像/名称/计数），来自收藏状态接口 */
  accountsBySource: Record<string, FavoriteAccountInfo[]>;
  /** 全局来源计数（后端返回的 counts，不受当前筛选影响） */
  counts: Record<string, number>;
  /** 全局内容形态计数（后端返回的 kindCounts，不受当前筛选影响） */
  kindCounts: Record<string, number>;
  total: number;
  loaded: boolean;
  setSource: (source: FavoriteSource | null) => void;
  setAccount: (account: string | null) => void;
  setAccountsBySource: (accounts: Record<string, FavoriteAccountInfo[]>) => void;
  setKind: (kind: FavoriteKind | null) => void;
  setCounts: (payload: {
    counts?: Record<string, number>;
    kindCounts?: Record<string, number>;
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

export const useFavoriteFilterStore = create<FavoriteFilterStore>((set) => ({
  source: null,
  account: null,
  kind: null,
  accountsBySource: {},
  counts: {},
  kindCounts: {},
  total: 0,
  loaded: false,
  // 切来源时清掉账号条件：避免带着 A 站账号去筛 B 站（结果必然为空）
  setSource: (source) => set({ source, account: null }),
  setAccount: (account) => set({ account }),
  setAccountsBySource: (accountsBySource) => set({ accountsBySource }),
  setKind: (kind) => set({ kind }),
  setCounts: ({ counts, kindCounts, total }) =>
    set((state) => {
      const nextCounts = counts ?? {};
      const nextKindCounts = kindCounts ?? {};
      if (
        state.loaded &&
        state.total === total &&
        sameCounts(state.counts, nextCounts) &&
        sameCounts(state.kindCounts, nextKindCounts)
      ) {
        return {};
      }
      return {
        counts: nextCounts,
        kindCounts: nextKindCounts,
        total,
        loaded: true,
      };
    }),
  clearFilters: () => set({ source: null, account: null, kind: null }),
}));