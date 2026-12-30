import { memo, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Layers, Play } from "lucide-react";
import { Chip } from "@heroui/react";
import { cn } from "@/lib/utils";
import { useIsR18 } from "@/hooks/useIsR18";
import { R18Blur } from "@/components/r18/R18Blur";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import { getEntryImages } from "@/lib/extract-images";
import { getProxiedImageUrl } from "@/lib/image-proxy";
import { isVideoThumbnail } from "@/lib/media-utils";
import { formatRelativeTime } from "@/lib/date-utils";
import {
  useLightboxStore,
  type LightboxGalleryItem,
} from "@/stores/lightbox-store";
import {
  useImageDimension,
  useImageDimensionsStore,
  useImageFailed,
} from "@/stores/image-dimensions-store";
import { useEntrySourceJump } from "@/components/entry-list/entry-source-jump";
import { FeedIconBadges } from "@/components/feed/FeedIconBadges";
import { MachineTranslatedBadge } from "@/components/entry-list/machine-translated-badge";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "@/components/entry-list/EntryFeedbackButtons";
import { useTranslationStore } from "@/stores/translation-store";
import { useAISettings } from "@/hooks/useAISettings";
import type { Entry, Feed } from "@/types/api";

interface PictureItemProps {
  entry: Entry;
  feed?: Feed;
  /** 图片视图里已加载的整条画廊：交给灯箱做「同条目内切图 → 切到头跳下一条目」 */
  gallery?: LightboxGalleryItem[];
  /** 52-4：点格子底部的「源名 / 图标」→ 第一栏选中该订阅（与文章卡片同一行为） */
  onSelectFeedFromEntry?: (feedId: string) => void;
  /**
   * 「多图叠加」关闭时，这一格展示的是条目里的某张原图（未代理）；
   * 缺省 = entry.thumbnailUrl（叠加开启时的封面图）。
   */
  imageUrl?: string;
  /** 这一格对应的图片在条目图集里的下标（点开灯箱从这张开始，缺省 0） */
  imageIndex?: number;
  /**
   * 「多图叠加」开启且条目有多图时 = 条目图片总数（> 1）：
   * 卡片渲染成照片一摞的叠层效果 + 右上角张数角标。
   */
  stackCount?: number;
  /**
   * 条目的全部图片（代理后的 URL，顺序与灯箱一致）。
   * 父级 PictureMasonry 已按条目算好并透传，避免「多图叠加关闭」时同一段正文
   * 被每个格子各解析一遍（20 图条目 = 20 次 DOMParser）；缺省时自己算（预览等入口）。
   */
  images?: string[];
}

// Default 3:4 vertical aspect ratio for uncached images
const DEFAULT_RATIO = 3 / 4;

/** 向上叠最多露几层背层（再多也看不出来，格子顶部空间也有限） */
const STACK_MAX_LAYERS = 3;

/**
 * 向上叠的背层（像箱子里的文件，从封面上沿探出来）：
 * 下标 0 = 紧贴封面的那一层，越往后越窄、探得越高（10 / 19 / 28px）。
 * `pad` = 封面为了让出背层而留的顶部空间（不占图片本身的高度）。
 *
 * 悬停两段式，只动 transform / rotate、不触发重排：
 *   1. 外层先整体抬升（lift，无延迟，150ms）；
 *   2. 内层稍后再倾斜展开（tilt，延迟 100ms，150ms）—— 先「启动」再「展开」。
 * 抬升量按「不压到上一格的图下说明」取：最远一层升到顶也只到两格之间的空隙里；
 * 窄屏格子间距只有 8px（p-1），抬升量相应减半，sm 以上才用足量。
 *
 * 内层的过渡属性必须显式写上 rotate：Tailwind 4 把 `rotate-*` 编译成独立的
 * `rotate` 属性，`transition-[transform]` 不会过渡它（会一步到位、延迟也失效）。
 *
 * `clip` = 背层容器从封面顶上沿往下藏多深：正常是封面顶上沿再往下 24px（被封面盖住，
 * 悬停倾斜时底角也不会从封面下沿露出来）；图片特别矮（宽幅横幅）时退到离底 16px，
 * 保证纸片始终贴着封面、不会悬空露出一条缝。
 */
const STACK_LAYERS: Record<
  1 | 2 | 3,
  {
    pad: string;
    clip: string;
    layers: { box: string; lift: string; tilt: string }[];
  }
