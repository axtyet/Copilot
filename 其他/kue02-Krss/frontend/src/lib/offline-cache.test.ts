import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, EntryListResponse } from "@/types/api";
import {
  clearOfflineCache,
  entryImageUrls,
  evictionOrder,
  filterCandidates,
  getOfflineCacheStats,
  isOfflineListApiPath,
  ownerFingerprint,
  parsePublishedAt,
  pruneOfflineCache,
  recordOfflineListResponse,
  runOfflineCache,
  selectTargets,
  withinRetention,
  type CacheLikeAdapter,
  type CacheStorageAdapter,
  type CacheStoreAdapter,
  type CachedEntryMeta,
  type OfflineCacheDeps,
} from "./offline-cache";

// ---------- 内存适配器 ----------

function memoryStore(): CacheStoreAdapter {
  const map = new Map<string, unknown>();
  return {
    get: async <T>(key: string) => (map.has(key) ? (map.get(key) as T) : undefined),
    set: async <T>(key: string, value: T) => {
      map.set(key, value);
    },
    del: async (key: string) => {
      map.delete(key);
    },
    keys: async () => [...map.keys()],
  };
}

function fakeResponse(bytes: number): Response {
  return {
    clone: () => ({
      arrayBuffer: async () => ({ byteLength: bytes }),
    }),
  } as unknown as Response;
}

/** 内存 Cache Storage：每个缓存名一个 URL → 字节数映射。 */
function memoryCaches(): CacheStorageAdapter & {
  sizeOf: (name: string, url: string) => number;
} {
  const caches = new Map<string, Map<string, number>>();
  const open = async (name: string): Promise<CacheLikeAdapter> => {
    if (!caches.has(name)) caches.set(name, new Map());
    const map = caches.get(name)!;
    return {
      match: async (url: string) =>
        map.has(url) ? fakeResponse(map.get(url)!) : undefined,
      keys: async () =>
        [...map.keys()].map((url) => ({ url }) as unknown as Request),
      delete: async (url: string) => {
        map.delete(url);
        return true;
      },
    };
  };
  return {
    open,
    keys: async () => [...caches.keys()],
    delete: async (name: string) => caches.delete(name),
    sizeOf: (name, url) => caches.get(name)?.get(url) ?? 0,
  };
}

/** 预填种子数据的内存 Cache Storage：{ 缓存名: { url: 字节数 } }。 */
function seededCaches(
  seed: Record<string, Record<string, number>>,
): CacheStorageAdapter & { sizeOf: (name: string, url: string) => number } {
  const caches = new Map<string, Map<string, number>>(
    Object.entries(seed).map(([name, map]) => [name, new Map(Object.entries(map))]),
  );
  return {
    open: async (name: string): Promise<CacheLikeAdapter> => {
      if (!caches.has(name)) caches.set(name, new Map());
      const map = caches.get(name)!;
      return {
        match: async (url: string) =>
          map.has(url) ? fakeResponse(map.get(url)!) : undefined,
        keys: async () =>
          [...map.keys()].map((url) => ({ url }) as unknown as Request),
        delete: async (url: string) => {
          map.delete(url);
          return true;
        },
      };
    },
    keys: async () => [...caches.keys()],
    delete: async (name: string) => caches.delete(name),
    sizeOf: (name, url) => caches.get(name)?.get(url) ?? 0,
  };
}

function makeEntry(overrides: Partial<Entry> & { id: string }): Entry {
  return {
    feedId: "f1",
    read: false,
    starred: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  } as Entry;
}

const NOW = new Date("2026-12-28T00:00:00Z").getTime();

beforeEach(() => {
  vi.restoreAllMocks();
});

describe("账号指纹", () => {
  it("无令牌返回 anon", () => {
    expect(ownerFingerprint(null)).toBe("anon");
    expect(ownerFingerprint("")).toBe("anon");
    expect(ownerFingerprint(undefined)).toBe("anon");
  });

  it("同一令牌哈希稳定，不同令牌不同指纹", () => {
    expect(ownerFingerprint("abc")).toBe(ownerFingerprint("abc"));
    expect(ownerFingerprint("abc")).not.toBe(ownerFingerprint("abd"));
  });

  it("djb2 口径与 query-persist 一致（5381 起始）", () => {
    const token = "krss-token-123";
    let h = 5381;
    for (let i = 0; i < token.length; i += 1) {
      h = ((h << 5) + h + token.charCodeAt(i)) | 0;
    }
    expect(ownerFingerprint(token)).toBe(`u${(h >>> 0).toString(36)}`);
  });
});

