import type { Entry, EntryListResponse } from "@/types/api";

type EntryPage = Pick<EntryListResponse, "entries">;

export function countLoadedEntries(pages: readonly EntryPage[]): number {
  return pages.reduce((count, page) => count + page.entries.length, 0);
}

export interface ServerFilterFlags {
  unreadOnly?: boolean;
  starredOnly?: boolean;
}

/**
 * 下一页 offset：只累计「已加载且仍在服务端过滤结果集里」的唯一条目。
 *
 * unreadOnly / starredOnly 是服务端过滤（LIMIT/OFFSET 之前先筛 `read = 0` / `starred = 1`）。
 * 列表里的条目被标为已读或取消星标后，因为 deferred-removal 仍留在前端缓存里显示，
 * 但服务端结果集已不含它们；若仍按已加载总数当 offset，下一页会跳过同样数量的条目。
 */
export function countLoadedEntriesMatchingFilter(
  pages: readonly EntryPage[] | undefined,
  flags: ServerFilterFlags = {},
): number {
  const entries = flattenUniqueEntries(pages);
  if (!flags.unreadOnly && !flags.starredOnly) return entries.length;
  return entries.filter((entry) => {
    if (flags.unreadOnly && entry.read) return false;
    if (flags.starredOnly && !entry.starred) return false;
    return true;
  }).length;
}

export function flattenUniqueEntries(
  pages: readonly EntryPage[] | undefined,
): Entry[] {
  if (!pages || pages.length === 0) return [];

  const seen = new Set<string>();
  const entries: Entry[] = [];

  for (const page of pages) {
    for (const entry of page.entries) {
      if (seen.has(entry.id)) continue;
      seen.add(entry.id);
      entries.push(entry);
    }
  }

  return entries;
}
