import type { ContentType, Entry, EntryListParams, Feed } from "@/types/api";
import type {
  PluginDetailSpec,
  PluginListFilter,
  PluginListSpec,
  PluginView,
} from "./types";

/**
 * 声明式插件视图的「取数翻译层」（56-28）。
 *
 * 插件（56-27）只声明 `query`，不碰接口：把 `feedIds / types / unread / starred /
 * search / sort` 翻成宿主现有的取数参数是宿主的活。放在 .ts 里而不是组件文件里，
 * 一是这些是纯函数、可以单独验，二是 react-refresh 只允许组件文件导出组件。
 */

export type PluginViewLayout = "list" | "grid" | "timeline";

/**
 * `layout` → 宿主的三种版式。
 *
 * `grid` 是「同一张卡片铺成网格」（宿主没有专门的卡片网格版式，条目行本身可复用）；
 * 认不出的值一律按 `list` —— 插件写错一个词不该让视图打不开。
 */
export function resolvePluginViewLayout(layout?: string): PluginViewLayout {
  if (layout === "grid" || layout === "timeline") return layout;
  return "list";
}

const CONTENT_TYPES: readonly ContentType[] = [
  "article",
  "picture",
  "notification",
  "social",
  "video",
  "podcast",
];

export function isContentType(value: string): value is ContentType {
  return (CONTENT_TYPES as readonly string[]).includes(value);
}

export type PluginViewFetchPlan = {
  /** 条目接口的参数（`/api/entries` 的既有入参） */
  params: Omit<EntryListParams, "limit" | "offset">;
  /**
   * `/api/entries` 只认**单个** feedId / contentType（后端是 `c.QueryParam`）。
   * 插件声明了多个时接口层表达不了：取回这一页后在前端按集合过滤 ——
   * 宁可少几条也不假装「支持多选」（不做静默取第一个）。
   */
  feedFilter?: string[];
  typeFilter?: string[];
  /** 有它就改走检索接口（`/api/entries/search?q=`），与列表接口是两条路 */
  search?: string;
  /** `oldest`：后端只有时间倒序，把这一页反序 */
  sort: "newest" | "oldest";
};

/**
 * 把插件声明的 `query`（56-27 的 ViewQuery）翻成宿主现有的取数参数。
 *
 * 刻意只映射接口真有的维度；没声明的维度不猜、不补默认值。
 */
export function pluginViewFetchPlan(view: PluginView): PluginViewFetchPlan {
  const query = view.query ?? {};
  const feedIds = (query.feedIds ?? []).map(String).filter(Boolean);
  const types = (query.types ?? []).filter(isContentType);

  const params: PluginViewFetchPlan["params"] = {};
  if (feedIds.length === 1) params.feedId = feedIds[0];
  if (types.length === 1) params.contentType = types[0];
  // 条目接口只在 true 时带参数（falsy = 不过滤），所以 false 不写进去 ——
  // 「显式 false」与「没声明」在接口上本来就是同一个结果。
  if (query.unread) params.unreadOnly = true;
  if (query.starred) params.starredOnly = true;

  return {
    params,
    ...(feedIds.length > 1 ? { feedFilter: feedIds } : {}),
    ...(types.length > 1 ? { typeFilter: types } : {}),
    ...(query.search ? { search: query.search } : {}),
    sort: query.sort === "oldest" ? "oldest" : "newest",
  };
}

/**
 * 条目内容类型。`/api/entries` 返回的 entry **没有** `contentType` 字段（真实 API 为 null），
 * 所以这里可按需接收「该条目的订阅源类型」补齐；都没有才当 article（文章是缺省内容类型，
 * 与路由的 `parseContentType` 同口径）。
 *
 * 优先级：entry.contentType → 传入的 feedType → article。
 */
export function entryTypeOf(entry: Entry, feedType?: ContentType): ContentType {
  const raw = (entry as Entry & { contentType?: string }).contentType;
  if (raw && isContentType(raw)) return raw;
  if (feedType && isContentType(feedType)) return feedType;
  return "article";
}

function entryType(entry: Entry): ContentType {
  return entryTypeOf(entry);
}

function timeOf(entry: Entry): number {
  const raw = entry.publishedAt ?? entry.createdAt;
  const time = Date.parse(raw);
  return Number.isNaN(time) ? 0 : time;
}

