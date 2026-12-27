import type { SelectionType } from "@/hooks/useSelection";
import type { ListViewType } from "@/types/api";

/**
 * 列表滚动位置按「当前列表口径」分桶：订阅 / 文件夹 / 全部 / 收藏，
 * 星标是叠加在当前列表上的筛选态，也要进 key，避免退出星标后滚回普通列表时
 * 误用了星标列表的滚动位置。
 */
export function selectionScrollKey(
  selection: SelectionType,
  contentType: ListViewType,
): string {
  let base: string;
  switch (selection.type) {
    case "feed":
      base = `feed:${selection.feedId}:${contentType}`;
      break;
    case "folder":
      base = `folder:${selection.folderId}:${contentType}`;
      break;
    case "favorites":
      return "favorites";
    default:
      base = `all:${contentType}`;
  }
  if (selection.starred) {
    base += selection.starredAll ? ":starred-all" : ":starred";
  }
  return base;
}

// Module-level caches for EntryList scroll position restoration.
// Survive unmount/remount (e.g., switching to/from picture mode).
export const entryListScrollPositions = new Map<string, number>();