describe("纯逻辑：时间与候选筛选", () => {
  it("parsePublishedAt：非法 / 空值回落 0", () => {
    expect(parsePublishedAt(undefined)).toBe(0);
    expect(parsePublishedAt("not-a-date")).toBe(0);
    expect(parsePublishedAt("2026-12-20T00:00:00Z")).toBeGreaterThan(0);
  });

  it("withinRetention： cutoff 边界", () => {
    const day = 24 * 60 * 60 * 1000;
    expect(withinRetention(NOW - 10 * day, NOW, 30)).toBe(true);
    expect(withinRetention(NOW - 40 * day, NOW, 30)).toBe(false);
    expect(withinRetention(0, NOW, 30)).toBe(false);
  });

  it("filterCandidates：去重 + 保留期过滤", () => {
    const entries = [
      makeEntry({ id: "1", publishedAt: "2026-12-20T00:00:00Z" }),
      makeEntry({ id: "1", publishedAt: "2026-12-20T00:00:00Z" }),
      makeEntry({ id: "2", publishedAt: "2026-11-01T00:00:00Z" }),
      makeEntry({ id: "3", publishedAt: undefined }),
    ];
    const out = filterCandidates(entries, NOW, 30);
    expect(out.map((e) => e.id)).toEqual(["1"]);
  });

  it("selectTargets：跳过已有缓存，星标优先，其余时间倒序，截断 maxEntries", () => {
    const entries = [
      makeEntry({ id: "a", starred: false, publishedAt: "2026-12-20T00:00:00Z" }),
      makeEntry({ id: "b", starred: true, publishedAt: "2026-12-10T00:00:00Z" }),
      makeEntry({ id: "c", starred: false, publishedAt: "2026-12-25T00:00:00Z" }),
      makeEntry({ id: "d", starred: true, publishedAt: "2026-12-22T00:00:00Z" }),
    ];
    const existing = new Map<string, CachedEntryMeta>([
      ["c", { entryId: "c", starred: false, publishedAt: 0, cachedAt: 0, imageUrls: [] }],
    ]);
    const targets = selectTargets(entries, existing, 3);
    expect(targets.map((e) => e.id)).toEqual(["d", "b", "a"]);
  });

  it("evictionOrder：非星标最旧先淘汰，再星标最旧", () => {
    const metas: CachedEntryMeta[] = [
      { entryId: "s1", starred: true, publishedAt: 0, cachedAt: 100, imageUrls: [] },
      { entryId: "n1", starred: false, publishedAt: 0, cachedAt: 300, imageUrls: [] },
      { entryId: "n2", starred: false, publishedAt: 0, cachedAt: 100, imageUrls: [] },
      { entryId: "s2", starred: true, publishedAt: 0, cachedAt: 200, imageUrls: [] },
    ];
    // 星标内部同样按最旧先淘汰：s1(100) 早于 s2(200)
    expect(evictionOrder(metas).map((m) => m.entryId)).toEqual([
      "n2",
      "n1",
      "s1",
      "s2",
    ]);
  });
});

describe("entryImageUrls", () => {
  it("缩略图 + 正文图片去重，最多 3 张", () => {
    const entry = makeEntry({
      id: "x",
      thumbnailUrl: "https://example.com/a.jpg",
      content:
        '<img src="https://example.com/b.jpg"><img src="https://example.com/a.jpg"><img src="https://example.com/c.jpg"><img src="https://example.com/d.jpg">',
      url: "https://example.com/post",
    });
    const urls = entryImageUrls(entry);
    expect(urls).toHaveLength(3);
    expect(urls.every((u) => u.includes("/api/proxy/image/"))).toBe(true);
  });
});

