import type { Entry } from "@/types/api";
import type { QueryClient } from "@tanstack/react-query";

/**
 * 20-3 / 22-3：**「先别消失」的那些已读条目要在列表刷新后继续留着**。
 *
 * 20-3 做的是「标成已读后不立刻摘掉，等离开这个列表（`resetKey` 变）再摘」
 * （`useScrollMarkRead` 的 `deferRemoval`）—— 那部分只挡住了「摘除」这一条路。
 * 但列表内容来自 react-query 的 `["entries"]` 查询，**任何一次重拉都会把已读条目换掉**：
 * 自动刷新跑完（`useRefreshStatus` 变更 `lastRefreshedAt` → `invalidateQueries(["entries"])`）、
 * 手动点刷新、窗口重新聚焦（默认 `refetchOnWindowFocus`）、>30s 陈旧后的重挂载……
 * 重拉回来的「只看未读」分页里没有这些条目，它们就整批从 DOM 里消失、列表往上顶 ——
 * 用户看到的就是「这个功能失效了」。真机量：未读列表滚 6400px（100 条，0 条当场消失），
 * 触发一次刷新后重拉 → **100 条里消失 46 条**、scrollHeight 13613 → 13431。
 *
 * 办法：标已读、并且要「先别摘」的那一刻，把条目对象和它当时的**下标**记在这里；
 * 渲染前把「服务端这次没返回、但我们记着」的条目按下标插回去 ——
 * 只要没离开这个列表，看到的顺序和之前一模一样。离开列表时（`resetKey` 变）
 * 由 `useScrollMarkRead` 清空这里并真正从缓存里摘掉，这就是用户要的语义。
 *
 * 为什么放模块级：`useScrollMarkRead` 知道「哪些 id 推迟摘除」，`EntryList` 才知道
 * 「渲染哪些条目」，两边隔着一个 hook 边界。这里同 `scroll-key.ts` 的
 * `entryListScrollPositions` 一样用模块级存储 —— 同一时刻只有一个条目列表在用，
 * 离开列表时清空，不需要按 key 分桶。
 */
interface DeferredEntry {
  entry: Entry;
  /** 记录时它在渲染列表里的下标（重拉丢条目后按下标插回原位） */
  index: number;
}

const deferredEntries = new Map<string, DeferredEntry>();
const listeners = new Set<() => void>();
let version = 0;

function emit(): void {
  version += 1;
  for (const listener of listeners) listener();
}

/** 记下「这条已读但先别摘」：`entry` 传已读态的那份（列表上要显示成已读） */
export function deferEntryRemoval(
  id: string,
  entry: Entry,
  index: number,
): void {
  deferredEntries.set(id, { entry, index });
  emit();
}

/**
 * 更新一条已记下「先别摘」的条目的字段（如已读/星标）。
 *
 * 场景：条目先被手动标已读 → 记进 deferred；随后又被加星，
 * 若只 refetch 列表，`mergeDeferredRemovals` 会拿旧的快照插回，
 * 星标态就丢了。这里原地 patch 快照再 emit，保证列表看到的是最新态。
 * 该 id 没被记下时什么都不做。
 */
export function patchDeferredEntry(id: string, patch: Partial<Entry>): void {
  const current = deferredEntries.get(id);
  if (!current) return;
  deferredEntries.set(id, { ...current, entry: { ...current.entry, ...patch } });
  emit();
}

/** 离开这个列表时清空（配合把 id 从缓存里摘掉） */
export function clearDeferredRemovals(): void {
  if (deferredEntries.size === 0) return;
  deferredEntries.clear();
  emit();
}

export function hasDeferredRemovals(): boolean {
  return deferredEntries.size > 0;
}

/** 已记下的 id（测试与调试用） */
export function deferredRemovalIds(): string[] {
  return [...deferredEntries.keys()];
}

/**
 * 24-1：点开条目看的那条「已读但先别摘」也走这里。
 *
 * 调用方是 `EntryContent` 的卸载清理：它只知道「哪些 id 被标成已读」，
 * 条目本体与下标从 `["entries"]` 缓存里现找（只看 `unreadOnly` 的查询——
 * 只有那些查询会把已读条目换掉）。找不到（重拉已经换掉）或此刻是未读
 * （用户又手动切了回来）就跳过，本来就不用留。
 */
