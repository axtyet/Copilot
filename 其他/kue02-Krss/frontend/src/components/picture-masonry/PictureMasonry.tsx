import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { useTranslation } from "react-i18next";
import { useRegisterMobileEntryList } from "@/components/mobile/mobile-entry-neighbors";
import { ImageOff } from "lucide-react";
import { VirtuosoMasonry } from "@virtuoso.dev/masonry";
import {
  useEntriesInfinite,
  useEntryCount,
  useUnreadCounts,
} from "@/hooks/useEntries";
import { useFeeds } from "@/hooks/useFeeds";
import { useFolders } from "@/hooks/useFolders";
import { useMasonryColumn } from "@/hooks/useMasonryColumn";
import { useSwipeGesture } from "@/hooks/useSwipeGesture";
import {
  selectionToParams,
  isStarredSelection,
  isStarredAll,
  type SelectionType,
} from "@/hooks/useSelection";
import { flattenUniqueEntries } from "@/lib/entry-pagination";
import { entriesFirstPageSize, entriesInfiniteQueryKey } from "@/lib/entries-query-key";
import { syncEntriesHeadOnActivate } from "@/lib/entries-head-sync";
import { queryClient } from "@/lib/queryClient";
import { computeFolderSubtreeUnread } from "@/lib/folder-tree";
import { cn } from "@/lib/utils";
import { useImageDimensionsStore } from "@/stores/image-dimensions-store";
import { SelectableEntryRow } from "@/components/entry-list/SelectableEntryRow";
import { PictureItem } from "./PictureItem";
import { PictureHoverList } from "@/components/picture-hover/PictureHoverList";
import { useAISettings } from "@/hooks/useAISettings";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { useListTitleTranslations } from "@/hooks/useListTitleTranslations";
import { useScrollToTop } from "@/hooks/useScrollToTop";
import { useMasonryScrollMarkRead } from "./useMasonryScrollMarkRead";
import {
  getEntryCardDecorationState,
  useEntryCardDecorations,
} from "@/plugins/entry-card-decorations";
import {
  useUISettingKey,
  useUISettingActions,
  resolvePictureLayout,
  resolveExperimentalLayoutVisibility,
} from "@/hooks/useUISettings";
import {
  getEntryImageSourceVariants,
  type EntryImageSourceVariants,
} from "@/lib/extract-images";
import { getProxiedImageUrl } from "@/lib/image-proxy";
import { EntryListHeader } from "@/components/entry-list/EntryListHeader";
import { MobileDocumentHeader } from "@/components/layout/MobileDocumentHeader";
import { MobilePullToRefresh } from "@/components/mobile/MobilePullToRefresh";
import { shouldWaitForScrollBeforeNextPage,
  useEntryListScrollSurface } from "@/components/entry-list/scroll-surface";
import { useViewRefresh } from "@/hooks/useViewRefresh";
import type { LightboxGalleryItem } from "@/stores/lightbox-store";
import type { ContentType, Entry, Feed } from "@/types/api";

interface PictureMasonryProps {
  selection: SelectionType;
  contentType: ContentType;
  unreadOnly: boolean;
  onToggleUnreadOnly: () => void;
  onMarkAllRead: () => void;
  /** 第二栏顶栏的星标切换（与第一栏「星标」入口同义） */
  onToggleStarred?: () => void;
  isMobile?: boolean;
  /** 移动端详情打开时关闭下拉刷新，避免详情里的手势误触发列表刷新 */
  isActive?: boolean;
  onMenuClick?: () => void;
  isTablet?: boolean;
  onToggleSidebar?: () => void;
  sidebarVisible?: boolean;
  /** 52-4：点格子里的「源名 / 图标」→ 第一栏选中该订阅 */
  onSelectFeedFromEntry?: (feedId: string) => void;
  /** 52-4：这次跳来自某个订阅时，列表头出「返回」 */
  feedJumpBackHref?: string | null;
  onBackFromFeedJump?: () => void;
  /** 移动端顶栏搜索入口（App 打开 SearchModal）；不传不渲染 */
  onSearchClick?: () => void;
}

interface MasonryItem {
  entry: Entry;
  feed?: Feed;
  /** 这一格展示的原图（未代理，交给 PictureItem 再拼代理地址）；缺省 = entry.thumbnailUrl */
  imageUrl?: string;
  /** 这一格对应条目图集里的下标（点击开灯箱从这张开始） */
  imageIndex: number;
  /** 多图叠加开启且条目多图时 = 图片张数（渲染叠层 + 张数角标） */
  stackCount?: number;
  /** 条目的全部图片（代理后，顺序与灯箱一致）：透传给 PictureItem，避免逐格重复解析正文 */
  images?: string[];
  /** 这一格是条目的第几张图（多图叠加关闭时一条目占多格）：供滚动标已读按格记账 */
  tileIndex: number;
  /** 条目的总格数（多图叠加开启/单图为 1，关闭时为图片张数） */
  tileCount: number;
}

