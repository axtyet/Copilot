import type { EntryListParams, ListViewType } from "@/types/api";
import {
  normalizeVideoColumns,
  normalizeVideoLayout,
} from "@/lib/video-grid-layout";

/** 列表组件主查询（useEntriesInfinite）统一的参数形状：不含分页 offset。 */
export type EntriesListParams = Omit<EntryListParams, "offset">;

/** 常规每页条数（与后端默认页大小一致）；首屏单独用 entriesFirstPageSize 取小页。 */
export const ENTRIES_PAGE_SIZE = 50;

/**
 * 条目列表查询的 staleTime（5 分钟）。
 *
 * 原先沿用全局 30s：切回一个 30 秒前看过的视图时，无限列表的 refetch 会把
 * **已经滚动加载的所有页**按顺序重拉一遍（TanStack 的 infiniteQueryBehavior
 * 按 oldPages.length 逐页重取），切一下视图就要发好几页请求、回来整窗替换。
 * 列表的新鲜度由「刷新完成后的头部同步 / 视图激活同步」与显式 invalidate 负责，
 * 不靠 30s 一次的整窗重取。
 */
export const ENTRIES_LIST_STALE_MS = 5 * 60 * 1000;

export interface EntriesFirstPageOptions {
  /** 文章视图当前排布档（list / inoreader / rows）；决定首屏行高估算 */
  articleLayout?: string | null;
  /** 视频视图布局形态（grid / list）与列数设置；决定首屏能铺几行 */
  videoLayout?: string | null;
  videoColumns?: unknown;
  /** 图片瀑布流当前容器实际列数（useMasonryColumn） */
  pictureColumns?: number;
  /** 测试可传：视口宽高（默认 window.innerWidth / window.innerHeight） */
  viewportHeight?: number;
  viewportWidth?: number;
}

function clamp(value: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, value));
}

function viewportHeightOf(options: EntriesFirstPageOptions): number {
  const raw =
    options.viewportHeight ??
    (typeof window !== "undefined" ? window.innerHeight : 900);
  return Number.isFinite(raw) && raw > 0 ? raw : 900;
}

function viewportWidthOf(options: EntriesFirstPageOptions): number {
  const raw =
    options.viewportWidth ??
    (typeof window !== "undefined" ? window.innerWidth : 1440);
  return Number.isFinite(raw) && raw > 0 ? raw : 1440;
}

/** 与 VideoGrid 的 auto 响应式断点（sm 2 / lg 3 / xl 4）同口径 */
function videoAutoColumns(width: number): number {
  if (width >= 1280) return 4;
  if (width >= 1024) return 3;
  if (width >= 640) return 2;
  return 1;
}


/**
 * 首屏（offset=0）只取「正好填满一屏 + 少量余量」的条数，剩余数据等用户滚动
 * 再按每页 50 条拉。
 *
 * 为什么不能固定 50：50 条是 3~8 屏的量，切视图首帧要渲染/解析的内容比实际看见的
 * 多好几倍；而首屏太小又会露出底部哨兵、立刻触发下一页，等于没省。这里按各视图
 * 的典型行高从视口高度换算（宁多估一点，保证首屏铺满）。
 *
 * 注意：首屏条数只是 offset=0 那次请求的 limit，**不进 queryKey**（key 仍是
 * `entriesInfiniteQueryKey(params)` 里的 limit=50），所以预载与正式请求共用同一份缓存。
 */
export function entriesFirstPageSize(
  contentType: ListViewType | undefined,
  options: EntriesFirstPageOptions = {},
): number {
  const height = viewportHeightOf(options);
  switch (contentType) {
    case "article": {
      const dense =
        options.articleLayout === "rows" ||
        options.articleLayout === "inoreader";
      const rowHeight = dense ? 42 : 148;
      // 紧凑行排布在 4K 等高视口下可能需要 50 条才铺满；上限放到整页 50，
      // 避免首屏没铺满立刻又拉下一页 50 条。
      return clamp(Math.ceil(height / rowHeight) + 2, 8, dense ? 50 : 32);
    }
    case "social":
      // 社交卡片高矮悬殊（平均约 400~700px），按偏矮估，保证首屏能填满
      return clamp(Math.ceil(height / 420) + 1, 5, 12);
    case "notification":
      return clamp(Math.ceil(height / 96) + 4, 10, 24);
    case "recommended":
    case "allview":
      // 混排卡片：以常规 148px 卡片估
      return clamp(Math.ceil(height / 148) + 2, 8, 16);
    case "picture": {
      // 列数由列表容器宽度决定（useMasonryColumn 实测 currentColumn）；未知时按桌面默认 3 列
      const columns =
        options.pictureColumns && options.pictureColumns > 0
          ? options.pictureColumns
          : 3;
      return clamp(Math.max(2, Math.ceil(height / 260)) * columns, 6, 48);
    }
    case "video": {
      if (normalizeVideoLayout(options.videoLayout) === "list") {
        return clamp(Math.ceil(height / 104) + 2, 8, 30);
      }
      const width = viewportWidthOf(options);
      // 与 videoGridColumnsClass 的响应式一致：<640px 只有基础 grid-cols-1，
      // 固定列数在 sm(>=640) 是 2 列、lg(>=1024) 才展开到 N 列。
      const normalizedColumns = normalizeVideoColumns(
        options.videoColumns ?? "auto",
      );
      let columns: number;
      if (width < 640) {
        columns = 1;
      } else if (normalizedColumns === "auto") {
        columns = videoAutoColumns(width);
      } else if (width < 1024) {
        columns = 2;
      } else {
        columns = normalizedColumns;
      }
      return clamp(Math.max(2, Math.ceil(height / 230)) * columns, 6, 48);
    }
    case "podcast":
      return clamp(Math.ceil(height / 104) + 2, 8, 16);
    default:
      return clamp(Math.ceil(height / 120) + 2, 10, 30);
  }
}

/**
 * useEntriesInfinite 的精确 query key（默认页大小 50 与 hook 内保持一致）。
 * 列表组件注册「当前展示列表」与邻篇计算查找缓存都走这里，避免两处 key 漂移。
 */
export function entriesInfiniteQueryKey(params: EntriesListParams) {
  const pageSize = params.limit ?? ENTRIES_PAGE_SIZE;
  return ["entries", { ...params, limit: pageSize }] as const;
}