describe("pruneOfflineCache 容量清理", () => {
  it("过期条目先删；超 maxEntries 按淘汰顺序删", async () => {
    const entriesStore = memoryStore();
    const metaStore = memoryStore();
    const queueStore = memoryStore();
    const caches = memoryCaches();
    const deps: OfflineCacheDeps = {
      entriesStore,
      metaStore,
      queueStore,
      cacheStorage: caches,
      now: () => NOW,
      settings: { enabled: true, retentionDays: 30, maxEntries: 2, maxMB: 1000 },
    };
    const day = 24 * 60 * 60 * 1000;
    const metas: CachedEntryMeta[] = [
      { entryId: "old", starred: false, publishedAt: NOW - 40 * day, cachedAt: 10, imageUrls: [] },
      { entryId: "n1", starred: false, publishedAt: NOW - 5 * day, cachedAt: 100, imageUrls: [] },
      { entryId: "n2", starred: false, publishedAt: NOW - 4 * day, cachedAt: 200, imageUrls: [] },
      { entryId: "s1", starred: true, publishedAt: NOW - 3 * day, cachedAt: 300, imageUrls: [] },
    ];
    for (const meta of metas) await entriesStore.set(meta.entryId, meta);

    await pruneOfflineCache(deps);

    const remaining = await entriesStore.keys();
    // old 过期先删；超限淘汰 n1（非星标最旧），保留 n2 与 s1
    expect(remaining.sort()).toEqual(["n2", "s1"]);
  });
});

describe("getOfflineCacheStats", () => {
  it("汇总条目数 / API 字节 / 图片字节", async () => {
    const entriesStore = memoryStore();
    const metaStore = memoryStore();
    const queueStore = memoryStore();
    const apiMap = new Map<string, number>([["/api/entries/1", 1200]]);
    const imageMap = new Map<string, number>([["/img/1", 300]]);
    const caches: CacheStorageAdapter = {
      open: async (name) => {
        const map = name === "krss-offline-api-v1" ? apiMap : imageMap;
        return {
          match: async (url: string) =>
            map.has(url) ? fakeResponse(map.get(url)!) : undefined,
          keys: async () =>
            [...map.keys()].map((url) => ({ url }) as unknown as Request),
          delete: async (url: string) => {
            map.delete(url);
            return true;
          },
        };
      },
      keys: async () => [...apiMap, ...imageMap].map(() => ""),
      delete: async () => true,
    };
    await entriesStore.set("1", {
      entryId: "1",
      starred: false,
      publishedAt: NOW,
      cachedAt: NOW,
      imageUrls: ["/img/1"],
    });
    const deps: OfflineCacheDeps = {
      entriesStore,
      metaStore,
      queueStore,
      cacheStorage: caches,
    };
    const stats = await getOfflineCacheStats(deps);
    expect(stats.entries).toBe(1);
    expect(stats.apiBytes).toBe(1200);
    expect(stats.imageBytes).toBe(300);
    expect(stats.bytes).toBe(1500);
    expect(stats.pending).toBe(0);
  });
});

describe("runOfflineCache 预取", () => {
  it("启用 + 在线：拉候选、取详情、填图片缓存、写元数据，完成后 prune", async () => {
    const entriesStore = memoryStore();
    const metaStore = memoryStore();
    const caches = memoryCaches();
    localStorage.setItem(
      "krss_offline_cache_settings",
      JSON.stringify({ enabled: true, retentionDays: 30, maxEntries: 10, maxMB: 200 }),
    );

    const listResponse = (over: Partial<EntryListResponse> = {}): EntryListResponse => ({
      entries: [],
      hasMore: false,
      ...over,
    });
    const fetchList = vi.fn(async () =>
      listResponse({
        entries: [
          makeEntry({ id: "1", starred: true, publishedAt: "2026-12-25T00:00:00Z" }),
          makeEntry({ id: "2", starred: false, publishedAt: "2026-12-24T00:00:00Z" }),
        ],
        hasMore: false,
      }),
    );
    const fetchEntry = vi.fn(async (id: string) =>
      makeEntry({
        id,
        starred: id === "1",
        publishedAt: "2026-12-25T00:00:00Z",
        thumbnailUrl: "https://example.com/t.jpg",
      }),
    );
    const fetchImage = vi.fn(async () => undefined);

    const deps: OfflineCacheDeps = {
      entriesStore,
      metaStore,
      cacheStorage: caches,
      fetchList,
      fetchEntry,
      fetchImage,
      now: () => NOW,
    };

    await runOfflineCache(undefined, deps);

    expect(fetchList).toHaveBeenCalled();
    expect(fetchEntry).toHaveBeenCalledTimes(2);
    expect(fetchImage).toHaveBeenCalled();
    const metas = await entriesStore.keys();
    expect(metas.sort()).toEqual(["1", "2"]);
  });

  it("关闭功能时不拉取", async () => {
    localStorage.setItem(
      "krss_offline_cache_settings",
      JSON.stringify({ enabled: false, retentionDays: 30, maxEntries: 10, maxMB: 200 }),
    );
    const fetchList = vi.fn();
    const deps: OfflineCacheDeps = { fetchList, fetchEntry: vi.fn() };
    await runOfflineCache(undefined, deps);
    expect(fetchList).not.toHaveBeenCalled();
  });
});