/**
 * VirtuosoMasonry 只在首次挂载时发布 ItemContent 闭包，之后只更新 data / context。
 * 会随分页、订阅数据变化的渲染参数必须走 context（或 data），不能从 ItemContent
 * 闭包里直接读，否则翻页后挂载的格子仍用首屏快照（灯箱 gallery 缺后续页）。
 */
interface MasonryItemContext {
  gallery: LightboxGalleryItem[];
  onSelectFeedFromEntry?: (feedId: string) => void;
}

interface EntrySourceCacheEntry {
  thumbnailUrl?: string;
  articleUrl?: string;
  /** 正文摘要（长度+首尾片段）：不常驻全文，又能识别正文变化 */
  contentKey: string;
  variants: EntryImageSourceVariants;
}

/**
 * 单条目图片解析缓存（模块级，按条目字段比对）：
 * 标已读等乐观更新会换 entries 数组/条目对象，但正文没变时不用重新 DOMParser
 * （图片视图列表返回全文，逐条解析成本不低）。字段一变自动重算；
 * 只存解析出的图片地址、不存正文全文，并设上限防长时间浏览常驻内存。
 */
const entrySourceCache = new Map<string, EntrySourceCacheEntry>();
const ENTRY_SOURCE_CACHE_LIMIT = 500;

function getEntryContentKey(content?: string): string {
  if (!content) return "";
  if (content.length <= 160) return content;
  return `${content.length}:${content.slice(0, 80)}:${content.slice(-80)}`;
}

function getCachedEntryImageSources(entry: Entry): EntryImageSourceVariants {
  const thumbnailUrl = entry.thumbnailUrl ?? undefined;
  const articleUrl = entry.url ?? undefined;
  const content = entry.content ?? undefined;
  const contentKey = getEntryContentKey(content);
  const cached = entrySourceCache.get(entry.id);
  if (
    cached &&
    cached.thumbnailUrl === thumbnailUrl &&
    cached.articleUrl === articleUrl &&
    cached.contentKey === contentKey
  ) {
    return cached.variants;
  }
  const variants = getEntryImageSourceVariants(
    thumbnailUrl,
    content,
    articleUrl,
  );
  if (cached) entrySourceCache.delete(entry.id);
  entrySourceCache.set(entry.id, {
    thumbnailUrl,
    articleUrl,
    contentKey,
    variants,
  });
  while (entrySourceCache.size > ENTRY_SOURCE_CACHE_LIMIT) {
    const oldest = entrySourceCache.keys().next().value;
    if (oldest === undefined) break;
    entrySourceCache.delete(oldest);
  }
  return variants;
}

function getSelectionKey(selection: SelectionType): string {
  switch (selection.type) {
    case "feed":
      return selection.feedId;
    case "folder":
      return selection.folderId;
    case "all":
    case "favorites":
      return selection.type;
  }
}

function findScrollableElement(root: HTMLElement | null): HTMLElement | null {
  if (!root) return null;

  const candidates = [
    root,
    ...Array.from(root.querySelectorAll<HTMLElement>("*")),
  ];
  return (
    candidates.find((element) => {
      const { overflowY } = getComputedStyle(element);
      return overflowY === "auto" || overflowY === "scroll";
    }) ?? null
  );
}

