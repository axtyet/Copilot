import { beforeEach, describe, expect, it } from "vitest";
import type { Entry } from "@/types/api";
import type { FilterPreviewResult, FilterWritePayload } from "@/types/filters";
import {
  useFilterEditorStore,
  type FilterEditorResumeSource,
} from "@/stores/filter-editor-store";
import {
  ENTRY_SELECTION_LIMIT,
  useFilterEntrySelectionStore,
} from "@/stores/filter-entry-selection-store";

function entry(id: string, title = `条目 ${id}`): Entry {
  return {
    id,
    feedId: "feed-1",
    title,
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-12-23T00:00:00Z",
    updatedAt: "2026-12-23T00:00:00Z",
  };
}

function draft(overrides: Partial<FilterWritePayload> = {}): FilterWritePayload {
  return {
    name: "选条目预览规则",
    scopeType: "all",
    scopeIds: [],
    conditions: [],
    actions: { mute: true },
    ...overrides,
  };
}

const previewResult = {
  scanned: 200,
  matchedCount: 2,
  muteCount: 2,
  markReadCount: 0,
  starCount: 0,
  matched: [],
} as FilterPreviewResult;

function source(
  overrides: Partial<FilterEditorResumeSource> = {},
): FilterEditorResumeSource {
  const base = draft({ name: "原规则" });
  const latest = draft({ name: "改过未保存的名字" });
  return {
    editingId: "filter-1",
    kind: "rule" as const,
    draftNotes: null,
    draftWarnings: [],
    draft: latest,
    baseDraft: base,
    previewResult,
    selectedEntries: [entry("1"), entry("2")],
    ...overrides,
  };
}

const enter = (value: FilterEditorResumeSource) =>
  useFilterEntrySelectionStore.getState().enterSelection(value);

describe("filter-entry-selection-store 页面内选条目模式", () => {
  beforeEach(() => {
    useFilterEntrySelectionStore.setState({
      active: false,
      source: null,
      selected: new Map(),
    });
    useFilterEditorStore.getState().close();
  });

  it("进入时预填已选条目，退出时清空临时选中", () => {
    enter(source());
    expect(useFilterEntrySelectionStore.getState().active).toBe(true);
    expect(
      Array.from(useFilterEntrySelectionStore.getState().selected.keys()),
    ).toEqual(["1", "2"]);

    useFilterEntrySelectionStore.getState().cancelSelection();
    expect(useFilterEntrySelectionStore.getState().active).toBe(false);
    expect(useFilterEntrySelectionStore.getState().selected.size).toBe(0);
  });

  it("跨视图累积勾选、再点取消；选满 50 条后第 51 条返回 limit", () => {
    enter(source({ selectedEntries: [] }));
    const store = useFilterEntrySelectionStore.getState();

    expect(store.toggleEntry(entry("a"))).toBe("selected");
    expect(store.toggleEntry(entry("b"))).toBe("selected");
    expect(useFilterEntrySelectionStore.getState().selected.size).toBe(2);
    expect(store.toggleEntry(entry("a"))).toBe("unselected");
    expect(useFilterEntrySelectionStore.getState().selected.size).toBe(1);

    for (let i = 0; i < ENTRY_SELECTION_LIMIT - 1; i += 1) {
      expect(store.toggleEntry(entry(`fill-${i}`))).toBe("selected");
    }
    expect(useFilterEntrySelectionStore.getState().selected.size).toBe(
      ENTRY_SELECTION_LIMIT,
    );
    expect(store.toggleEntry(entry("overflow"))).toBe("limit");
    expect(useFilterEntrySelectionStore.getState().selected.has("overflow")).toBe(
      false,
    );
    // 已选中的条目仍可取消
    expect(store.toggleEntry(entry("b"))).toBe("unselected");
  });

  it("用所选预览：退出模式并带最新草稿、所选条目回到编辑器自动预览（保留未保存脏基准）", () => {
    const src = source({ selectedEntries: [] });
    enter(src);
    const store = useFilterEntrySelectionStore.getState();
    store.toggleEntry(entry("9", "寒潮预警"));

    store.confirmSelection();

    expect(useFilterEntrySelectionStore.getState().active).toBe(false);
    expect(useFilterEntrySelectionStore.getState().selected.size).toBe(0);

    const editor = useFilterEditorStore.getState();
    expect(editor.open).toBe(true);
    expect(editor.editingId).toBe("filter-1");
    expect(editor.draft?.name).toBe("改过未保存的名字");
    expect(editor.resume?.mode).toBe("preview");
    expect(editor.resume?.entries.map((item) => item.id)).toEqual(["9"]);
    expect(editor.resume?.baseDraft.name).toBe("原规则");
    expect(editor.resume?.selectedEntries.map((item) => item.id)).toEqual(["9"]);
    expect(editor.resume?.previewResult).toBeNull();
  });

  it("取消：清空临时选中并回编辑器恢复进入前的预览结果与已选条目", () => {
    enter(source());
    useFilterEntrySelectionStore.getState().toggleEntry(entry("3"));
    useFilterEntrySelectionStore.getState().cancelSelection();

    const editor = useFilterEditorStore.getState();
    expect(editor.open).toBe(true);
    expect(editor.resume?.mode).toBe("cancel");
    expect(editor.resume?.previewResult).toEqual(previewResult);
    expect(editor.resume?.selectedEntries.map((item) => item.id)).toEqual([
      "1",
      "2",
    ]);
    expect(editor.resume?.baseDraft.name).toBe("原规则");
  });

  it("没选任何条目点「用所选预览」等价于取消，不触发空预览", () => {
    enter(source({ selectedEntries: [] }));
    useFilterEntrySelectionStore.getState().confirmSelection();

    expect(useFilterEntrySelectionStore.getState().active).toBe(false);
    const editor = useFilterEditorStore.getState();
    expect(editor.open).toBe(true);
    expect(editor.resume?.mode).toBe("cancel");
  });
});