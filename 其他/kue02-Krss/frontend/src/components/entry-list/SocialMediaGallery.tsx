import { memo, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useShallow } from "zustand/react/shallow";
import { cn } from "@/lib/utils";
import { getProxiedImageUrl } from "@/lib/image-proxy";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import {
  computeSingleBox,
  gridColumns,
  isSameRatio,
  rowItemWidth,
  type ContentMedia,
} from "@/lib/extract-content-media";
import type { ImageDimension } from "@/lib/image-dimensions-db";
import {
  isRecoverableProxyUrl,
  renewProxyCookie,
  withProxyCacheBust,
} from "@/lib/proxy-image-recovery";
import { useImageDimensionsStore } from "@/stores/image-dimensions-store";
import { useInView } from "@/hooks/useInView";

/**
 * 社交媒体视图的图片区（第四十二批 · §2.40）。
 *
 * 解决的是「一张图也显示不清楚」：原来写死 `size-28 object-cover`
 * （112×112 正方形），2048×570 的横图被压成一条细带、940×1474 的竖图被
 * 裁掉上下。这里按原图比例算盒子（Folo 的 `MediaGallery` 口径）。
 *
 * 三条排版分支（与 Folo `media-gallery.tsx` 同）：
 *  - **同比例 → 横排** `flex + overflow-x-auto`：1 张满宽 / 2 张半宽 / 3+ 张 1/3 宽，
 *    每张高度按自己的真实比例算。超过 3 张**全给**（原实现 `slice(0,3)` 会丢图）。
 *  - **比例不一致 → grid**：2~4 张两列、5+ 三列。
 *  - **单图封顶**：高度超 `2/3 屏高` 时按高度反算宽度、两侧留边，**零裁切**。
 *
 * 与 Folo 的两处**故意不同**（用户 2026-10-08 拍板「先按推荐的来，对齐 Folo 以后再说」）：
 *  1. **grid 每格用 `object-contain` 而非 Folo 的 `object-cover`** —— 零裁切。
 *     实测库里 23 条混合比例的条目，`cover` 会把 1316×980 那张上下共裁 28%。
 *  2. 尺寸第一级（Folo 服务端入库解析）krss 没有，走「store 缓存 → onLoad 实测」，
 *     无尺寸时先按 3:4 占位。这是 Folo `Media.tsx:245` 的同一条路。
 *
 * store 的 key 是**原始 URL**（`media.src`），与 `PictureItem.tsx` 用的
 * `entry.thumbnailUrl` 同一侧 —— 见 `extract-content-media.ts` 顶部注释。
 */

/** 首屏占位比例（与图片视图 `PictureItem.tsx` 的 `DEFAULT_RATIO` 同值） */
const DEFAULT_RATIO = 3 / 4;
/** Folo 单图上限：`window.innerHeight * 2/3`（`media-gallery.tsx:59`） */
const SINGLE_MAX_HEIGHT_RATIO = 2 / 3;
/** 容器宽还没量到时的兜底（社交卡片内容区 ≈ 600px） */
const FALLBACK_CONTAINER_WIDTH = 600;
const FALLBACK_VIEWPORT_HEIGHT = 900;

/**
 * 已经问过 IndexedDB 的 src。组件随虚拟列表反复挂载/卸载，滚动回同一段时
 * 不必每次重读同一批图；尺寸后来由 `onLoad` 写进 store，仍然实时生效。
 */
const dbRequestedSrcs = new Set<string>();
const DB_REQUESTED_SRC_LIMIT = 2048;

export interface SocialMediaGalleryProps {
  media: ContentMedia[];
  /** 条目地址：作图片代理的 referer */
  articleUrl?: string;
  /** 点图开大图查看器，参数是代理后的 URL 列表与被点的那张下标 */
  onOpenImage?: (urls: string[], index: number) => void;
  className?: string;
}