> = {
  1: {
    pad: "pt-3",
    clip: "bottom-[max(16px,calc(100%_-_36px))]",
    layers: [
      {
        box: "inset-x-1.5 top-0.5",
        lift: "group-hover:-translate-y-1 sm:group-hover:-translate-y-1.5",
        tilt: "",
      },
    ],
  },
  2: {
    pad: "pt-[22px]",
    clip: "bottom-[max(16px,calc(100%_-_46px))]",
    layers: [
      {
        box: "inset-x-1.5 top-3",
        lift: "group-hover:-translate-y-1 sm:group-hover:-translate-y-1.5",
        tilt: "group-hover:-rotate-[2.5deg]",
      },
      {
        box: "inset-x-3 top-[3px]",
        lift: "group-hover:-translate-y-1.5 sm:group-hover:-translate-y-3",
        tilt: "group-hover:rotate-[2.5deg]",
      },
    ],
  },
  3: {
    pad: "pt-8",
    clip: "bottom-[max(16px,calc(100%_-_56px))]",
    layers: [
      {
        box: "inset-x-1.5 top-[22px]",
        lift: "group-hover:-translate-y-1 sm:group-hover:-translate-y-1.5",
        tilt: "group-hover:-rotate-3",
      },
      {
        box: "inset-x-3 top-[13px]",
        lift: "group-hover:-translate-y-1 sm:group-hover:-translate-y-[9px]",
        tilt: "",
      },
      {
        box: "inset-x-[18px] top-1",
        lift: "group-hover:-translate-y-1.5 sm:group-hover:-translate-y-3",
        tilt: "group-hover:rotate-3",
      },
    ],
  },
};

/** 推荐视图照片叠卡复用同一份叠层几何（见 PictureMasonry / PictureItem 的叠层说明）。 */
export const PICTURE_STACK_LAYERS = STACK_LAYERS;

