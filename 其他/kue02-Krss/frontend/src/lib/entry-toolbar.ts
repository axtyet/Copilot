/**
 * 正文工具栏（第三栏阅读器右上角那排按钮）的**自定义配置**。
 *
 * 用户可以：
 *   1. 拖动调整顺序（framer-motion Reorder）
 *   2. 逐项决定去向：显示在工具栏 / 收进「更多」（三点菜单） / 永久隐藏（连更多都不进）
 *
 * 存进 UI 设置（`entryToolbar`，见 `hooks/useUISettings.ts`），形状是
 * `{ id, placement }[]`（只保留用户能认得的八项，顺序即渲染顺序，
 * 工具栏与「更多」各自保持这个相对顺序）。
 *
 * 读：`EntryContentHeader` 用 `normalizeEntryToolbar` 把存储值归一后再按顺序渲染。
 * 写：`components/entry-content/EntryToolbarCustomizer` 用它生成新值再 `setUISetting`。
 */

/** 可自定义的工具栏项（与现有渲染顺序默认一致）。 */
export type EntryToolbarItemId =
  | "star"
  | "read"
  | "summary"
  | "quality"
  | "similar"
  | "translate"
  | "speak"
  | "originalsite"
  | "readable"
  | "openexternal"
  | "share"
  | "appearance";

/**
 * 每个按钮的去向：
 *   - toolbar：直接显示在正文顶部工具栏；
 *   - more：收进「更多」（三点）菜单，为以后插件/新按钮腾位置；
 *   - hidden：永久隐藏，连「更多」也不出现。
 */
export type EntryToolbarPlacement = "toolbar" | "more" | "hidden";

export interface EntryToolbarItem {
  id: EntryToolbarItemId;
  placement: EntryToolbarPlacement;
}

/**
 * 默认顺序 = 现有按钮的渲染顺序。
 * 「正文外观」与「朗读」默认收进「更多」（与既有交互一致：默认不占工具栏图标位）。
 */
export const ENTRY_TOOLBAR_ITEM_IDS: readonly EntryToolbarItemId[] = [
  "star",
  "read",
  "summary",
  "quality",
  "similar",
  "translate",
  "speak",
  "originalsite",
  "readable",
  "openexternal",
  "share",
  "appearance",
] as const;

/**
 * 每一项的**默认去向**：只有「正文外观」与「朗读」默认进「更多」，其余默认都在工具栏。
 * 新增条目如果默认不该占工具栏，就在这里登记，别改默认值语义。
 */
const DEFAULT_PLACEMENTS: Record<EntryToolbarItemId, EntryToolbarPlacement> = {
  star: "toolbar",
  read: "toolbar",
  summary: "toolbar",
  quality: "toolbar",
  similar: "toolbar",
  translate: "toolbar",
  speak: "more",
  originalsite: "toolbar",
  readable: "toolbar",
  openexternal: "toolbar",
  share: "toolbar",
  appearance: "more",
};

const KNOWN_IDS = new Set<string>(ENTRY_TOOLBAR_ITEM_IDS);

/** 合法的去向值，用于归一脏数据。 */
const PLACEMENTS = new Set<EntryToolbarPlacement>([
  "toolbar",
  "more",
  "hidden",
]);

export function isEntryToolbarItemId(value: unknown): value is EntryToolbarItemId {
  return typeof value === "string" && KNOWN_IDS.has(value);
}

export function isEntryToolbarPlacement(
  value: unknown,
): value is EntryToolbarPlacement {
  return (
    typeof value === "string" &&
    PLACEMENTS.has(value as EntryToolbarPlacement)
  );
}

export function defaultEntryToolbar(): EntryToolbarItem[] {
  return ENTRY_TOOLBAR_ITEM_IDS.map((id) => ({
    id,
    placement: DEFAULT_PLACEMENTS[id],
  }));
}

/** 默认值（每次新建数组，避免被外部改动污染模块级常量）。 */
export const DEFAULT_ENTRY_TOOLBAR: EntryToolbarItem[] = defaultEntryToolbar();

/** 把一条存储项归一成 placement：兼容早期的 `{ hidden: true }` 老数据。 */
function normalizePlacement(item: unknown): EntryToolbarPlacement {
  if (!item || typeof item !== "object") return "toolbar";
  const raw = (item as { placement?: unknown }).placement;
  if (isEntryToolbarPlacement(raw)) return raw;
  // 老版本只有 hidden 布尔：true → 永久隐藏，false → 显示在工具栏。
  return (item as { hidden?: unknown }).hidden === true ? "hidden" : "toolbar";
}

