import { memo, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { Layers, Play, ZoomIn } from "lucide-react";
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
import { MachineTranslatedBadge } from "@/components/entry-list/machine-translated-badge";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "@/components/entry-list/EntryFeedbackButtons";
import { EntryReasonChips } from "@/components/entry-list/EntryReasonChips";
import { EntryBriefLine } from "@/components/entry-list/EntryBriefLine";
import { ContentTypeBadge } from "@/components/ui/content-type-badge";
import { EntryContextMenuContent } from "@/components/entry-list/EntryListItem";
import {
  ContextMenu,
  ContextMenuTrigger,
} from "@/components/ui/context-menu";
import { useFeedMenuActions } from "@/hooks/useFeedMenuActions";
import { useMobileLongPress } from "@/hooks/useMobileLongPress";
import { PICTURE_STACK_LAYERS } from "@/components/picture-masonry/PictureItem";
import { useTranslationStore } from "@/stores/translation-store";
import { useAISettings } from "@/hooks/useAISettings";
import type { Entry, Feed } from "@/types/api";

/** 推荐流照片叠卡：单列里按原图比例居中，限宽 360、限高 340；未量到尺寸先按 4:3 占位。 */
const DEFAULT_RATIO = 4 / 3;
const MAX_PRINT_WIDTH = 360;
const MAX_PRINT_HEIGHT = 340;
const MAX_STACK_LAYERS = 2;

interface RecommendedPictureCardProps {
  entry: Entry;
  feed?: Feed;
  isSelected?: boolean;
  /** 继承图片视图「多图叠加」：开 = 多图向上叠纸片 + 张数角标；关 = 只显示封面。 */
  multiStack?: boolean;
  /** 推荐流已加载的图片条目画廊：传给灯箱以支持跨条目左右切图（同图片视图）。 */
  pictureGallery?: LightboxGalleryItem[];
  onSelect: (entryId: string) => void;
  onSelectFeedFromEntry?: (feedId: string) => void;
  isMobile?: boolean;
  onMarkAboveEntry?: (entryId: string) => void;
  onLongPress?: (entry: Entry, point: { x: number; y: number }) => void;
}

/**
 * 推荐视图 · 图片条目「照片叠卡」。
 *
 * 沿用图片视图的语言（原图比例不裁切、多图向上叠层、玻璃张数角标、同一个灯箱），
 * 但尺寸收进单列节奏：相纸宽 ≤360、高 ≤340 居中；点图开灯箱，点卡片其余区域进第三栏。
 * 关闭「多图叠加」时只显示封面（与图片视图同口径）。
 */
export const RecommendedPictureCard = memo(function RecommendedPictureCard({
  entry,
  feed,
  isSelected = false,
  multiStack = true,
  pictureGallery,
  onSelect,
  onSelectFeedFromEntry,
  isMobile = false,
  onMarkAboveEntry,
  onLongPress,
}: RecommendedPictureCardProps) {
  const { t } = useTranslation();
  const { getDecision } = useReadDecisionSetting();
  // 推荐视图选「跟随所属视图」→ 灯箱按图片视图自己的已读判定解析；
  // 其它档位仍按推荐视图自己的已读判定解析。
  const lightboxReadDecisionView =
    getDecision("recommended") === "followEntryView" ? "picture" : "recommended";
  const openLightbox = useLightboxStore((state) => state.open);
  const setDimension = useImageDimensionsStore((state) => state.setDimension);
  const markFailed = useImageDimensionsStore((state) => state.markFailed);
  const { sourceProps } = useEntrySourceJump(feed, onSelectFeedFromEntry);
  const r18 = useIsR18(entry.feedId);
  const feedMenu = useFeedMenuActions();
  const longPress = useMobileLongPress(
    isMobile,
    onLongPress ? (point) => onLongPress(entry, point) : undefined,
    { allowButtonRoot: true },
  );

  const entryImages = useMemo(
    () =>
      getEntryImages(entry.thumbnailUrl, entry.content, entry.url ?? undefined),
    [entry.thumbnailUrl, entry.content, entry.url],
  );
  const imageSrc = entry.thumbnailUrl ?? entryImages[0];
  const cachedDimension = useImageDimension(imageSrc);
  const isFailed = useImageFailed(imageSrc);
  const ratio = cachedDimension?.ratio ?? DEFAULT_RATIO;
  const isVideo = isVideoThumbnail(imageSrc);
  const authedThumbnail = useAuthedImageUrl(
    imageSrc ? getProxiedImageUrl(imageSrc, entry.url ?? undefined) : undefined,
  );

  const [loadedSrc, setLoadedSrc] = useState<string | null>(null);
  const imgRef = useRef<HTMLImageElement>(null);
  const imageLoaded = Boolean(imageSrc) && loadedSrc === imageSrc;

  useEffect(() => {
    const img = imgRef.current;
    if (!img || !imageSrc || !img.complete) return;
    if (img.naturalWidth && img.naturalHeight) {
      setDimension(imageSrc, img.naturalWidth, img.naturalHeight);
    }
    setLoadedSrc(imageSrc);
  }, [imageSrc, setDimension]);

  const handleImageLoad = useCallback(
    (event: React.SyntheticEvent<HTMLImageElement>) => {
      const img = event.currentTarget;
      if (!imageSrc) return;
      if (img.naturalWidth && img.naturalHeight) {
        setDimension(imageSrc, img.naturalWidth, img.naturalHeight);
      }
      setLoadedSrc(imageSrc);
    },
    [imageSrc, setDimension],
  );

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
  const summaryBadgeState = translationStatus?.summary?.state;

  const stackTotal = multiStack ? entryImages.length : 0;
  const stacked = stackTotal > 1;
  const stackLayerCount = Math.min(
    Math.max(stackTotal - 1, 1),
    MAX_STACK_LAYERS,
  ) as 1 | 2;
  const stack = PICTURE_STACK_LAYERS[stackLayerCount];

  const openPicture = useCallback(() => {
    if (longPress.consumeClick()) return;
    if (entryImages.length === 0) return;
    openLightbox(
      entry,
      feed,
      entryImages,
      0,
      pictureGallery,
      lightboxReadDecisionView,
    );
  }, [
    entry,
    feed,
    entryImages,
    longPress,
    openLightbox,
    pictureGallery,
    lightboxReadDecisionView,
  ]);

  const handleOpenLightbox = useCallback(
    (event: React.MouseEvent) => {
      event.stopPropagation();
      openPicture();
    },
    [openPicture],
  );

  const handleSelect = useCallback(() => {
    if (longPress.consumeClick()) return;
    onSelect(entry.id);
  }, [entry.id, longPress, onSelect]);

  const publishedAt = entry.publishedAt
    ? formatRelativeTime(entry.publishedAt, t)
    : null;
  // 桌面相纸宽 ≤360；移动端收窄到 ≤240。两端都居中（移动端此前左对齐，与桌面不一致）。
  const printWidth = isMobile
    ? Math.min(240, MAX_PRINT_HEIGHT * ratio)
    : Math.min(MAX_PRINT_WIDTH, MAX_PRINT_HEIGHT * ratio);
  const captionWidth = isMobile ? Math.min(240, MAX_PRINT_WIDTH) : MAX_PRINT_WIDTH;

  if (!imageSrc || isFailed) return null;

  const feedMenuFolders = feed
    ? (feedMenu.folders ?? []).filter((folder) => folder.type === feed.type)
    : [];

  const card = (
    <article
      {...longPress.touchHandlers}
      data-entry-card
      data-entry-id={entry.id}
      data-long-press-root
      data-testid="recommend-picture-card"
      data-stack-count={stacked ? stackTotal : undefined}
      data-selected={isSelected ? "true" : undefined}
      onClick={handleSelect}
      className={cn(
        "group relative mx-auto w-full cursor-pointer overflow-hidden rounded-2xl border p-3.5 transition-[background-color,border-color,box-shadow] duration-200",
        isSelected
          ? "border-primary/40"
          : "border-transparent bg-transparent hover:bg-item-hover",
      )}
    >
      <R18Blur active={r18}>
        {/* 相纸：按原图比例不裁切，宽 ≤360、高 ≤340 居中；多图向上叠纸片 + 张数角标 */}
        <div
          role="button"
          tabIndex={0}
          aria-label={entry.title ?? t("entry.untitled")}
          data-testid="recommend-picture-print"
          className="flex cursor-zoom-in justify-center rounded-xl pt-1 outline-none focus-visible:ring-2 focus-visible:ring-primary/40"
          onClick={handleOpenLightbox}
          onKeyDown={(event) => {
            if (event.key === "Enter" || event.key === " ") {
              event.preventDefault();
              event.stopPropagation();
              openPicture();
            }
          }}
        >
          <div
            className={cn("relative", stacked && stack.pad)}
            style={{ width: `min(100%, ${printWidth}px)` }}
          >
            {stacked && (
              <div
                aria-hidden
                className={cn(
                  "pointer-events-none absolute inset-x-0 top-0 z-0",
                  stack.clip,
                )}
              >
                {[...stack.layers].reverse().map((layer, index) => (
                  <div
                    key={index}
                    data-testid="recommend-picture-stack-layer"
                    className={cn(
                      "absolute bottom-0 transition-transform duration-150 ease-out motion-reduce:transition-none",
                      layer.box,
                      layer.lift,
                    )}
                  >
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
            <div className="relative z-10 overflow-hidden rounded-xl border border-border/60 bg-card shadow-nf">
              <div
                className="relative overflow-hidden bg-secondary"
                style={{ aspectRatio: ratio }}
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
                  decoding="async"
                  onLoad={handleImageLoad}
                  onError={() => imageSrc && markFailed(imageSrc)}
                />
                {!imageLoaded && (
                  <div className="absolute inset-0 flex items-center justify-center">
                    <div className="size-6 animate-spin rounded-full border-2 border-muted-foreground/20 border-t-muted-foreground/60" />
                  </div>
                )}
                {stacked && (
                  <Chip
                    size="sm"
                    variant="tertiary"
                    data-testid="recommend-picture-stack-badge"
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
                {isVideo && imageLoaded && (
                  <div className="pointer-events-none absolute inset-0 flex items-center justify-center">
                    <Play className="size-12 fill-white text-white drop-shadow-lg" />
                  </div>
                )}
                {!isMobile && (
                  <span className="pointer-events-none absolute bottom-2 left-2 z-10 flex h-6 items-center gap-1 rounded-full bg-black/55 px-2.5 text-[11px] leading-none text-white opacity-0 shadow-[inset_0_0_0_1px_rgba(255,255,255,0.16)] backdrop-blur-[10px] transition-opacity duration-150 group-hover:opacity-100 motion-reduce:transition-none">
                    <ZoomIn className="size-3" aria-hidden />
                    {t("entry.open_lightbox")}
                  </span>
                )}
              </div>
            </div>
          </div>
        </div>

        {/* 图下说明：标题 + 来源 · 时间 + 推荐理由 + 反馈按钮 */}
        <div
          data-testid="recommend-picture-caption"
          className="mx-auto mt-3"
          style={{ width: `min(100%, ${captionWidth}px)` }}
        >
          {displayTitle && (
            <div className="flex items-center gap-1.5">
              {!entry.read && (
                <span
                  className="size-1.5 shrink-0 rounded-full bg-orange-500"
                  aria-hidden="true"
                />
              )}
              <span
                data-testid="recommend-picture-title"
                className="line-clamp-2 min-w-0 flex-1 text-[14px] font-medium leading-snug text-foreground"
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
          <div className="mt-1 flex min-w-0 items-center gap-1 text-xs text-muted-foreground">
            {!displayTitle && !entry.read && (
              <span
                className="size-1.5 shrink-0 rounded-full bg-orange-500"
                aria-hidden="true"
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
            <EntryFeedbackButtons
              entry={entry}
              className={cn("ml-1 self-center", entryFeedbackHoverClass)}
            />
          </div>
          <EntryBriefLine entryId={entry.id} dimmed={entry.read} />
          <div className="mt-1.5 flex flex-wrap items-center gap-1.5">
            <ContentTypeBadge type={feed?.type ?? "picture"} />
            <EntryReasonChips reasons={entry.reasons} />
          </div>
        </div>
      </R18Blur>
    </article>
  );

  if (isMobile) return card;

  return (
    <ContextMenu>
      <ContextMenuTrigger asChild>{card}</ContextMenuTrigger>
      <EntryContextMenuContent
        entry={entry}
        feed={feed}
        feedActions={feedMenu}
        feedFolders={feedMenuFolders}
        onMarkAbove={
          onMarkAboveEntry ? () => onMarkAboveEntry(entry.id) : undefined
        }
      />
    </ContextMenu>
  );
});