interface GalleryImageProps {
  item: ContentMedia;
  /** 代理后的 URL（给 `<img src>`） */
  proxied: string;
  /**
   * 横排分支的盒子宽高。grid 分支传 undefined —— 那里尺寸由 CSS
   * `aspect-square` 给，内容用 `object-contain` 落在中间。
   */
  box?: { width: number; height: number };
  onOpen?: () => void;
}

const GalleryImage = memo(function GalleryImage({
  item,
  proxied,
  box,
  onOpen,
}: GalleryImageProps) {
  const setDimension = useImageDimensionsStore((state) => state.setDimension);
  const markFailed = useImageDimensionsStore((state) => state.markFailed);
  const imgRef = useRef<HTMLImageElement | null>(null);
  const [recovered, setRecovered] = useState(false);
  const [failed, setFailed] = useState(false);

  const measure = useCallback(
    (img: HTMLImageElement) => {
      if (img.naturalWidth && img.naturalHeight) {
        setDimension(item.src, img.naturalWidth, img.naturalHeight);
      }
    },
    [item.src, setDimension],
  );

  /**
   * 浏览器缓存命中的图**不再触发 `load`**（直接 `complete = true`），
   * 只在 `onLoad` 里量尺寸的话，回访用户的这张图永远量不到 ⇒ 永远退回 3:4
   * 占位。挂载时补记一次（与 `PictureItem.tsx:62-69` 同一个坑、同一个修法）。
   */
  useEffect(() => {
    const img = imgRef.current;
    if (img?.complete) measure(img);
  }, [measure]);

  const handleError = useCallback(() => {
    // 24-4：代理 cookie 掉了先续期、再换个 URL 重载一次；仍失败才隐藏
    if (isRecoverableProxyUrl(proxied) && !recovered) {
      setRecovered(true);
      void renewProxyCookie();
      return;
    }
    markFailed(item.src);
    setFailed(true);
  }, [proxied, recovered, markFailed, item.src]);

  const src = useAuthedImageUrl(recovered ? withProxyCacheBust(proxied) : proxied);

  if (failed) return null;

  return (
    <button
      type="button"
      onClick={(event) => {
        // 点图只开大图查看器：不让点击冒泡到卡片根节点的 onClick，
        // 否则会连带 selectEntry、把正文推进详情（与正文内图片的
        // onClickCapture + stopPropagation 同一口径）。
        event.stopPropagation();
        onOpen?.();
      }}
      data-slot="social-media-gallery-item"
      className={cn(
        "relative shrink-0 cursor-zoom-in overflow-hidden rounded-lg bg-secondary",
        // grid 分支没有 inline 盒子 —— 尺寸交给 CSS aspect-square
        !box && "aspect-square w-full",
      )}
      style={box ? { width: box.width, height: box.height } : undefined}
      aria-label="查看大图"
    >
      <img
        ref={imgRef}
        src={src}
        alt=""
        loading="lazy"
        decoding="async"
        onLoad={(event) => measure(event.currentTarget)}
        onError={handleError}
        // 盒子就是原图比例（横排分支）或正方形（grid 分支），
        // 两种情况都用 contain：零裁切，不为正方形去切偏竖/偏横的图。
        className="size-full object-contain"
      />
    </button>
  );
});