/** 取回这一页后按「接口表达不了的集合条件」过滤，并按 sort 排序 */
export function shapeEntries(
  entries: Entry[],
  plan: PluginViewFetchPlan,
): Entry[] {
  const feedFilter = plan.feedFilter ? new Set(plan.feedFilter) : null;
  const typeFilter = plan.typeFilter ? new Set(plan.typeFilter) : null;
  const filtered = entries.filter(
    (entry) =>
      (!feedFilter || feedFilter.has(entry.feedId)) &&
      (!typeFilter || typeFilter.has(entryType(entry))),
  );
  if (plan.sort !== "oldest") return filtered;
  return [...filtered].sort((a, b) => timeOf(a) - timeOf(b));
}

/* ============================================================================
 * 契约 v2 §5.2 / §5.3：ListSpec / DetailSpec 归一与回退（P3）
 *
 * 纯函数、单独可验。所有「认不出的值」按 §5.5 回退到安全默认，
 * 绝不把未知声明当已知渲染（不白屏）。
 * ========================================================================== */

export type ResolvedListViewSpec = {
  layout: PluginViewLayout;
  cardKind: "entry" | "video";
  cardMedia: { position: "top" | "left"; aspect: "16:9" | "1:1" | "4:3" };
  titleLines: number;
  density: "comfortable" | "compact";
  groupBy: "date" | "feed" | "none";
  sort: { field: string; dir: "asc" | "desc" };
  filter: { types: string[]; feedIds: string[]; keyword: string };
  actions: string[];
  toolbar: string[];
};

function pickMediaAspect(value?: string): "16:9" | "1:1" | "4:3" {
  return value === "1:1" || value === "4:3" ? value : "16:9";
}

function pickMediaPosition(value?: string): "top" | "left" {
  return value === "left" ? "left" : "top";
}

/**
 * 把 `view.list`（及旧 `view.layout`）归一成渲染用规格。
 * - layout：list|grid|timeline 否则 list
 * - card.kind：entry|video 否则 entry
 * - groupBy：date|feed|none 否则 none
 * - sort.dir：asc|desc 否则 desc
 * - density：comfortable|compact 否则 comfortable
 * 未知字段忽略。
 */
export function resolveListViewSpec(view: PluginView): ResolvedListViewSpec {
  const list: PluginListSpec = view.list ?? {};
  const card = list.card ?? {};
  const density =
    (list.density ?? card.density) === "compact" ? "compact" : "comfortable";
  const groupBy =
    list.groupBy === "date" || list.groupBy === "feed" ? list.groupBy : "none";
  const titleLinesRaw = card.titleLines;
  const titleLines =
    typeof titleLinesRaw === "number" &&
    Number.isFinite(titleLinesRaw) &&
    titleLinesRaw > 0
      ? Math.floor(titleLinesRaw)
      : 2;
  return {
    layout: resolvePluginViewLayout(list.layout ?? view.layout),
    cardKind: card.kind === "video" ? "video" : "entry",
    cardMedia: {
      position: pickMediaPosition(card.media?.position),
      aspect: pickMediaAspect(card.media?.aspect),
    },
    titleLines,
    density,
    groupBy,
    sort: { field: list.sort?.field ?? "date", dir: list.sort?.dir === "asc" ? "asc" : "desc" },
    filter: {
      types: list.filter?.types ?? [],
      feedIds: (list.filter?.feedIds ?? []).map(String),
      keyword: (list.filter?.keyword ?? "").trim(),
    },
    actions: list.actions ?? [],
    toolbar: list.toolbar ?? [],
  };
}

/** 详情归一：header 未知 → minimal，media.type 未知 → none，position/aspect 各自回退。 */
export type ResolvedDetailSpec = {
  header: "title-meta" | "hero" | "minimal";
  media: {
    type: "video" | "image" | "none";
    position: "top" | "left";
    aspect: "16:9" | "1:1" | "4:3";
  };
  actions: string[];
  mode: "host" | "plugin";
};

export function resolveDetailSpec(detail?: PluginDetailSpec): ResolvedDetailSpec {
  const header =
    detail?.header === "title-meta" || detail?.header === "hero"
      ? detail.header
      : "minimal";
  const typeRaw = detail?.media?.type;
  return {
    header,
    media: {
      type: typeRaw === "video" || typeRaw === "image" ? typeRaw : "none",
      position: pickMediaPosition(detail?.media?.position),
      aspect: pickMediaAspect(detail?.media?.aspect),
    },
    actions: detail?.actions ?? [],
    mode: detail?.mode === "plugin" ? "plugin" : "host",
  };
}