export function PictureMasonry({
  selection,
  contentType,
  unreadOnly,
  onToggleUnreadOnly,
  onMarkAllRead,
  onToggleStarred,
  isMobile,
  isActive = true,
  onMenuClick,
  isTablet,
  onToggleSidebar,
  sidebarVisible,
  onSelectFeedFromEntry,
  feedJumpBackHref,
  onBackFromFeedJump,
  onSearchClick,
}: PictureMasonryProps) {
  const { t } = useTranslation();
  const params = selectionToParams(selection, contentType);
  const starred = isStarredSelection(selection);
  const starredAll = isStarredAll(selection);
  const wrapperRef = useRef<HTMLDivElement>(null);
  const headerRef = useRef<HTMLDivElement>(null);
  const scrollContainerRef = useRef<HTMLDivElement>(null);
  const scrollElementRef = useRef<HTMLElement>(null);
  const [internalScroller, setInternalScroller] = useState<HTMLElement | null>(
    null,
  );
  const usesDocumentScroll = Boolean(isMobile);
  const scrollElement = usesDocumentScroll
    ? document.documentElement
    : internalScroller;
  const scrollSurface = useEntryListScrollSurface({
    documentScroll: usesDocumentScroll,
    containerRef: scrollElementRef,
    headerRef,
  });
  const scrollToTop = useCallback(() => {
    scrollSurface.scrollTo(0, "smooth");
  }, [scrollSurface]);

  useScrollToTop(scrollToTop, "picture");

  // Swipe gesture: Right swipe opens sidebar (only on mobile)
  useSwipeGesture(wrapperRef, {
    onSwipeRight: () => onMenuClick?.(),
    enabledDirections: ["right"],
    threshold: 100,
    preventScroll: true,
    startFrom: { left: 32 },
    enabled: Boolean(isMobile && onMenuClick),
  });

  // 图片视图排布：网格档一律按原图比例（原先的「正方格」样式已按用户要求删除）
  const pictureLayout = useUISettingKey("pictureLayout");
  // 档位收敛为两档（grid / hover）；旧 wall / masonry 等脏值由 resolvePictureLayout 归一为 grid
  const resolvedLayout: "grid" | "hover" =
    resolvePictureLayout(pictureLayout);
  /** 多图叠加（默认开）：网格档下 开 = 多图条目叠成一摞；关 = 每条图片逐张铺开 */
  const pictureMultiStack = useUISettingKey("pictureMultiStack");
  /** 第三档：hover-img（复用 obsidianui 组件），走普通列表而不是瀑布流虚拟滚动 */
  const isHover = resolvedLayout === "hover";
  /** 28-6：顶栏那颗档位切换（用户要求图片视图也加一个，两档循环） */
  const { setPictureLayout } = useUISettingActions();
  /** 28-7a：悬停大图档的尺寸预设（行高 / 浮块大小，用户要求可设置） */
  const hoverRowHeight = useUISettingKey("hoverRowHeight");
  const hoverImageSize = useUISettingKey("hoverImageSize");
  /**
   * 实验布局批：图片可切换档位（按实验可见性过滤）。
   * 常规只有「网格」；hover 是实验档，仅当实验入口可见（或当前正选中它）才出现在循环里。
   * 若只剩网格一档 → 顶栏不渲染切换按钮（EntryListHeader 据 order.length>1 判断）。
   * 注意：已选中的实验布局仍照常渲染（这里只影响「入口」与循环，不影响 resolvedLayout）。
   */
  const expVisibility = resolveExperimentalLayoutVisibility({
    experimentalFeaturesEnabled: useUISettingKey("experimentalFeaturesEnabled"),
    experimentalPictureHover: useUISettingKey("experimentalPictureHover"),
    experimentalArticleRows: useUISettingKey("experimentalArticleRows"),
  });
  // 实验布局批：图片可切换档位严格按实验可见性生成（关闭即隐藏，不因当前正选中而泄漏）。
  // 常规只有「网格」；hover 仅在对应实验开关打开时进入循环。
  // 已选中的实验布局仍照常渲染——入口隐藏不影响 resolvedLayout。
  const showPictureHover = expVisibility.pictureHover;
  const pictureLayoutOrder = useMemo<Array<"grid" | "hover">>(() => {
    const order: Array<"grid" | "hover"> = ["grid"];
    if (showPictureHover) order.push("hover");
    return order;
  }, [showPictureHover]);
  const handleTogglePictureLayout = useCallback(() => {
    // 在「可见档位」里循环（网格 → 悬停大图 → 网格）。
    // 实验布局批：hover 未启用时循环里只有一档；只剩一档则不切。
    const idx = Math.max(
      0,
      pictureLayoutOrder.findIndex((l) => l === resolvedLayout),
    );
    const next =
      pictureLayoutOrder[(idx + 1) % pictureLayoutOrder.length] ?? "grid";
    setPictureLayout(next);
  }, [pictureLayoutOrder, resolvedLayout, setPictureLayout]);
  const { currentColumn, isReady } = useMasonryColumn(
    isMobile,
    scrollContainerRef,
  );
  const loadFromDB = useImageDimensionsStore((state) => state.loadFromDB);
  const clearFailed = useImageDimensionsStore((state) => state.clearFailed);

  const { data: feeds = [] } = useFeeds();
  const { data: folders = [] } = useFolders();
  const { onRefresh, isRefreshing, refreshTotal, refreshCompleted } =
    useViewRefresh(selection, contentType);
  const { data: unreadCounts } = useUnreadCounts();
  const entriesListParams = {
    ...params,
    unreadOnly: starred ? false : unreadOnly,
    hasThumbnail: true,
    ...(starred ? { includeMuted: true } : {}),
  };
  const entriesListKey = JSON.stringify(
    entriesInfiniteQueryKey(entriesListParams),
  );
  // 切回缓存的列表时（staleTime 内不会自动重拉）补一次刷新后的头部同步
  useEffect(() => {
    void syncEntriesHeadOnActivate(queryClient, contentType);
  }, [entriesListKey, contentType]);
  // 等瀑布流列数测量完成再发首屏查询，避免首次请求用默认列数估算后多发/少发。
  const { data, fetchNextPage, hasNextPage, isFetchingNextPage, isLoading } =
    useEntriesInfinite(entriesListParams, isReady, {
      firstPageSize: entriesFirstPageSize(contentType, {
        pictureColumns: currentColumn,
      }),
    });
  useRegisterMobileEntryList(entriesListParams);
  // 星标态未读数：按当前星标列表口径取（全局全部星标不带范围），不能拿订阅未读之和。
  const { data: starredUnreadCountData } = useEntryCount(
    starred
      ? starredAll
        ? { starredOnly: true, includeMuted: true, unreadOnly: true, hasThumbnail: true }
        : { ...params, unreadOnly: true, includeMuted: true, hasThumbnail: true }
      : params,
    isActive && starred,
  );
  // 星标按钮数量徽标：按当前条目列表口径 + starredOnly/includeMuted/unreadOnly=false。
  const { data: starredBadgeCountData } = useEntryCount(
    starred
      ? starredAll
        ? { starredOnly: true, includeMuted: true, unreadOnly: false, hasThumbnail: true }
        : { ...params, unreadOnly: false, includeMuted: true, hasThumbnail: true }
      : { ...params, starredOnly: true, includeMuted: true, unreadOnly: false, hasThumbnail: true },
    isActive,
  );
  const starredBadgeCount = starredBadgeCountData?.count ?? 0;
  // 标题译文：目标语言取 AI 设置的摘要语言，自动翻译开关取全局 AI 设置
  const { data: aiSettings } = useAISettings();
  const targetLanguage = aiSettings?.summaryLanguage ?? "zh-CN";
  // 图片视图的「已读判定」（设置 → 外观 → 按视图 → 图片）
  const { resolveFor: resolveScrollRead } = useReadDecisionSetting();
  const scrollReadEnabled = resolveScrollRead("picture");

  const feedsMap = useMemo(() => {
    const map = new Map<string, Feed>();
    for (const feed of feeds) {
      map.set(feed.id, feed);
    }
    return map;
  }, [feeds]);

  const foldersMap = useMemo(() => {
    const map = new Map<string, { name: string }>();
    for (const folder of folders) {
      map.set(folder.id, folder);
    }
    return map;
  }, [folders]);

  const entries = useMemo(() => flattenUniqueEntries(data?.pages), [data]);

  /** 只对网格档（VirtuosoMasonry）生效：悬停大图档仍按「一条目一项」 */
  const stackMultiImage =
    resolvedLayout === "grid" && pictureMultiStack !== false;

  /**
   * 每个条目的两套原始图片地址（缩略图优先 / 原图优先）：只在网格档算，
   * 悬停大图档由对应组件自己铺图，这里不白解析正文。
   * - sources.thumbnailFirst：叠加卡封面用（保留缩略图，不放大格子里的小图流量）；
   * - sources.preferOriginal：逐张展开与灯箱画廊用（同图有原图变体时取原图）。
   * 按条目缓存：标已读等乐观更新换了条目对象、正文没变时直接复用上次解析结果。
   */
  const entrySources = useMemo(() => {
    const map = new Map<string, EntryImageSourceVariants>();
    if (resolvedLayout !== "grid") return map;
    for (const entry of entries) {
      map.set(entry.id, getCachedEntryImageSources(entry));
    }
    return map;
  }, [entries, resolvedLayout]);

  /**
   * 每个条目的全部图片（代理后 URL，顺序与灯箱一致，原图优先）：
   * 与 entrySources 同源只算一次，供瀑布流格子（多图叠加关闭时每格复用同一份）
   * 与灯箱画廊共用。
   */
  const entryImages = useMemo(() => {
    const map = new Map<string, string[]>();
    if (resolvedLayout !== "grid") return map;
    for (const entry of entries) {
      const variants = entrySources.get(entry.id);
      if (!variants) continue;
      map.set(
        entry.id,
        variants.preferOriginal.map((src) =>
          getProxiedImageUrl(src, entry.url ?? undefined),
        ),
      );
    }
    return map;
  }, [entries, entrySources, resolvedLayout]);

  const filterKey = useMemo(
    () => `${getSelectionKey(selection)}-${unreadOnly}`,
    [selection, unreadOnly],
  );
  /** VirtuosoMasonry 重建键：这些输入变化必须整体重挂载，见渲染处注释 */
  const virtuosoKey = `${filterKey}-${resolvedLayout}-${stackMultiImage ? "stack" : "flat"}`;

  /**
   * 图片视图标题翻译：挂上列表标题批量翻译钩子。
   * - resetKey 复用「换筛选清滚动」同一个 filterKey，换列表即取消上一轮；
   * - containerRef 传 scrollContainerRef：这一层 wrapper 是可视裁剪盒（高度 = 可视区），
   *   钩子用它作「扫哪些 `[data-entry-id]`」的查询根，不把它当 IntersectionObserver root
   *   （根仍是视口，rootMargin 200px），桌面 Virtuoso 内部滚动时仍然准；
   * - 虚拟瀑布流滚动中新挂的卡片由钩子内的 MutationObserver 补进观察集合。
   */
  useListTitleTranslations({
    entries,
    feedsById: feedsMap,
    autoTranslate: aiSettings?.autoTranslate ?? false,
    targetLanguage,
    enabled: true,
    resetKey: filterKey,
    poolKey: "picture",
    containerRef: scrollContainerRef,
  });

  // Clear failed images on mount and when filter context changes,
  // giving images a fresh chance to load (failures are often transient)
  useEffect(() => {
    clearFailed();
  }, [filterKey, clearFailed]);

  const items: MasonryItem[] = useMemo(() => {
    const next: MasonryItem[] = [];
    for (const entry of entries) {
      const feed = feedsMap.get(entry.feedId);
      // 悬停大图：保持一条目一项（由对应组件自己铺全部图片）
      if (resolvedLayout !== "grid") {
        next.push({
          entry,
          feed,
          imageIndex: 0,
          tileIndex: 0,
          tileCount: 1,
        });
        continue;
      }
      const variants = entrySources.get(entry.id);
      const coverSources = variants?.thumbnailFirst ?? [];
      const tileSources = variants?.preferOriginal ?? [];
      if (stackMultiImage) {
        // 多图叠加开：一条目一格，多图叠成一摞（封面保留缩略图）
        next.push({
          entry,
          feed,
          imageUrl: coverSources[0],
          imageIndex: 0,
          stackCount: coverSources.length > 1 ? coverSources.length : undefined,
          images: entryImages.get(entry.id) ?? [],
          tileIndex: 0,
          tileCount: 1,
        });
        continue;
      }
      // 多图叠加关：条目的每张图片单独占一格（与灯箱同序、原图优先）
      if (tileSources.length === 0) {
        next.push({
          entry,
          feed,
          imageIndex: 0,
          images: [],
          tileIndex: 0,
          tileCount: 1,
        });
        continue;
      }
      const images = entryImages.get(entry.id) ?? [];
      tileSources.forEach((src, index) => {
        next.push({
          entry,
          feed,
          imageUrl: src,
          imageIndex: index,
          images,
          tileIndex: index,
          tileCount: tileSources.length,
        });
      });
    }
    return next;
  }, [entries, feedsMap, entrySources, entryImages, resolvedLayout, stackMultiImage]);

  // Load cached dimensions from IndexedDB（包含多图展开后的正文图片）
  useEffect(() => {
    const srcs = items
      .map((item) => item.imageUrl)
      .filter((url): url is string => !!url);
    if (srcs.length > 0) {
      loadFromDB(srcs);
    }
  }, [items, loadFromDB]);

  const shouldSkipScrollRead = useCallback(
    (entry: Entry) => getEntryCardDecorationState(entry.id) !== "clear",
    [],
  );

  /**
   * 灯箱画廊：把「当前已加载的条目」按顺序交给灯箱，这样左右箭头能跨条目走
   * （用户 2026-09-17 要求：同条目内先切图，切到头跳到下一条目并给简洁提示）。
   */
  const gallery = useMemo(
    () =>
      entries
        .map((entry) => {
          const feed = feedsMap.get(entry.feedId);
          const images = entryImages.get(entry.id) ?? [];
          return { entry, feed, images };
        })
        .filter((item) => item.images.length > 0),
    [entries, feedsMap, entryImages],
  );

  const masonryContext = useMemo<MasonryItemContext>(
    () => ({ gallery, onSelectFeedFromEntry }),
    [gallery, onSelectFeedFromEntry],
  );

  const MasonryItemContent = useCallback(
    ({
      data: item,
      context,
    }: {
      data: MasonryItem;
      context: MasonryItemContext;
    }) => {
      if (!item?.entry) return null;
      return (
        <div
          data-entry-id={item.entry.id}
          data-entry-tile-index={item.tileIndex}
          data-entry-tile-count={item.tileCount}
        >
          <SelectableEntryRow entry={item.entry} checkboxClassName="ml-1 mt-2">
            <PictureItem
              entry={item.entry}
              feed={item.feed}
              imageUrl={item.imageUrl}
              imageIndex={item.imageIndex}
              stackCount={item.stackCount}
              images={item.images}
              gallery={context?.gallery}
              onSelectFeedFromEntry={context?.onSelectFeedFromEntry}
            />
          </SelectableEntryRow>
        </div>
      );
    },
    [],
  );

  // Reset before passive scroll effects can inspect a previous view's position.
  useLayoutEffect(() => {
    if (!scrollElement) return;
    scrollSurface.scrollTo(0);
  }, [filterKey, scrollElement, scrollSurface]);

  // Virtuoso creates its own scroller on desktop and uses the document on mobile.
  useEffect(() => {
    const wrapper = scrollContainerRef.current;
    if (!wrapper || !isReady) return;

    const handleScroll = () => {
      if (
        shouldWaitForScrollBeforeNextPage(
          scrollSurface,
          data?.pages.length ?? 0,
        )
      ) {
        return;
      }
      if (
        scrollSurface.getDistanceToBottom() < 300 &&
        hasNextPage &&
        !isFetchingNextPage
      ) {
        fetchNextPage();
      }
    };

    if (usesDocumentScroll) {
      const unsubscribe = scrollSurface.subscribe(handleScroll);
      handleScroll();
      return unsubscribe;
    }

    let internalScroller: HTMLElement | null = null;
    let observer: MutationObserver | null = null;
    let initialCheckFrame: number | null = null;

    // 桌面端容器不会像移动端文档滚动那样在挂载时自动触发 scroll；首屏小页
    // 若没撑满视口（不可滚动，也就没有滚动事件），需要主动检查一次续页。
    const scheduleInitialCheck = () => {
      if (initialCheckFrame !== null) return;
      initialCheckFrame = requestAnimationFrame(() => {
        initialCheckFrame = null;
        handleScroll();
      });
    };

    const setupScrollListener = () => {
      const nextScroller = findScrollableElement(wrapper);
      if (!nextScroller || nextScroller === internalScroller) {
        return Boolean(internalScroller);
      }

      internalScroller?.removeEventListener("scroll", handleScroll);
      internalScroller = nextScroller;
      scrollElementRef.current = nextScroller;
      setInternalScroller(nextScroller);
      nextScroller.addEventListener("scroll", handleScroll, { passive: true });
      scheduleInitialCheck();
      return true;
    };

    if (!setupScrollListener()) {
      observer = new MutationObserver(() => {
        if (setupScrollListener() && observer) {
          observer.disconnect();
          observer = null;
        }
      });
      observer.observe(wrapper, { childList: true, subtree: true });
    } else {
      scheduleInitialCheck();
    }

    return () => {
      observer?.disconnect();
      if (initialCheckFrame !== null) {
        cancelAnimationFrame(initialCheckFrame);
      }
      internalScroller?.removeEventListener("scroll", handleScroll);
      scrollElementRef.current = null;
      setInternalScroller((current) =>
        current === internalScroller ? null : current,
      );
    };
  }, [
    data?.pages.length,
    fetchNextPage,
    filterKey,
    hasNextPage,
    isFetchingNextPage,
    isReady,
    scrollSurface,
    usesDocumentScroll,
    virtuosoKey,
  ]);

  const { endPaddingHeight: scrollReadEndPaddingHeight } =
    useMasonryScrollMarkRead({
      scrollElement,
      scrollSurface,
      entries,
      enabled: scrollReadEnabled,
      unreadOnly,
      hasNextPage: Boolean(hasNextPage),
      resetKey: `${filterKey}\u0000${scrollReadEnabled}`,
      shouldSkipEntry: shouldSkipScrollRead,
    });
  const title = useMemo(() => {
    switch (selection.type) {
      case "all":
        return t("entry_list.all_pictures");
      case "feed":
        return feedsMap.get(selection.feedId)?.title || t("entry_list.feed");
      case "folder":
        return (
          foldersMap.get(selection.folderId)?.name || t("entry_list.folder")
        );
      case "favorites":
        return t("favorites.title");
    }
  }, [selection, feedsMap, foldersMap, t]);

  const unreadCount = useMemo(() => {
    if (starred) return starredUnreadCountData?.count ?? 0;
    if (!unreadCounts) return 0;
    const counts = unreadCounts.counts;
    switch (selection.type) {
      case "all":
        return feeds
          .filter((f) => f.type === contentType)
          .reduce((sum, f) => sum + (counts[f.id] ?? 0), 0);
      case "feed":
        return counts[selection.feedId] ?? 0;
      case "folder":
        return computeFolderSubtreeUnread(
          folders,
          feeds,
          counts,
          selection.folderId,
          contentType,
        );
      case "favorites":
        return 0;
    }
  }, [
    unreadCounts,
    selection,
    feeds,
    folders,
    contentType,
    starred,
    starredUnreadCountData,
  ]);

  // 实验布局批：当前正用着已停用的实验布局 —— 保留渲染，但给一条「切回常规」逃生条
  const disabledExperimentNotice =
    resolvedLayout === "hover" && !expVisibility.pictureHover;

  return (
    <div
      ref={wrapperRef}
      className={cn(
        usesDocumentScroll ? "min-h-[var(--app-dvh)]" : "flex h-full flex-col",
      )}
    >
      <MobileDocumentHeader
        enabled={usesDocumentScroll}
        headerRef={headerRef}
        testId="picture-masonry-header"
      >
        <EntryListHeader
          title={title}
          onBackFromFeedJump={feedJumpBackHref ? onBackFromFeedJump : undefined}
          unreadCount={unreadCount}
          starredActive={starred}
          starredCount={starredBadgeCount}
          onToggleStarred={onToggleStarred}
          unreadOnly={starred ? false : unreadOnly}
          showUnreadToggle={!starred}
          onToggleUnreadOnly={onToggleUnreadOnly}
          onMarkAllRead={onMarkAllRead}
          scrollToTopScope="picture"
          onRefresh={onRefresh}
          isRefreshing={isRefreshing}
          refreshTotal={refreshTotal}
          refreshCompleted={refreshCompleted}
          isMobile={isMobile}
          onMenuClick={onMenuClick}
          isTablet={isTablet}
          onToggleSidebar={onToggleSidebar}
          sidebarVisible={sidebarVisible}
          pictureLayout={resolvedLayout}
          onTogglePictureLayout={handleTogglePictureLayout}
          pictureLayoutOrder={pictureLayoutOrder}
          onSearchClick={onSearchClick}
          entryView={contentType}
        />
      </MobileDocumentHeader>

      <MobilePullToRefresh
        enabled={Boolean(usesDocumentScroll && isActive)}
        isRefreshing={isRefreshing}
        onRefresh={onRefresh}
        progressTotal={isRefreshing ? refreshTotal : 0}
        progressCompleted={refreshCompleted}
      />

      {disabledExperimentNotice && (
        <div className="mx-4 mt-3 flex items-center justify-between gap-3 rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-sm text-amber-700 dark:text-amber-300">
          <span>{t("appearance_view.experimental_disabled_hint")}</span>
          <button
            type="button"
            onClick={() => setPictureLayout("grid")}
            className="shrink-0 rounded-md px-2 py-1 font-medium underline underline-offset-2 hover:bg-amber-500/15"
          >
            {t("appearance_view.switch_to_regular")}
          </button>
        </div>
      )}

      <div
        ref={scrollContainerRef}
        className={cn(
          "[overflow-anchor:none]",
          usesDocumentScroll
            ? "min-h-[calc(var(--app-dvh)-3.5rem)]"
            : "min-h-0 flex-1 overflow-hidden",
        )}
      >
        {isLoading ? (
          <div
            className={cn("p-4", !usesDocumentScroll && "h-full overflow-auto")}
          >
            <MasonrySkeleton />
          </div>
        ) : entries.length === 0 ? (
          <div
            className={cn(
              "flex flex-col p-4",
              usesDocumentScroll
                ? "min-h-[calc(var(--app-dvh)-2.75rem-3.5rem)]"
                : "h-full overflow-auto",
            )}
          >
            <EmptyState />
          </div>
        ) : isReady && isHover ? (
          <div className={cn("p-4", !usesDocumentScroll && "h-full overflow-auto")}>
            <PictureHoverProtectedList
              items={items}
              rowHeight={hoverRowHeight}
              imageSize={hoverImageSize}
              onSelectFeedFromEntry={onSelectFeedFromEntry}
            />
          </div>
        ) : isReady ? (
          /* key 里必须带上布局与叠加开关：VirtuosoMasonry 只在 data / columnCount 这类输入变化时
             重建内部项，换 ItemContent（新的 useCallback）它不理会 —— 表现为改了开关后
             已挂载的卡片不变，必须刷新整页才生效。带上即强制重建。 */
          <VirtuosoMasonry
            key={virtuosoKey}
            data={items}
            context={masonryContext}
            columnCount={currentColumn}
            ItemContent={MasonryItemContent}
            useWindowScroll={usesDocumentScroll}
            className={cn("p-4", !usesDocumentScroll && "h-full")}
            style={{ paddingBottom: scrollReadEndPaddingHeight || undefined }}
          />
        ) : null}
        {isFetchingNextPage && <LoadingMore />}
      </div>
    </div>
  );
}

