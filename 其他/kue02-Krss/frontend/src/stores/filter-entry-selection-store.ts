import { create } from "zustand";
import type { Entry } from "@/types/api";
import {
  useFilterEditorStore,
  type FilterEditorResumeSource,
} from "@/stores/filter-editor-store";

/** 手动预览最多选 50 条（与后端 previewSelectedMaxEntries 同口径） */
export const ENTRY_SELECTION_LIMIT = 50;

export type ToggleEntryResult = "selected" | "unselected" | "limit";

interface FilterEntrySelectionStore {
  /** 是否处于「页面内选择条目」模式 */
  active: boolean;
  /** 进入选择模式时保存的来源编辑器上下文（取消 / 完成后回到编辑器用） */
  source: FilterEditorResumeSource | null;
  /** 跨视图 / 文件夹 / 订阅 / 搜索累积的已选条目；Map 保序，每次修改新建 Map 触发订阅 */
  selected: ReadonlyMap<string, Entry>;
  /** 从预览页进入选择模式：记住来源草稿，预填之前已经手动选过的条目 */
  enterSelection: (source: FilterEditorResumeSource) => void;
  /** 勾选 / 取消一条；选满 50 条再勾新条目返回 "limit"（由 UI 提示上限） */
  toggleEntry: (entry: Entry) => ToggleEntryResult;
  /** 清空当前临时勾选（不退出选择模式） */
  clearSelected: () => void;
  /** 「用所选预览」：退出选择模式并把所选条目交回编辑器跑预览 */
  confirmSelection: () => void;
  /** 取消 / Esc：退出选择模式，清空临时勾选，回到编辑器（恢复进入前状态） */
  cancelSelection: () => void;
}

export const useFilterEntrySelectionStore = create<FilterEntrySelectionStore>(
  (set, get) => ({
    active: false,
    source: null,
    selected: new Map<string, Entry>(),

    enterSelection: (source) => {
      // 预填之前已经手动选过的条目（若超过 50 条只保留前 50 条，与后端上限一致）
      const initial = new Map<string, Entry>();
      for (const entry of source.selectedEntries.slice(0, ENTRY_SELECTION_LIMIT)) {
        if (!initial.has(entry.id)) initial.set(entry.id, entry);
      }
      set({ active: true, source, selected: initial });
    },

    toggleEntry: (entry) => {
      const current = get().selected;
      if (current.has(entry.id)) {
        const next = new Map(current);
        next.delete(entry.id);
        set({ selected: next });
        return "unselected";
      }
      if (current.size >= ENTRY_SELECTION_LIMIT) return "limit";
      const next = new Map(current);
      next.set(entry.id, entry);
      set({ selected: next });
      return "selected";
    },

    clearSelected: () => set({ selected: new Map<string, Entry>() }),

    confirmSelection: () => {
      const { source, selected } = get();
      const entries = Array.from(selected.values());
      set({
        active: false,
        source: null,
        selected: new Map<string, Entry>(),
      });
      if (source) {
        // 空选时不能跑手动预览：等价于取消，回编辑器恢复原状态
        useFilterEditorStore
          .getState()
          .openFromSelection(source, entries.length > 0 ? "preview" : "cancel", entries);
      }
    },

    cancelSelection: () => {
      const { source } = get();
      set({
        active: false,
        source: null,
        selected: new Map<string, Entry>(),
      });
      if (source) {
        useFilterEditorStore
          .getState()
          .openFromSelection(source, "cancel", []);
      }
    },
  }),
);