export function deferUnreadRemovals(
  queryClient: QueryClient,
  ids: Set<string>,
): void {
  if (ids.size === 0) return;
  const queries = queryClient.getQueriesData<{
    pages: { entries: Entry[] }[];
  }>({
    queryKey: ["entries"],
  });

  for (const [queryKey, data] of queries) {
    const params = queryKey[1] as { unreadOnly?: boolean } | undefined;
    if (!params?.unreadOnly || !data) continue;
    const rawEntries = data.pages.flatMap((page) => page.entries ?? []);
    // 下标要按「合并 deferred 后的展示顺序」算：前一个已读条目已被重拉移除时，
    // 它在 raw cache 里不存在，直接用 raw 下标会让后续条目的插回位置整体前移、顺序错位。
    const displayEntries = mergeDeferredRemovals(rawEntries);
    const displayIndex = new Map(
      displayEntries.map((entry, index) => [entry.id, index]),
    );
    for (const entry of rawEntries) {
      if (!ids.has(entry.id)) continue;
      const single = queryClient.getQueryData<Entry>(["entry", entry.id]);
      const read = single ? single.read : entry.read;
      // 已读态那份记下来，列表上要显示成已读
      if (read) {
        deferEntryRemoval(
          entry.id,
          { ...(single ?? entry), read: true },
          displayIndex.get(entry.id) ?? 0,
        );
      }
    }
  }
}

/**
 * 把「这次查询没返回、但记着要留着」的条目按下标插回列表。
 * 没有任何缺失时**原样返回**（保持引用不变，免得白触发一轮渲染）。
 */
export function mergeDeferredRemovals(entries: Entry[]): Entry[] {
  if (deferredEntries.size === 0) return entries;

  const present = new Set(entries.map((entry) => entry.id));
  const missing: DeferredEntry[] = [];
  for (const [id, item] of deferredEntries) {
    if (!present.has(id)) missing.push(item);
  }
  if (missing.length === 0) return entries;

  missing.sort((a, b) => a.index - b.index);
  const merged = entries.slice();
  for (const item of missing) {
    const at = Math.min(Math.max(item.index, 0), merged.length);
    merged.splice(at, 0, item.entry);
  }
  return merged;
}

export function subscribeDeferredRemovals(listener: () => void): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

export function getDeferredRemovalsVersion(): number {
  return version;
}

/** 测试用：清掉模块级状态 */
export function resetDeferredRemovals(): void {
  deferredEntries.clear();
  listeners.clear();
  version = 0;
}


/**
 * 「取消星标」后先别让条目从「仅星标」列表里消失（需求：涉及已读/星标的动作都不当场消失）。
 *
 * 与已读不同，星标只影响 `starredOnly` 查询的归属。把被取消星标的条目按下标记下来，
 * 列表重拉丢了再 `mergeDeferredRemovals` 插回；离开列表时由
 * `removeUnstarredFromStarredList` 真正摘掉。
 */
export function deferStarredRemovals(
  queryClient: QueryClient,
  ids: Set<string>,
): void {
  if (ids.size === 0) return;
  const queries = queryClient.getQueriesData<{
    pages: { entries: Entry[] }[];
  }>({
    queryKey: ["entries"],
  });

  for (const [queryKey, data] of queries) {
    const params = queryKey[1] as { starredOnly?: boolean } | undefined;
    if (!params?.starredOnly || !data) continue;
    let index = 0;
    for (const page of data.pages) {
      for (const entry of page.entries) {
        if (ids.has(entry.id)) {
          const single = queryClient.getQueryData<Entry>(["entry", entry.id]);
          const starred = single ? single.starred : entry.starred;
          // 记下「已取消星标」的那份：列表上要显示成未星标，但先留在原位。
          if (!starred) {
            deferEntryRemoval(entry.id, { ...(single ?? entry), starred: false }, index);
          }
        }
        index += 1;
      }
    }
  }
}

/** 离开列表时：把「仅星标」缓存里所有 starred=false 的条目摘掉（与已读的兜底清理对称）。 */
export function removeUnstarredFromStarredList(queryClient: QueryClient): void {
  const queries = queryClient.getQueriesData<{
    pages: { entries: Entry[]; hasMore?: boolean }[];
  }>({
    queryKey: ["entries"],
  });

  for (const [queryKey, data] of queries) {
    const params = queryKey[1] as { starredOnly?: boolean } | undefined;
    if (!params?.starredOnly || !data) continue;

    let changed = false;
    const pages = data.pages.map((page) => {
      const kept = page.entries.filter((entry) => entry.starred);
      if (kept.length === page.entries.length) return page;
      changed = true;
      return { ...page, entries: kept };
    });
    if (changed) queryClient.setQueryData(queryKey, { ...data, pages });
  }
}