/**
 * 图片视图 · hover 大图档的内容保护容器。
 *
 * 这一档会把条目标题与正文原图直接铺出来（PictureHoverList 不做模糊），因此：
 * - 先为这一批条目批量订阅装饰状态（`entry.card.decorate`），不能只读同步缓存，
 *   否则从未订阅过的条目永远停在 `unknown`，R18 条目会原样清晰露出；
 * - 只渲染明确为 `clear` 的条目：`unknown`（取回前）与 `blur` 都不进 HoverImg，
 *   避免请求返回前闪一下清晰原图/标题；
 * - 仅把 `blur` 条数记入顶部提示，`unknown` 不计入隐藏数量。
 */
function PictureHoverProtectedList({
  items,
  rowHeight,
  imageSize,
  onSelectFeedFromEntry,
}: {
  items: MasonryItem[];
  rowHeight?: "compact" | "comfortable";
  imageSize?: "small" | "large";
  onSelectFeedFromEntry?: (feedId: string) => void;
}) {
  const { t } = useTranslation();
  const entryIds = useMemo(
    () => items.map((it) => String(it.entry.id)),
    [items],
  );
  const decorationStates = useEntryCardDecorations(entryIds);
  const clearItems = useMemo(
    () =>
      items.filter(
        (it) => decorationStates.get(String(it.entry.id)) === "clear",
      ),
    [items, decorationStates],
  );
  const hiddenCount = useMemo(
    () =>
      items.reduce(
        (count, it) =>
          count + (decorationStates.get(String(it.entry.id)) === "blur" ? 1 : 0),
        0,
      ),
    [items, decorationStates],
  );

  if (items.length > 0 && clearItems.length === 0 && hiddenCount === 0) {
    // 装饰状态尚未取回：先不渲染任何条目，避免清晰原图/标题闪现
    return null;
  }

  return (
    <>
      {hiddenCount > 0 && (
        <div className="mb-3 flex items-center gap-3 rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-sm text-amber-700 dark:text-amber-300">
          <span>{t("appearance_view.picture_hover_hidden_count")}</span>
        </div>
      )}
      <PictureHoverList
        items={clearItems}
        rowHeight={rowHeight}
        imageSize={imageSize}
        onSelectFeedFromEntry={onSelectFeedFromEntry}
      />
    </>
  );
}

