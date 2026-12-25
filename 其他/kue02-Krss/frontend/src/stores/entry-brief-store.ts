import { create } from "zustand";

/**
 * 条目页「一句话摘要」的前端缓存（设计稿：docs/dev/design-条目一句话摘要-v1.md）。
 *
 * - `items`：服务端已就绪 / 已判定失败的一句话（失败只用于「本次会话别再重试」并隐藏）；
 * - `pending`：客户端已发起、正在等结果的条目（卡片先占一行同高骨架，避免高度二次跳动）；
 * - `featureEnabled`：列表钩子按当前 AI 设置写入，卡片与右键菜单据此决定显隐。
 */
export type EntryBriefStatus = "translating" | "ready" | "failed";

export interface EntryBriefItem {
  brief: string;
  status: EntryBriefStatus;
  error?: string;
  provider?: string;
  model?: string;
}

export interface EntryBriefBatchPayload {
  brief?: string;
  status?: string;
  error?: string;
  provider?: string;
  model?: string;
}

interface EntryBriefState {
  language: string;
  featureEnabled: boolean;
  items: Record<string, EntryBriefItem>;
  pending: Record<string, true>;
  setFeatureEnabled: (enabled: boolean) => void;
  /** 同一语言才保留已有条目；切语言清空（旧的译文语言不该继续显示）。 */
  resetForLanguage: (language: string) => void;
  markPending: (entryIds: string[]) => void;
  clearPending: (entryIds: string[]) => void;
  applyBatch: (
    language: string,
    briefs: Record<string, EntryBriefBatchPayload>,
  ) => void;
  clearItem: (entryId: string) => void;
}

export const useEntryBriefStore = create<EntryBriefState>((set) => ({
  language: "",
  featureEnabled: false,
  items: {},
  pending: {},

  setFeatureEnabled: (enabled) => set({ featureEnabled: enabled }),

  resetForLanguage: (language) =>
    set((state) =>
      state.language === language
        ? state
        : { language, items: {}, pending: {} },
    ),

  markPending: (entryIds) =>
    set((state) => {
      if (entryIds.length === 0) return state;
      const pending = { ...state.pending };
      for (const id of entryIds) pending[id] = true;
      return { pending };
    }),

  clearPending: (entryIds) =>
    set((state) => {
      if (entryIds.length === 0) return state;
      let changed = false;
      const pending = { ...state.pending };
      for (const id of entryIds) {
        if (pending[id]) {
          delete pending[id];
          changed = true;
        }
      }
      return changed ? { pending } : state;
    }),

  applyBatch: (language, briefs) =>
    set((state) => {
      const languageChanged = state.language !== "" && state.language !== language;
      const items = languageChanged ? {} : { ...state.items };
      const pending = languageChanged ? {} : { ...state.pending };
      for (const [entryId, raw] of Object.entries(briefs)) {
        if (raw.status === "ready" && raw.brief?.trim()) {
          items[entryId] = {
            brief: raw.brief.trim(),
            status: "ready",
            provider: raw.provider,
            model: raw.model,
          };
          delete pending[entryId];
        } else if (raw.status === "failed") {
          items[entryId] = {
            brief: "",
            status: "failed",
            error: raw.error,
            provider: raw.provider,
            model: raw.model,
          };
          delete pending[entryId];
        }
      }
      return { language: language || state.language, items, pending };
    }),

  clearItem: (entryId) =>
    set((state) => {
      if (!(entryId in state.items)) return state;
      const items = { ...state.items };
      delete items[entryId];
      return { items };
    }),
}));