/**
 * 把存储值归一成「完整、去重、按已知项补齐」的配置：
 *   - 未知 id（升级回退等残留）直接丢弃（配置里无法渲染）；
 *   - 重复 id 只保留第一次出现；
 *   - 存储里缺失的默认项**按默认顺序插回相邻同类项之间**（新增项不会因为老数据而消失；
 *     例如老用户升级后 `similar` 插到 `quality` 与 `translate` 之间，而不是落到末尾）；
 *   - placement 只认三档合法值，非法一律回落到 toolbar。
 */
export function normalizeEntryToolbar(value: unknown): EntryToolbarItem[] {
  const raw = Array.isArray(value) ? value : [];
  const seen = new Set<EntryToolbarItemId>();
  const result: EntryToolbarItem[] = [];

  for (const item of raw) {
    if (!item || typeof item !== "object") continue;
    const id = (item as { id?: unknown }).id;
    if (!isEntryToolbarItemId(id) || seen.has(id)) continue;
    seen.add(id);
    result.push({ id, placement: normalizePlacement(item) });
  }

  // 存储里没出现过的默认项 → 按 ENTRY_TOOLBAR_ITEM_IDS 顺序插到最近的已知前序项之后
  // （没有前序项时插到最近的已知后序项之前；都没有才追加到末尾）。
  // 这样老配置里没有 `similar` 时会补在 `quality` 与 `translate` 之间，不改变用户已有顺序。
  const canonical = ENTRY_TOOLBAR_ITEM_IDS;
  for (let ci = 0; ci < canonical.length; ci += 1) {
    const id = canonical[ci]!;
    if (seen.has(id)) continue;
    let insertAt = -1;
    for (let prev = ci - 1; prev >= 0; prev -= 1) {
      const anchorIndex = result.findIndex((item) => item.id === canonical[prev]!);
      if (anchorIndex >= 0) {
        insertAt = anchorIndex + 1;
        break;
      }
    }
    if (insertAt < 0) {
      for (let next = ci + 1; next < canonical.length; next += 1) {
        const anchorIndex = result.findIndex((item) => item.id === canonical[next]!);
        if (anchorIndex >= 0) {
          insertAt = anchorIndex;
          break;
        }
      }
    }
    if (insertAt < 0) insertAt = result.length;
    result.splice(insertAt, 0, { id, placement: DEFAULT_PLACEMENTS[id] });
    seen.add(id);
  }

  return result;
}


/** 按去向分组，保持每组内部的配置顺序（渲染三行自定义面板用）。 */
export function groupEntryToolbar(
  items: EntryToolbarItem[],
): Record<EntryToolbarPlacement, EntryToolbarItem[]> {
  const groups: Record<EntryToolbarPlacement, EntryToolbarItem[]> = {
    toolbar: [],
    more: [],
    hidden: [],
  };
  for (const item of items) {
    groups[item.placement].push(item);
  }
  return groups;
}

/**
 * 把某一项移动到目标去向的第 `targetIndex` 个位置（索引是**移除该项后**该去向内的插入位）。
 * 同去向内即拖拽排序；跨去向即改 placement 并插入到目标行；目标位置为空则落到该行末尾。
 * 每次返回 normalizeEntryToolbar 归一后的完整数组，不会丢项或重复。
 */
export function moveEntryToolbarItem(
  items: EntryToolbarItem[],
  id: EntryToolbarItemId,
  placement: EntryToolbarPlacement,
  targetIndex: number,
): EntryToolbarItem[] {
  const normalized = normalizeEntryToolbar(items);
  const moving = normalized.find((item) => item.id === id);
  if (!moving) return normalized;
  const without = normalized.filter((item) => item.id !== id);
  const targetItems = without.filter((item) => item.placement === placement);
  const index = Math.max(0, Math.min(Math.trunc(targetIndex), targetItems.length));
  const moved: EntryToolbarItem = { ...moving, placement };
  const anchor = targetItems[index];
  if (anchor) {
    const at = without.indexOf(anchor);
    return normalizeEntryToolbar([
      ...without.slice(0, at),
      moved,
      ...without.slice(at),
    ]);
  }
  const last = targetItems[targetItems.length - 1];
  if (last) {
    const at = without.indexOf(last) + 1;
    return normalizeEntryToolbar([
      ...without.slice(0, at),
      moved,
      ...without.slice(at),
    ]);
  }
  return normalizeEntryToolbar([...without, moved]);
}