function MasonrySkeleton() {
  return (
    <div className="grid grid-cols-2 gap-2 sm:grid-cols-3 sm:gap-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6">
      {Array.from({ length: 12 }, (_, i) => (
        <div key={i} className="animate-pulse">
          <div className="bg-secondary" style={{ height: 150 + (i % 3) * 50 }} />
          <div className="mt-2 flex items-center gap-2">
            <div className="size-4 rounded bg-secondary" />
            <div className="h-3 w-20 rounded bg-secondary" />
          </div>
        </div>
      ))}
    </div>
  );
}

function EmptyState() {
  const { t } = useTranslation();
  return (
    <div className="flex h-full w-full flex-1 flex-col items-center justify-center gap-2 text-muted-foreground opacity-60">
      <ImageOff className="size-16" strokeWidth={1.5} />
      <p className="text-sm">{t("entry_list.no_pictures")}</p>
    </div>
  );
}

function LoadingMore() {
  return (
    <div className="flex items-center justify-center py-8">
      <svg
        className="size-5 animate-spin text-muted-foreground"
        fill="none"
        viewBox="0 0 24 24"
      >
        <circle
          className="opacity-25"
          cx="12"
          cy="12"
          r="10"
          stroke="currentColor"
          strokeWidth="4"
        />
        <path
          className="opacity-75"
          fill="currentColor"
          d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"
        />
      </svg>
    </div>
  );
}