export const SocialMediaGallery = memo(function SocialMediaGallery({
  media,
  articleUrl,
  onOpenImage,
  className,
}: SocialMediaGalleryProps) {
  const loadFromDB = useImageDimensionsStore((state) => state.loadFromDB);
  const containerRef = useRef<HTMLDivElement | null>(null);
  const [containerWidth, setContainerWidth] = useState(0);
  const [viewportHeight, setViewportHeight] = useState(0);

  /**
   * 懒挂载：只有滚到（或接近，rootMargin 900px）视口附近才真正算代理 URL、
   * 渲染 `<img>`。社交 tab 一次性挂几十条 × 多图时，这一层把 btoa 代理串 +
   * 图片节点从「初始化全算」推迟到「接近视口才算」。jsdom 无 IntersectionObserver
   * 时 useInView 直接返回 inView=true，既有测试照旧立即渲染。
   */
  const { ref: inViewRef, inView } = useInView<HTMLDivElement>("900px");

  /**
   * 外层容器在占位 ↔ 真实图片之间始终是同一个 DOM 节点（ResizeObserver 只在
   * 挂载时 observe 一次，节点不能换），所以把 containerRef 和 inViewRef 合并。
   */
  const setRootRef = useCallback(
    (node: HTMLDivElement | null) => {
      containerRef.current = node;
      inViewRef.current = node;
    },
    [inViewRef],
  );

  /**
   * 只订阅**本 gallery 自己** media 的尺寸 / 失败状态，而不是整张 dimensions 表。
   *
   * 原来 `state.dimensions` / `state.failedImages` 整体进订阅：社交 tab 里
   * 50 条 × 多图时，任何一张图量到尺寸（或任何一条有图加载失败）都会让所有
   * gallery 重渲染，叠上 `setDimension` 每次都新建整表 → O(N²)，是社交 tab
   * 切换卡顿的主因。这里用 `media` 的 src 列表生成 selector，`useShallow`
   * 比较结果：本 gallery 的 src 尺寸变了才重渲染，别条的变了自己收不到。
   */
  const mediaSrcs = useMemo(() => media.map((m) => m.src), [media]);

  const dimensionList = useImageDimensionsStore(
    useShallow((state) => mediaSrcs.map((src) => state.dimensions[src])),
  );
  const dimensionsBySrc = useMemo(() => {
    const map: Record<string, ImageDimension | undefined> = {};
    mediaSrcs.forEach((src, i) => {
      map[src] = dimensionList[i];
    });
    return map;
  }, [mediaSrcs, dimensionList]);

  const failedList = useImageDimensionsStore(
    useShallow((state) => mediaSrcs.map((src) => state.failedImages.has(src))),
  );

  const visible = useMemo(
    () => media.filter((_, i) => !failedList[i]),
    [media, failedList],
  );

  // 延迟到进入视口附近才构造代理 URL（getProxiedImageUrl 内含 btoa，量不小）
  const proxiedUrls = useMemo(
    () => (inView ? visible.map((m) => getProxiedImageUrl(m.src, articleUrl)) : []),
    [inView, visible, articleUrl],
  );

  /**
   * 先查 IndexedDB —— 上次量过的图同步命中，**首帧**就是正确高度，
   * 不经历「空占位 → 真实高度」的重排。key 用原始 URL（`media.src`）。
   *
   * 2026-11-30：不再等 `inView`。虚拟列表只挂视口附近十来行，
   * 提前读这一小批不会像「整份 entries 全挂」那样打爆 DB；而晚读的代价是
   * 行高先按占位算、进入 900px 预取区再撑高，虚拟列表的 `measureElement`
   * 随后修正总高度 —— 正是用户看到的「划着划着跳一下」的来源之一。
   */
  useEffect(() => {
    if (visible.length === 0) return;
    const pending = visible
      .map((m) => m.src)
      .filter((src) => !dbRequestedSrcs.has(src));
    if (pending.length === 0) return;
    for (const src of pending) dbRequestedSrcs.add(src);
    // 有界：Set 按插入顺序淘汰最旧的，避免浏览过的图片 URL 无界增长
    if (dbRequestedSrcs.size > DB_REQUESTED_SRC_LIMIT) {
      for (const src of dbRequestedSrcs) {
        if (dbRequestedSrcs.size <= DB_REQUESTED_SRC_LIMIT) break;
        dbRequestedSrcs.delete(src);
      }
    }
    // 测试里的 store 可能被 mock 成同步 no-op，统一按 Promise 收口
    void Promise.resolve(loadFromDB(pending)).catch(() => {
      // 读失败就把标记撤掉，下次挂载再试
      for (const src of pending) dbRequestedSrcs.delete(src);
    });
  }, [visible, loadFromDB]);

  /** 量容器宽 + 视口高：横排分支算盒子、封顶要用 `2/3 屏高` */
  useEffect(() => {
    const node = containerRef.current;
    if (!node) return;
    const measure = () => {
      setContainerWidth(node.clientWidth);
      setViewportHeight(window.innerHeight);
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(node);
    window.addEventListener("resize", measure);
    return () => {
      observer.disconnect();
      window.removeEventListener("resize", measure);
    };
  }, []);

  /** 这张图现在知不知道比例：HTML 属性 → store 缓存 */
  const resolveKnown = useCallback(
    (item: ContentMedia) => {
      if (item.width && item.height) {
        return { width: item.width, height: item.height };
      }
      const dim = dimensionsBySrc[item.src];
      return dim ? { width: dim.width, height: dim.height } : null;
    },
    [dimensionsBySrc],
  );

  if (visible.length === 0) return null;

  const width = containerWidth || FALLBACK_CONTAINER_WIDTH;
  const viewport = viewportHeight || FALLBACK_VIEWPORT_HEIGHT;
  // 比例是否一致只看**已知**尺寸：某张还没量到就退回 grid 之外的保守排法，
  // 等它量到之后重渲染即可（store 变化会触发）
  const sameRatio = isSameRatio(visible, false);
  const cols = gridColumns(visible.length);
  const itemWidth = rowItemWidth(visible.length, width);
  const maxHeight = viewport * SINGLE_MAX_HEIGHT_RATIO;

  const open = (index: number) => onOpenImage?.(proxiedUrls, index);

  /**
   * 每张图的盒子在「真实图片 / 占位」两个分支里必须一致，否则占位换真图时
   * 行高还是会变。单图按已知比例封顶，多图按各自比例；grid 分支交给 CSS
   * `aspect-square`（高度只取决于列宽，与图片比例无关）。
   */
  const layout = visible.map((item) => {
    const known = sameRatio ? resolveKnown(item) : null;
    const ratio = known ? known.height / known.width : DEFAULT_RATIO;
    const box = !sameRatio
      ? undefined
      : visible.length === 1 && known
        ? computeSingleBox(itemWidth, known.width, known.height, maxHeight)
        : { width: itemWidth, height: itemWidth * ratio };
    return { item, box };
  });

  // 外层容器始终保持挂载（占位 ↔ 真实共享同一节点，ResizeObserver 只 observe 一次）。
  // 进入视口附近（inView）才渲染真实 `<img>`；在此之前按同一套盒子渲染占位，
  // 让虚拟列表在首帧就量到接近最终的高度，而不是先 0 再撑高。
  return (
    <div
      ref={setRootRef}
      data-slot="social-media-gallery"
      data-branch={!inView ? "pending" : sameRatio ? "row" : "grid"}
      className={cn(
        "mt-3",
        sameRatio
          ? "flex items-start gap-2 overflow-x-auto pb-1"
          : cn("grid gap-2", cols === 3 ? "grid-cols-3" : "grid-cols-2"),
        className,
      )}
    >
      {layout.map(({ item, box }, i) =>
        inView ? (
          <GalleryImage
            key={item.src}
            item={item}
            proxied={proxiedUrls[i] ?? item.src}
            box={box}
            onOpen={() => open(i)}
          />
        ) : (
          <div
            key={item.src}
            aria-hidden
            data-slot="social-media-gallery-placeholder"
            className={cn(
              "relative shrink-0 overflow-hidden rounded-lg bg-secondary",
              !box && "aspect-square w-full",
            )}
            style={box ? { width: box.width, height: box.height } : undefined}
          />
        ),
      )}
    </div>
  );
});
