import type { PluginMeta } from "./types";

const STALE_MS = 5 * 60 * 1000;
const RETRY_MS = 30 * 1000;

let snapshot: PluginMeta[] | undefined;
let fetchedAt = 0;
let lastAttemptAt = 0;
let inflight: Promise<void> | null = null;
let testFetcher: (() => Promise<PluginMeta[]>) | null = null;
const listeners = new Set<() => void>();

function emit() {
  for (const listener of listeners) listener();
}

/** 写入最新插件目录快照（fetchPlugins / 任意刷新拿到整份清单时同步） */
export function setPluginCatalogSnapshot(list: PluginMeta[] | undefined) {
  snapshot = list;
  fetchedAt = Date.now();
  emit();
}

/** 仅测试用：替换目录加载器并重置模块级缓存（生产代码不要调用） */
export function __setPluginCatalogFetcherForTest(
  fetcher: (() => Promise<PluginMeta[]>) | null,
) {
  testFetcher = fetcher;
  snapshot = undefined;
  fetchedAt = 0;
  lastAttemptAt = 0;
  inflight = null;
}

function ensureCatalogLoaded() {
  // 单测环境默认不发起网络请求，直接走无目录回退；需要测失败退避的用例用 __set... 注入加载器
  if (import.meta.env.MODE === "test" && !testFetcher) return;
  const now = Date.now();
  if (inflight) return;
  if (snapshot && now - fetchedAt < STALE_MS) return;
  // 失败 / 刷新失败后保留旧快照，并按 RETRY_MS 退避：无论是否已有快照都不能随每次挂载重发请求。
  if (lastAttemptAt && now - lastAttemptAt < RETRY_MS) return;
  lastAttemptAt = now;
  const loadList =
    testFetcher ??
    (() => import("./api").then(({ fetchPlugins }) => fetchPlugins()));
  inflight = loadList()
    .then((list) => {
      snapshot = list;
      fetchedAt = Date.now();
      lastAttemptAt = 0;
      emit();
    })
    .catch(() => {
      // 保留旧快照与 lastAttemptAt，30s 后再重试
    })
    .finally(() => {
      inflight = null;
    });
}

export function subscribePluginCatalog(listener: () => void) {
  listeners.add(listener);
  ensureCatalogLoaded();
  return () => {
    listeners.delete(listener);
  };
}

export function getPluginCatalogSnapshot() {
  return snapshot;
}