/** 前端过滤：types（内容类型）/ feedIds / keyword（title+summary 小写包含）。 */
export function filterEntries(
  entries: Entry[],
  filter?: PluginListFilter,
): Entry[] {
  const types = (filter?.types ?? []).filter(isContentType);
  const feedIds = (filter?.feedIds ?? []).map(String);
  const keyword = (filter?.keyword ?? "").trim().toLowerCase();
  if (!types.length && !feedIds.length && !keyword) return entries;
  const typeSet = new Set<string>(types);
  const feedSet = new Set(feedIds);
  return entries.filter((entry) => {
    if (typeSet.size && !typeSet.has(entryType(entry))) return false;
    if (feedSet.size && !feedSet.has(entry.feedId)) return false;
    if (keyword) {
      const summary =
        (entry as Entry & { summary?: string }).summary ?? entry.content ?? "";
      const hay = `${entry.title ?? ""} ${summary}`.toLowerCase();
      if (!hay.includes(keyword)) return false;
    }
    return true;
  });
}

/** 前端排序：默认按时间（field=date），支持 title；dir 认 asc|desc 否则 desc。 */
export function sortEntries(
  entries: Entry[],
  sort?: { field?: string; dir?: string },
): Entry[] {
  const dir = sort?.dir === "asc" ? "asc" : "desc";
  const field = sort?.field ?? "date";
  const factor = dir === "asc" ? 1 : -1;
  return [...entries].sort((a, b) => {
    if (field === "title") {
      return factor * (a.title ?? "").localeCompare(b.title ?? "");
    }
    return factor * (timeOf(a) - timeOf(b));
  });
}

export type EntryGroup = { key: string; label: string; entries: Entry[] };

function dayKey(entry: Entry): string {
  const raw = entry.publishedAt ?? entry.createdAt;
  const date = new Date(raw);
  if (Number.isNaN(date.getTime())) return "";
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

/**
 * 分组：date（按 publishedAt/createdAt 的日）/ feed（按订阅）/ none（单组）。
 * 组顺序 = 首次出现顺序；传进来的 entries 应当已排好序。
 */
export function groupEntries(
  entries: Entry[],
  groupBy: "date" | "feed" | "none",
  feedsById: Map<string, Feed>,
): EntryGroup[] {
  if (groupBy === "none") {
    return entries.length ? [{ key: "all", label: "", entries }] : [];
  }
  const groups = new Map<string, EntryGroup>();
  for (const entry of entries) {
    const key = groupBy === "feed" ? entry.feedId : dayKey(entry);
    const label =
      groupBy === "feed" ? (feedsById.get(entry.feedId)?.title ?? entry.feedId) : key;
    const existing = groups.get(key);
    if (existing) {
      existing.entries.push(entry);
    } else {
      groups.set(key, { key, label, entries: [entry] });
    }
  }
  return [...groups.values()];
}

/** 取 entry.url 的 host（小写）；非法 URL / 无 url 返回 null。 */
export function entryHost(entry: Entry): string | null {
  if (!entry.url) return null;
  try {
    return new URL(entry.url).hostname.toLowerCase();
  } catch {
    return null;
  }
}

/**
 * 视图级匹配（契约 v2 §5.0）：复用 `ViewQuery` 的 types/feedIds + 新增 hosts。
 * hosts 按 entry.url 的 host **后缀**匹配（`bilibili.com` 命中 `www.bilibili.com`）。
 */
export function matchesViewQuery(
  entry: Entry,
  query: PluginView["query"],
): boolean {
  if (!query) return true;
  const types = query.types ?? [];
  if (types.length && !types.includes(entryType(entry))) return false;
  const feedIds = (query.feedIds ?? []).map(String);
  if (feedIds.length && !feedIds.includes(entry.feedId)) return false;
  const hosts = (query.hosts ?? [])
    .map((host) => host.trim().toLowerCase().replace(/^\.+/, ""))
    .filter(Boolean);
  if (hosts.length) {
    const host = entryHost(entry);
    if (!host) return false;
    const hit = hosts.some(
      (candidate) => host === candidate || host.endsWith(`.${candidate}`),
    );
    if (!hit) return false;
  }
  return true;
}