describe("clearOfflineCache", () => {
  it("清空两个缓存与元数据，不动其它", async () => {
    const entriesStore = memoryStore();
    const metaStore = memoryStore();
    const caches = memoryCaches();
    await entriesStore.set("1", { entryId: "1", starred: false, publishedAt: NOW, cachedAt: NOW, imageUrls: [] });
    const deps: OfflineCacheDeps = { entriesStore, metaStore, cacheStorage: caches };
    await clearOfflineCache(deps);
    expect(await entriesStore.keys()).toEqual([]);
    expect(await metaStore.keys()).toEqual([]);
  });
});

describe("离线预取复审修正", () => {
  it("selectTargets：超过保留期的陈旧缓存 meta 会重新进入预取目标", () => {
    const entries = [
      makeEntry({ id: "old", publishedAt: "2026-12-25T00:00:00Z" }),
      makeEntry({ id: "fresh", publishedAt: "2026-12-24T00:00:00Z" }),
    ];
    const existing = new Map<string, CachedEntryMeta>([
      ["old", { entryId: "old", starred: false, publishedAt: 0, cachedAt: NOW - 40 * 86_400_000, imageUrls: [] }],
      ["fresh", { entryId: "fresh", starred: false, publishedAt: 0, cachedAt: NOW - 86_400_000, imageUrls: [] }],
    ]);
    const targets = selectTargets(entries, existing, 10, NOW - 30 * 86_400_000);
    expect(targets.map((e) => e.id)).toEqual(["old"]);
  });

  it("候选列表拉取失败不抛出，按空候选结束本轮", async () => {
    localStorage.setItem(
      "krss_offline_cache_settings",
      JSON.stringify({ enabled: true, retentionDays: 30, maxEntries: 10, maxMB: 200 }),
    );
    const fetchList = vi.fn(async () => {
      throw new TypeError("Failed to fetch");
    });
    const deps: OfflineCacheDeps = {
      entriesStore: memoryStore(),
      metaStore: memoryStore(),
      cacheStorage: memoryCaches(),
      fetchList,
      fetchEntry: vi.fn(),
      now: () => NOW,
    };
    await expect(runOfflineCache(undefined, deps)).resolves.toBeUndefined();
    expect(fetchList).toHaveBeenCalled();
  });
});