export const PictureItem = memo(function PictureItem({
  entry,
  feed,
  gallery,
  onSelectFeedFromEntry,
  imageUrl,
  imageIndex = 0,
  stackCount,
  images: imagesProp,
}: PictureItemProps) {
  const { t } = useTranslation();
  const openLightbox = useLightboxStore((state) => state.open);
  const setDimension = useImageDimensionsStore((state) => state.setDimension);
  const markFailed = useImageDimensionsStore((state) => state.markFailed);

  // 这一格展示的图：缺省是封面缩略图；多图叠加关闭时由父组件按图片铺开逐格传入
  const imageSrc = imageUrl ?? entry.thumbnailUrl;
  // Get cached dimension from store
  const cachedDimension = useImageDimension(imageSrc);
  const isFailed = useImageFailed(imageSrc);
  // 一律按原图比例：用缓存的真实宽高比（没量到时退回默认 3:4）
  const aspectRatio = cachedDimension?.ratio ?? DEFAULT_RATIO;
  const isVideo = isVideoThumbnail(imageSrc);
  const authedThumbnail = useAuthedImageUrl(
    imageSrc ? getProxiedImageUrl(imageSrc, entry.url ?? undefined) : undefined,
  );

  const [loadedSrc, setLoadedSrc] = useState<string | null>(null);
  const imgRef = useRef<HTMLImageElement>(null);
  // 按「哪张图加载完了」记状态：同一格子复用成别的图片时自动回到未加载态
  const imageLoaded = Boolean(imageSrc) && loadedSrc === imageSrc;

  /* 52-4：图下来源行里的源名可点（行为与文章卡片同一份） */
  const { sourceProps } = useEntrySourceJump(feed, onSelectFeedFromEntry);
  const avatarJump =
    feed && onSelectFeedFromEntry ? () => onSelectFeedFromEntry(feed.id) : undefined;
  const r18 = useIsR18(entry.feedId);

  /**
   * 条目的全部图片（代理后的 URL，顺序与灯箱一致），点击开灯箱时交给灯箱。
   * 优先用父级透传好的列表；独立使用时（预览等）才自己从正文里解析。
   */
  const entryImages = useMemo(
    () =>
      imagesProp ??
      getEntryImages(entry.thumbnailUrl, entry.content, entry.url ?? undefined),
    [imagesProp, entry.thumbnailUrl, entry.content, entry.url],
  );
  const stacked = Boolean(stackCount && stackCount > 1);
  const stackTotal = stacked ? (stackCount ?? 0) : 0;
  const stackLayerCount = Math.min(
    Math.max(stackTotal - 1, 1),
    STACK_MAX_LAYERS,
  ) as 1 | 2 | 3;
  const stack = STACK_LAYERS[stackLayerCount];
  /** 多图叠加关闭时一条目占多格：只在首格（图集第 1 张）保留说明，其余格只有图 */
  const showCaption = imageIndex === 0;

  /**
   * 标题译文：与列表卡片同一套读法（`EntryListItem.tsx:417` 范式）：
   * 目标语言取 AI 设置的摘要语言；有译文标题就用译文，否则回退原文。
   * 这里只读 store、不主动翻译 —— 主动翻译由 PictureMasonry 挂的 `useListTitleTranslations` 负责。
   */
  const { data: aiSettings } = useAISettings();
  const targetLanguage = aiSettings?.summaryLanguage ?? "zh-CN";
  const translation = useTranslationStore((state) =>
    targetLanguage
      ? (state.getTranslation(entry.id, targetLanguage) ??
        state.getTranslation(entry.id, targetLanguage, true))
      : undefined,
  );
  const translationStatus = useTranslationStore((state) =>
    targetLanguage ? state.getStatus?.(entry.id, targetLanguage) : undefined,
  );
  const displayTitle = translation?.title ?? entry.title;
  // 摘要徽章只在「确实已翻好」时展示（列表槽 = 标题 + 摘要，故用 summary 变体）
  const summaryBadgeState = translationStatus?.summary?.state;

  /**
   * 缓存命中的图片不会再触发 onLoad（浏览器直接给 complete=true），
   * 于是真实宽高永远没被记录 → 所有格子都退回默认 3:4 → 瀑布流看着「一样高」。
   * 挂载时补记一次，保证「缓存图」也参与不规则排布（2026-09-17 用户反馈）。
   * 注意 loadedSrc 不依赖宽高：无固有尺寸的 SVG 等 naturalWidth=0 但加载成功，
   * 只按宽高记加载态会让图片永远透明停在 spinner。
   */
  useEffect(() => {
    const img = imgRef.current;
    if (!img || !imageSrc) return;
    if (!img.complete) return;
    if (img.naturalWidth && img.naturalHeight) {
      setDimension(imageSrc, img.naturalWidth, img.naturalHeight);
    }
    setLoadedSrc(imageSrc);
  }, [setDimension, imageSrc]);

  const handleImageLoad = useCallback(
    (e: React.SyntheticEvent<HTMLImageElement>) => {
      const img = e.currentTarget;
      if (!imageSrc) return;
      if (img.naturalWidth && img.naturalHeight) {
        // Save dimensions to store (which also persists to IndexedDB)
        setDimension(imageSrc, img.naturalWidth, img.naturalHeight);
      }
      // 加载成功就显示，哪怕没有固有宽高（如无尺寸 SVG）
      setLoadedSrc(imageSrc);
    },
    [imageSrc, setDimension],
  );

  const handleClick = useCallback(() => {
    // Open lightbox (for both image and video)
    // Note: markAsRead is handled inside Lightbox to avoid race condition
    // when unreadOnly filter is enabled (item would disappear before lightbox opens)
    if (entryImages.length > 0) {
      const start = Math.min(Math.max(0, imageIndex), entryImages.length - 1);
      openLightbox(entry, feed, entryImages, start, gallery);
    }
  }, [entry, feed, gallery, openLightbox, entryImages, imageIndex]);

  const publishedAt = entry.publishedAt
    ? formatRelativeTime(entry.publishedAt, t)
    : null;

  if (!imageSrc || isFailed) {
    return null;
  }

  const unreadDot = !entry.read && (
    <span className="size-1.5 shrink-0 rounded-full bg-orange-500" />
  );

  return (
    <div className="group p-1 sm:p-1.5" data-pull-row>
      <div
        className="group relative cursor-pointer"
        onClick={handleClick}
        data-testid="picture-item"
        data-stack-count={stacked ? stackTotal : undefined}
      >
        <div className={cn("relative", stacked && stack.pad)}>
          {stacked && (
            <div
              aria-hidden
              className={cn(
                "pointer-events-none absolute inset-x-0 top-0 z-0",
                stack.clip,
              )}
            >
              {/* 先画最远的一层：同一层叠放顺序里后面的（更靠近封面的）盖在上面 */}
              {[...stack.layers].reverse().map((layer, index) => (
                <div
                  key={index}
                  data-testid="picture-stack-layer"
                  className={cn(
                    "absolute bottom-0 transition-transform duration-150 ease-out motion-reduce:transition-none",
                    layer.box,
                    layer.lift,
                  )}
                >
                  {/* 纯色纸片：只有一圈细边、不加投影（层次留给封面），不为露一条边额外拉图；
                      倾斜绕底边中点，像一摞文件被拨开 */}
                  <div
                    className={cn(
                      "size-full origin-bottom rounded-t-xl border border-border bg-card transition-[transform,translate,rotate] duration-150 ease-out group-hover:delay-100 motion-reduce:transition-none",
                      layer.tilt,
                    )}
                  />
                </div>
              ))}
            </div>
          )}
          <R18Blur active={r18}>
            {/* z-10 落在封面自身：R18Blur 未命中时不渲染包裹，挂在它上面的类名会丢 */}
            <div className="relative z-10 overflow-hidden rounded-xl bg-card shadow-nf">
              {/* Image container with aspect ratio */}
              <div
                className="relative overflow-hidden bg-secondary"
                style={{ aspectRatio }}
              >
                <img
                  ref={imgRef}
                  src={authedThumbnail}
                  alt={entry.title || ""}
                  className={cn(
                    "size-full object-cover transition-opacity duration-300",
                    imageLoaded ? "opacity-100" : "opacity-0",
                  )}
                  loading="lazy"
                  onLoad={handleImageLoad}
                  onError={() => imageSrc && markFailed(imageSrc)}
                />
                {!imageLoaded && (
                  <div className="absolute inset-0 flex items-center justify-center">
                    <div className="size-6 animate-spin rounded-full border-2 border-muted-foreground/20 border-t-muted-foreground/60" />
                  </div>
                )}
                {/* 多图叠加：张数角标（点击整卡后进灯箱左右切换） */}
                {stacked && (
                  <Chip
                    size="sm"
                    variant="tertiary"
                    data-testid="picture-stack-badge"
                    aria-label={t("entry.image_count_label", {
                      count: stackTotal,
                    })}
                    title={t("entry.image_count_label", { count: stackTotal })}
                    className="pointer-events-none absolute right-2 top-2 z-10 h-6 gap-1 px-2 text-xs font-medium leading-none text-white ring-1 ring-inset ring-white/15 backdrop-blur-[10px] backdrop-saturate-150 [--chip-bg:rgba(9,9,11,0.6)]"
                  >
                    <Layers className="size-3.5 shrink-0" aria-hidden />
                    <Chip.Label className="px-0 tabular-nums">
                      {stackTotal}
                    </Chip.Label>
                  </Chip>
                )}
                {/* Video play icon overlay */}
                {isVideo && imageLoaded && (
                  <div className="absolute inset-0 flex items-center justify-center">
                    <Play className="size-12 fill-white text-white drop-shadow-lg" />
                  </div>
                )}
              </div>
            </div>
          </R18Blur>
        </div>

        {/*
          图下说明（不压图）：标题一行省略 + 「源名 · 时间」。
          标题与来源都放在图外，图片本身保持干净；未读用标题前的小圆点表示。
        */}
        {showCaption && (
          <R18Blur active={r18}>
            <div className="px-0.5 pt-1.5">
              {displayTitle && (
                <div className="flex items-center gap-1.5">
                  {unreadDot}
                  <span
                    data-testid="picture-item-title"
                    className="truncate text-[13px] font-medium leading-snug text-foreground"
                  >
                    {displayTitle}
                  </span>
                  {summaryBadgeState === "done" && (
                    <MachineTranslatedBadge
                      state="done"
                      service={translationStatus?.summary?.service}
                      provider={translationStatus?.summary?.provider}
                      model={translationStatus?.summary?.model}
                      variant="summary"
                      className="shrink-0 text-muted-foreground"
                    />
                  )}
                </div>
              )}
              <div className="mt-0.5 flex items-center gap-1 text-xs text-muted-foreground">
                {!displayTitle && unreadDot}
                {feed && (
                  <FeedIconBadges
                    feed={feed}
                    placement="entry"
                    size={14}
                    contentType={feed.type ?? "picture"}
                    avatarTitle={sourceProps?.title}
                    onAvatarClick={avatarJump}
                    className="shrink-0"
                  />
                )}
                <span
                  {...sourceProps}
                  className={cn("truncate", sourceProps?.className)}
                >
                  {feed?.title || t("entry.unknown_feed")}
                </span>
                {publishedAt && (
                  <>
                    <span className="shrink-0">·</span>
                    <span className="shrink-0 tabular-nums">{publishedAt}</span>
                  </>
                )}
                {/* main 已在全视图露出反馈按钮：图片视图跟源名时间排在同一行 */}
                <EntryFeedbackButtons
                  entry={entry}
                  className={cn("ml-1 self-center", entryFeedbackHoverClass)}
                />
              </div>
            </div>
          </R18Blur>
        )}
      </div>
    </div>
  );
});
