import { create } from "zustand";
import type { EntryQualityItem } from "@/types/settings";

/**
 * 列表 / 正文的 AI 质量标签缓存（issue #12 阶段二）。
 *
 * 由 `useListQualityLabels` 批量拉取后写进来，卡片 / 正文只读这里，避免每项各发一次请求。
 * key 是 entryId（字符串），未打分的条目不会出现在 labels 里 —— 卡片据此「不显示任何东西」。
 */
interface QualityState {
  labels: Record<string, EntryQualityItem>;
  setLabels: (items: Record<string, EntryQualityItem>) => void;
}

export const useQualityStore = create<QualityState>((set) => ({
  labels: {},
  setLabels: (items) =>
    set((state) => ({ labels: { ...state.labels, ...items } })),
}));