describe("列表 / 元数据响应纳入配额淘汰", () => {
  const day = 24 * 60 * 60 * 1000;

  it("统计：列表响应计入 API 字节，不增加条目数", async () => {
    const entriesStore = memoryStore();
    const metaStore = memoryStore();
    const caches = seededCaches({
      "krss-offline-api-v1": {
        "/api/entries/1": 1200,
        "/api/feeds": 800,
        "/api/unread-counts": 400,
      },
      "proxied-images-cache": {},
    });
    await entriesStore.set("1", {
      entryId: "1",
      starred: false,
      publishedAt: NOW,
      cachedAt: NOW,
      imageUrls: [],
    });
    const deps: OfflineCacheDeps = { entriesStore, metaStore, cacheStorage: caches, now: () => NOW };
    const stats = await getOfflineCacheStats(deps);
    expect(stats.entries).toBe(1);
    expect(stats.apiBytes).toBe(2400);
    expect(stats.bytes).toBe(2400);
  });

  it("超 MB 预算：先淘汰最旧列表（无 meta 视为最旧），不误删条目详情", async () => {
    const entriesStore = memoryStore();
    const metaStore = memoryStore();
    // 详情 500；新鲜列表 feeds 500；无 meta 旧列表 unread-counts 1500。
    const caches = seededCaches({
      "krss-offline-api-v1": {
        "/api/entries/1": 500,
        "/api/feeds": 500,
        "/api/unread-counts": 1500,
      },
      "proxied-images-cache": {},
    });
    await entriesStore.set("1", {
      entryId: "1",
      starred: false,
      publishedAt: NOW,
      cachedAt: NOW,
      imageUrls: [],
    });
    await metaStore.set("list:/api/feeds", { url: "/api/feeds", cachedAt: NOW, size: 500 });
    const maxBytes = 1500;
    const deps: OfflineCacheDeps = {
      entriesStore,
      metaStore,
      cacheStorage: caches,
      now: () => NOW,
      settings: { enabled: true, retentionDays: 30, maxEntries: 10, maxMB: maxBytes / (1024 * 1024) },
    };

    await pruneOfflineCache(deps);

    // 旧列表被清；新鲜列表与条目详情保留
    expect(caches.sizeOf("krss-offline-api-v1", "/api/unread-counts")).toBe(0);
    expect(caches.sizeOf("krss-offline-api-v1", "/api/feeds")).toBe(500);
    expect(caches.sizeOf("krss-offline-api-v1", "/api/entries/1")).toBe(500);
    expect(await metaStore.keys()).not.toContain("list:/api/unread-counts");
    expect(await metaStore.keys()).toContain("list:/api/feeds");
  });

  it("超保留期的列表响应先移除，新鲜列表保留", async () => {
    const entriesStore = memoryStore();
    const metaStore = memoryStore();
    const caches = seededCaches({
      "krss-offline-api-v1": { "/api/feeds": 500, "/api/unread-counts": 500 },
      "proxied-images-cache": {},
    });
    await metaStore.set("list:/api/feeds", { url: "/api/feeds", cachedAt: NOW - 40 * day, size: 500 });
    await metaStore.set("list:/api/unread-counts", { url: "/api/unread-counts", cachedAt: NOW, size: 500 });
    const deps: OfflineCacheDeps = {
      entriesStore,
      metaStore,
      cacheStorage: caches,
      now: () => NOW,
      settings: { enabled: true, retentionDays: 30, maxEntries: 10, maxMB: 200 },
    };

    await pruneOfflineCache(deps);

    expect(caches.sizeOf("krss-offline-api-v1", "/api/feeds")).toBe(0);
    expect(caches.sizeOf("krss-offline-api-v1", "/api/unread-counts")).toBe(500);
    expect(await metaStore.keys()).not.toContain("list:/api/feeds");
  });

  it("生产回写路径登记的列表元数据驱动保留期淘汰，无需手工播种", async () => {
    const entriesStore = memoryStore();
    const metaStore = memoryStore();
    const caches = seededCaches({
      "krss-offline-api-v1": { "/api/feeds": 500 },
      "proxied-images-cache": {},
    });
    await recordOfflineListResponse("/api/feeds", 500, {
      metaStore,
      now: () => NOW - 40 * day,
    });
    expect(await metaStore.get<{ url: string; cachedAt: number; size: number }>("list:/api/feeds")).toEqual({
      url: "/api/feeds",
      cachedAt: NOW - 40 * day,
      size: 500,
    });
    await pruneOfflineCache({
      entriesStore,
      metaStore,
      cacheStorage: caches,
      now: () => NOW,
      settings: { enabled: true, retentionDays: 30, maxEntries: 10, maxMB: 200 },
    });
    expect(caches.sizeOf("krss-offline-api-v1", "/api/feeds")).toBe(0);
    expect(await metaStore.keys()).not.toContain("list:/api/feeds");
  });

  it("条目详情与非白名单路径不登记列表元数据", async () => {
    const metaStore = memoryStore();
    expect(isOfflineListApiPath("/api/entries/900001")).toBe(false);
    expect(isOfflineListApiPath("/api/entries/900001?foo=1")).toBe(false);
    expect(isOfflineListApiPath("/api/entries?unread=true")).toBe(true);
    expect(isOfflineListApiPath("/api/filters/view-counts")).toBe(true);
    await recordOfflineListResponse("/api/entries/900001", 100, { metaStore });
    await recordOfflineListResponse("/api/auth/me", 100, { metaStore });
    expect(await metaStore.keys()).toEqual([]);
  });

  it("clearOfflineCache 一并清空列表元数据", async () => {
    const entriesStore = memoryStore();
    const metaStore = memoryStore();
    const caches = seededCaches({
      "krss-offline-api-v1": { "/api/feeds": 500 },
      "proxied-images-cache": {},
    });
    await metaStore.set("list:/api/feeds", { url: "/api/feeds", cachedAt: NOW, size: 500 });
    await entriesStore.set("1", {
      entryId: "1",
      starred: false,
      publishedAt: NOW,
      cachedAt: NOW,
      imageUrls: [],
    });

    await clearOfflineCache({ entriesStore, metaStore, cacheStorage: caches });

    expect(await metaStore.keys()).toEqual([]);
    expect(await entriesStore.keys()).toEqual([]);
  });
});
