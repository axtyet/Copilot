import { useSyncExternalStore } from "react";

/** 已消费的一次性徽标：feedId → badgeKey → 当时的状态 token（changedAt|revision） */
type ConsumedStore = Record<string, Record<string, string>>;

const STORAGE_KEY = "krss.feedBadgeConsumed.v1";
/** 最多保留多少条订阅的消费记录；超过时丢弃最早的记录，避免删掉的订阅无限累积。 */
export const MAX_CONSUMED_FEEDS = 200;

function normalizeStore(raw: unknown): ConsumedStore {
  if (!raw || typeof raw !== "object") return {};
  const out: ConsumedStore = {};
  for (const [feedId, badges] of Object.entries(raw as Record<string, unknown>)) {
    if (!feedId || !badges || typeof badges !== "object") continue;
    const clean: Record<string, string> = {};
    for (const [key, token] of Object.entries(badges as Record<string, unknown>)) {
      if (key && typeof token === "string" && token) clean[key] = token;
    }
    if (Object.keys(clean).length > 0) out[feedId] = clean;
  }
  return out;
}

function readStore(): ConsumedStore {
  if (typeof window === "undefined") return {};
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (!raw) return {};
    return normalizeStore(JSON.parse(raw));
  } catch {
    return {};
  }
}

function writeStore(store: ConsumedStore) {
  if (typeof window === "undefined") return;
  try {
    if (Object.keys(store).length === 0) window.localStorage.removeItem(STORAGE_KEY);
    else window.localStorage.setItem(STORAGE_KEY, JSON.stringify(store));
  } catch {
    // 隐私模式 / 配额满时忽略：消费状态在本次页面会话内仍生效
  }
}

let snapshot: ConsumedStore = readStore();
const listeners = new Set<() => void>();

function emit(next: ConsumedStore) {
  snapshot = next;
  listeners.forEach((listener) => listener());
}

/** 跨标签页同步：其他标签页写入消费记录时更新本页快照并通知订阅者。 */
function handleStorageEvent(event: StorageEvent) {
  if (event.key !== null && event.key !== STORAGE_KEY) return;
  let next: ConsumedStore;
  if (event.key === null || event.newValue == null) {
    next = readStore();
  } else {
    try {
      next = normalizeStore(JSON.parse(event.newValue));
    } catch {
      next = {};
    }
  }
  if (JSON.stringify(next) === JSON.stringify(snapshot)) return;
  emit(next);
}

if (typeof window !== "undefined") {
  window.addEventListener("storage", handleStorageEvent);
}

export function subscribeFeedBadgeConsumed(listener: () => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

export function getFeedBadgeConsumedSnapshot(): ConsumedStore {
  return snapshot;
}

/** 当前快照（不用 hook 的地方用） */
export function useFeedBadgeConsumed(): ConsumedStore {
  return useSyncExternalStore(
    subscribeFeedBadgeConsumed,
    getFeedBadgeConsumedSnapshot,
    getFeedBadgeConsumedSnapshot,
  );
}

/**
 * 某条订阅的消费记录快照：按 feedId 取引用，其他订阅写入时保持同一引用，
 * 避免同页所有角标实例跟着重渲染（useSyncExternalStore 用 Object.is 比较快照）。
 */
export function getFeedBadgeConsumedForFeed(
  feedId: string | undefined,
): Record<string, string> | undefined {
  if (!feedId) return undefined;
  return snapshot[feedId];
}

export function useFeedBadgeConsumedForFeed(
  feedId: string | undefined,
): Record<string, string> | undefined {
  return useSyncExternalStore(
    subscribeFeedBadgeConsumed,
    () => getFeedBadgeConsumedForFeed(feedId),
    () => getFeedBadgeConsumedForFeed(feedId),
  );
}

/**
 * 把若干个一次性徽标记为已消费（token 必须等于当时的 changedAt|revision，状态一变自然失效）。
 * 返回是否真的写入了新状态（没有变化时不触发订阅者重渲染）。
 */
export function consumeFeedBadges(
  feedId: string | undefined,
  entries: ReadonlyArray<{ key: string; token: string }>,
): boolean {
  if (!feedId || entries.length === 0) return false;
  const current = snapshot[feedId] ?? {};
  let changed = false;
  const nextBadges: Record<string, string> = { ...current };
  for (const entry of entries) {
    if (!entry.key || !entry.token) continue;
    if (nextBadges[entry.key] === entry.token) continue;
    nextBadges[entry.key] = entry.token;
    changed = true;
  }
  if (!changed) return false;
  const nextStore: ConsumedStore = { ...snapshot, [feedId]: nextBadges };
  const feedIds = Object.keys(nextStore);
  if (feedIds.length > MAX_CONSUMED_FEEDS) {
    for (const staleId of feedIds.slice(0, feedIds.length - MAX_CONSUMED_FEEDS)) {
      delete nextStore[staleId];
    }
  }
  emit(nextStore);
  writeStore(snapshot);
  return true;
}

/**
 * 清理某条订阅里已过期的消费 token：当前角标层仍存在同 key 但 token 已经变化（新变化）时删除旧记录。
 * 不在当前层集合里的 key 保留（插件目录尚未加载时可能暂时解析不出插件徽标，避免误删）。
 */
export function pruneFeedBadgeConsumedForFeed(
  feedId: string | undefined,
  layers: ReadonlyArray<{ key: string; token?: string }>,
): boolean {
  if (!feedId) return false;
  const current = snapshot[feedId];
  if (!current) return false;
  const currentTokens = new Map<string, string | undefined>();
  for (const layer of layers) currentTokens.set(layer.key, layer.token);
  let changed = false;
  const nextBadges: Record<string, string> = { ...current };
  for (const [key, token] of Object.entries(current)) {
    if (!currentTokens.has(key)) continue;
    if (currentTokens.get(key) !== token) {
      delete nextBadges[key];
      changed = true;
    }
  }
  if (!changed) return false;
  const nextStore: ConsumedStore = { ...snapshot };
  if (Object.keys(nextBadges).length === 0) delete nextStore[feedId];
  else nextStore[feedId] = nextBadges;
  emit(nextStore);
  writeStore(snapshot);
  return true;
}

/** 按当前仍存在的订阅列表清理消费记录（删掉的订阅不再无限累积）。 */
export function pruneFeedBadgeConsumed(validFeedIds: ReadonlySet<string>): boolean {
  const nextStore: ConsumedStore = {};
  let changed = false;
  for (const [feedId, badges] of Object.entries(snapshot)) {
    if (validFeedIds.has(feedId)) nextStore[feedId] = badges;
    else changed = true;
  }
  if (!changed) return false;
  emit(nextStore);
  writeStore(snapshot);
  return true;
}

/** 测试用：重置模块缓存与订阅者（不改 localStorage，避免跨用例污染真实环境）。 */
export function resetFeedBadgeConsumedForTest(store: ConsumedStore = {}) {
  snapshot = normalizeStore(store);
  listeners.forEach((listener) => listener());
}

export { STORAGE_KEY as FEED_BADGE_CONSUMED_STORAGE_KEY };