import { useImageZoom } from "@/hooks/useImageZoom";
import { isDoubleTap } from "@/lib/image-zoom";
import { useEffect, useCallback, useState, useRef, useMemo } from "react";
import { useTranslation } from "react-i18next";
import { AnimatePresence, motion } from "framer-motion";
import useEmblaCarousel from "embla-carousel-react";
import { Play } from "lucide-react";
import { cn } from "@/lib/utils";
import { AuthedImage } from "@/components/ui/authed-image";
import { isVideoThumbnail } from "@/lib/media-utils";
import { formatRelativeTime } from "@/lib/date-utils";
import {
  useMarkAsRead,
  useMarkAsStarred,
  useRemoveFromUnreadList,
} from "@/hooks/useEntries";
import { useLightboxStore } from "@/stores/lightbox-store";
import { useTranslationStore } from "@/stores/translation-store";
import { useAISettings } from "@/hooks/useAISettings";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";

export function Lightbox() {
  const { t } = useTranslation();
  const {
    isOpen,
    entry,
    feed,
    images,
    currentIndex,
    close,
    reset,
    setIndex,
    next,
    prev,
    gallery,
    galleryIndex,
    readDecisionView,
    updateEntryStarred,
  } = useLightboxStore();
  const { mutate: markAsRead } = useMarkAsRead();
  const { getDecision } = useReadDecisionSetting();
  // 「手动标记已读」档：打开灯箱不自动标已读（推荐流里按推荐视图的已读判定解析）
  const autoMarkOnOpen =
    getDecision(readDecisionView ?? "picture") !== "manual";
  const { mutate: markAsStarred } = useMarkAsStarred();
  const removeFromUnreadList = useRemoveFromUnreadList();

  // 标题译文：目标语言取 AI 设置的摘要语言；有译文标题就优先显示。
  // entry 可能为空（灯箱未打开），所以做判空。
  const { data: aiSettings } = useAISettings();
  const targetLanguage = aiSettings?.summaryLanguage ?? "zh-CN";
  const entryTranslation = useTranslationStore((state) =>
    entry && targetLanguage
      ? (state.getTranslation(entry.id, targetLanguage) ??
        state.getTranslation(entry.id, targetLanguage, true))
      : undefined,
  );
  const displayTitle = entryTranslation?.title ?? entry?.title;

  // Track which entries have been marked as read to avoid duplicate calls
  const markedAsReadRef = useRef<Set<string>>(new Set());

  // Track pointer position to distinguish click from drag in carousel
  const pointerDownPos = useRef<{ x: number; y: number } | null>(null);
  // pointer capture 会把 click 的 target 改到容器上，记录按下时的真实 target 以保留图片点击语义
  const pointerDownTargetRef = useRef<Element | null>(null);
  // 触屏点按 / 双击判定与关闭计时。双击在 pointerup 即时判定（不必等第二次 click
  // 排队），因此相关 ref 需在 pointerup 处理器之前声明。
  const tapTimerRef = useRef<number | null>(null);
  const lastTapRef = useRef<{ t: number; x: number; y: number } | null>(null);
  const suppressDblClickRef = useRef(0);
  // pointerup 已处理的触屏双击，其随后补发的 click 需整段吞掉，避免重复切换 / 误关
  const suppressClickRef = useRef(0);
  const TAP_CLOSE_DELAY = 320;
  const DOUBLE_TAP_MS = 320;
  const DOUBLE_TAP_SLOP = 30;
  const clearTapTimer = useCallback(() => {
    if (tapTimerRef.current !== null) {
      window.clearTimeout(tapTimerRef.current);
      tapTimerRef.current = null;
    }
  }, []);
  useEffect(() => clearTapTimer, [clearTapTimer]);
  const scrollLockYRef = useRef(0);
  const touchMoveHandlerRef = useRef<((e: TouchEvent) => void) | null>(null);

  // Track if index change is from embla interaction (to avoid scrollTo interrupting animation)
  const isEmblaNavigatingRef = useRef(false);

  // Capture initial index when lightbox opens to avoid reInit on every currentIndex change.
  // 打开瞬间（以及画廊切到另一条目、images 换了）也要按本次的 currentIndex 捕捉：
  // 「多图叠加」关闭后点第 N 格是以 startIndex=N 打开的，若沿用关闭时的 0，
  // embla 会先显示第 1 张再动画滑到目标张。
  const prevIsOpenRef = useRef(isOpen);
  const prevImagesRef = useRef(images);
  const initialIndexRef = useRef(currentIndex);
  if (!isOpen) {
    initialIndexRef.current = currentIndex;
  } else if (!prevIsOpenRef.current || prevImagesRef.current !== images) {
    initialIndexRef.current = currentIndex;
  }
  prevIsOpenRef.current = isOpen;
  prevImagesRef.current = images;
  const latestIndexRef = useRef(currentIndex);
  latestIndexRef.current = currentIndex;

  // 用 ref 暴露放大 / 手势状态，供 embla 的 watchDrag 实时判断，无需 reInit。
  const isZoomedRef = useRef(false);
  const isInteractingRef = useRef(false);

  // 手势缩放 / 双指捏合 / 放大后拖动平移；换图或关闭时自动复位
  const zoom = useImageZoom(`${entry?.id ?? ""}:${currentIndex}`);
  // 别名 zoom 的实时多指 ref（同一对象），供 watchDrag 读取
  const { isMultiTouchRef } = zoom;

  // Memoize options to prevent unnecessary reInit (which would skip animations)
  // iOS-style animation: smooth, natural deceleration
  const emblaOptions = useMemo(
    () => ({
      loop: false,
      startIndex: initialIndexRef.current,
      skipSnaps: false, // Snap to nearest slide (iOS behavior)
      duration: 25, // iOS-like snap duration (default 25, range 20-60)
      // 放大、手势进行中，或双指按下时都不让 embla 抢走拖动。
      // 第一指先动、第二指后落时 touches 可能仍是 1，故再用实时多指标记兜底。
      watchDrag: (
        _emblaApi: unknown,
        event?: Event & { touches?: { length: number } },
      ) =>
        !isZoomedRef.current &&
        !isInteractingRef.current &&
        (event?.touches?.length ?? 1) < 2 &&
        !isMultiTouchRef.current,
    }),
    // Only recreate options when lightbox opens or switches to another entry
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [images, isOpen],
  );

  const [emblaRef, emblaApi] = useEmblaCarousel(emblaOptions);

  // 跨条目切换 / 退出动画期间立刻重开时，目标索引可能和旧 options.startIndex 数值相同，
  // useEmblaCarousel 的 areOptionsEqual 会跳过 reInit；或 viewport 复用导致 embla 仍停在
  // 旧条目的索引上（先闪错图再动画滑过去）。这里在「换 images / 重新打开」时
  // 显式按目标张重建一次：reInit 传入的 startIndex 会覆盖 embla 内部的 selectedScrollSnap 兜底。
  const emblaLifecycleRef = useRef<{
    isOpen: boolean;
    images: string[];
  }>({ isOpen, images });
  useEffect(() => {
    const previous = emblaLifecycleRef.current;
    emblaLifecycleRef.current = { isOpen, images };
    if (!emblaApi || !isOpen) return;
    const imagesChanged = previous.images !== images;
    const reopened = !previous.isOpen;
    if (imagesChanged || reopened) {
      emblaApi.reInit({ startIndex: latestIndexRef.current });
    }
  }, [emblaApi, images, isOpen]);

  /**
   * 底部缩略图画廊：多图条目在底部显示全部图片，当前张高亮。
   * 切图（箭头 / 滑动 / 点缩略图）时把当前缩略图滚进可视区居中。
   */
  const activeThumbRef = useRef<HTMLButtonElement | null>(null);
  useEffect(() => {
    if (!isOpen || images.length <= 1) return;
    const node = activeThumbRef.current;
    if (!node || typeof node.scrollIntoView !== "function") return;
    node.scrollIntoView({ block: "nearest", inline: "center" });
  }, [isOpen, images, currentIndex, entry?.id]);

  // Mark entry as read when lightbox opens
  // This is done here instead of in PictureItem to avoid race condition
  // when unreadOnly filter is enabled (list item would disappear before lightbox opens)
  // Use skipInvalidate to prevent list refresh while lightbox is open
  useEffect(() => {
    if (
      isOpen &&
      autoMarkOnOpen &&
      entry &&
      !entry.read &&
      !markedAsReadRef.current.has(entry.id)
    ) {
      markedAsReadRef.current.add(entry.id);
      markAsRead({ id: entry.id, read: true, skipInvalidate: true });
    }
  }, [isOpen, entry, markAsRead, autoMarkOnOpen]);

  // When lightbox closes, remove read entries from unreadOnly list
  // This deferred removal prevents white screen on mobile when unreadOnly is enabled
  useEffect(() => {
    if (!isOpen && markedAsReadRef.current.size > 0) {
      removeFromUnreadList(markedAsReadRef.current);
      markedAsReadRef.current.clear();
    }
  }, [isOpen, removeFromUnreadList]);

  // Sync embla with store
  useEffect(() => {
    if (!emblaApi) return;

    const onSelect = () => {
      // Mark that this index change is from embla interaction
      isEmblaNavigatingRef.current = true;
      const index = emblaApi.selectedScrollSnap();
      setIndex(index);
    };

    emblaApi.on("select", onSelect);
    return () => {
      emblaApi.off("select", onSelect);
    };
  }, [emblaApi, setIndex]);

  // Scroll to index when store changes (from external source, not embla)
  useEffect(() => {
    // Skip if change is from embla navigation (would interrupt animation)
    if (isEmblaNavigatingRef.current) {
      isEmblaNavigatingRef.current = false;
      return;
    }
    if (emblaApi && emblaApi.selectedScrollSnap() !== currentIndex) {
      emblaApi.scrollTo(currentIndex);
    }
  }, [emblaApi, currentIndex]);

  // Keyboard navigation
  useEffect(() => {
    if (!isOpen) return;

    const handleKeyDown = (e: KeyboardEvent) => {
      switch (e.key) {
        case "Escape":
          close();
          break;
        case "ArrowLeft":
          // 与左箭头同语义：同条目内退一张，到条目开头就退到上一条目的最后一张
          if (currentIndex === 0 && galleryIndex > 0) {
            prev();
          } else {
            emblaApi?.scrollPrev();
          }
          break;
        case "ArrowRight":
          // 同条目内切一张，切到条目末尾就跳到下一条目
          if (
            currentIndex === images.length - 1 &&
            galleryIndex < gallery.length - 1
          ) {
            next();
          } else {
            emblaApi?.scrollNext();
          }
          break;
      }
    };

    document.addEventListener("keydown", handleKeyDown);
    return () => document.removeEventListener("keydown", handleKeyDown);
  }, [
    isOpen,
    close,
    emblaApi,
    currentIndex,
    gallery.length,
    galleryIndex,
    images.length,
    next,
    prev,
  ]);

  // Prevent body scroll when open. iOS PWA avoids position: fixed to prevent white bar.
  useEffect(() => {
    const isIOS =
      /iPad|iPhone|iPod/.test(navigator.userAgent) ||
      (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
    const isStandalone =
      (typeof window.matchMedia === "function" &&
        window.matchMedia("(display-mode: standalone)").matches) ||
      (navigator as Navigator & { standalone?: boolean }).standalone === true;
    // iOS PWA uses touchmove lock to avoid position: fixed viewport bugs.
    const isIOSPWA = isIOS && isStandalone;

    const unlockScroll = () => {
      const storedTop = document.body.style.top;
      document.body.style.position = "";
      document.body.style.top = "";
      document.body.style.left = "";
      document.body.style.right = "";
      document.body.style.overflow = "";
      document.documentElement.style.overflow = "";

      if (touchMoveHandlerRef.current) {
        document.removeEventListener("touchmove", touchMoveHandlerRef.current);
        touchMoveHandlerRef.current = null;
      }

      if (isIOSPWA) {
        if (scrollLockYRef.current) {
          window.scrollTo(0, scrollLockYRef.current);
        }
        return;
      }

      if (storedTop) {
        window.scrollTo(0, parseInt(storedTop, 10) * -1);
      }
    };

    if (isOpen) {
      scrollLockYRef.current = window.scrollY;

      if (isIOSPWA) {
        document.documentElement.style.overflow = "hidden";
        document.body.style.overflow = "hidden";
        const handler = (e: TouchEvent) => {
          e.preventDefault();
        };
        touchMoveHandlerRef.current = handler;
        document.addEventListener("touchmove", handler, { passive: false });
      } else {
        document.body.style.position = "fixed";
        document.body.style.top = `-${scrollLockYRef.current}px`;
        document.body.style.left = "0";
        document.body.style.right = "0";
        document.body.style.overflow = "hidden";
      }
    } else {
      unlockScroll();
    }

    return () => {
      unlockScroll();
    };
  }, [isOpen]);

  // 图片手势：滚轮 / 双击 / 捏合缩放，放大后拖动平移（换图自动复位）
  // （zoom 已在上面声明，此处仅同步放大 / 手势状态）

  useEffect(() => {
    isZoomedRef.current = zoom.isZoomed;
  }, [zoom.isZoomed]);
  useEffect(() => {
    isInteractingRef.current = zoom.isInteracting;
  }, [zoom.isInteracting]);

  const handleCarouselPointerDown = useCallback((e: React.PointerEvent) => {
    pointerDownPos.current = { x: e.clientX, y: e.clientY };
    pointerDownTargetRef.current =
      e.target instanceof Element ? e.target : null;
  }, []);

  // 等当次 click 处理完再清空按下坐标：pointercancel / 被原生拖拽打断时不会
  // 产生 click，若完全不清空，下一次干净点击会误判成拖动。
  const schedulePointerDownReset = useCallback(() => {
    window.setTimeout(() => {
      pointerDownPos.current = null;
      pointerDownTargetRef.current = null;
    }, 0);
  }, []);

  const handleStagePointerUp = useCallback(
    (e: React.PointerEvent) => {
      zoom.handlers.onPointerUp?.(e);

      // 触屏：抬起即判双击，避免等浏览器补发第二次 click 排队造成「慢半拍」。
      // 只对「落在图片上、且几乎没有移动」的触屏指针生效；鼠标仍走原生 click/dblclick。
      // 加 e.isPrimary + 单指条件（getPointerCount()===0，已在上面 onPointerUp 移除本指），
      // 避免多指捏合时某一指抬起被误判为双击。
      if (
        (e.pointerType || "mouse") !== "mouse" &&
        e.isPrimary &&
        zoom.getPointerCount() === 0
      ) {
        const start = pointerDownPos.current;
        const moved = start
          ? Math.hypot(e.clientX - start.x, e.clientY - start.y)
          : Number.POSITIVE_INFINITY;
        const startedOnImage =
          pointerDownTargetRef.current?.closest("img") != null;
        if (
          startedOnImage &&
          moved < 5 &&
          isDoubleTap(
            lastTapRef.current,
            performance.now(),
            e.clientX,
            e.clientY,
            DOUBLE_TAP_MS,
            DOUBLE_TAP_SLOP,
          )
        ) {
          clearTapTimer();
          lastTapRef.current = null;
          // 压掉随后补发的 click：pointerup 已处理，click 再走一遍会二次切换 / 误关
          suppressClickRef.current = performance.now();
          zoom.toggleZoomAt(e.clientX, e.clientY);
        }
      }

      schedulePointerDownReset();
    },
    [
      clearTapTimer,
      schedulePointerDownReset,
      zoom.handlers.onPointerUp,
      zoom.toggleZoomAt,
    ],
  );

  const handleStagePointerCancel = useCallback(
    (e: React.PointerEvent) => {
      zoom.handlers.onPointerCancel?.(e);
      schedulePointerDownReset();
    },
    [schedulePointerDownReset, zoom.handlers.onPointerCancel],
  );

  // 图片内点按：1x 单击延时关闭、双击缩放、放大态单击不关（与 ImagePreview 一致）
  const handleTapClose = useCallback(
    (e: React.MouseEvent) => {
      e.stopPropagation();
      pointerDownTargetRef.current = null;
      // 拖动 / 滑动超过 5px 视为滑动手势，不当作点击
      if (pointerDownPos.current) {
        const dx = Math.abs(e.clientX - pointerDownPos.current.x);
        const dy = Math.abs(e.clientY - pointerDownPos.current.y);
        pointerDownPos.current = null;
        if (dx >= 5 || dy >= 5) return;
      }

      const now = performance.now();
      const double = isDoubleTap(
        lastTapRef.current,
        now,
        e.clientX,
        e.clientY,
        DOUBLE_TAP_MS,
        DOUBLE_TAP_SLOP,
      );

      if (double) {
        clearTapTimer();
        lastTapRef.current = null;
        suppressDblClickRef.current = now;
        zoom.toggleZoomAt(e.clientX, e.clientY);
        return;
      }

      lastTapRef.current = { t: now, x: e.clientX, y: e.clientY };

      // 放大状态下单击不关闭（只记录，等第二次点按做复位）
      if (zoom.isZoomed) return;

      if (tapTimerRef.current !== null) {
        clearTapTimer();
        return;
      }
      tapTimerRef.current = window.setTimeout(() => {
        tapTimerRef.current = null;
        close();
      }, TAP_CLOSE_DELAY);
    },
    [close, clearTapTimer, zoom],
  );

  // 统一 click：图片外空白立即关闭（放大态也一样）；图片内走点按语义。
  // 拖动超过 5px 不当作点击。
  const handleStageClick = useCallback(
    (e: React.MouseEvent) => {
      // pointerup 已即时处理过的触屏双击：吞掉浏览器随后补发的 click，
      // 否则会再走一遍点按语义导致二次切换或误关。
      // 但仅当落点仍在图片上才吞——若用户双击放大后立刻点空白想关闭，
      // 落点不是图片则应继续走下面的空白关闭，不能被 suppress 窗口误吞。
      const target = e.target;
      const startedOnImage = pointerDownTargetRef.current?.closest("img") != null;
      const targetIsImage =
        target instanceof Element && target.closest("img") !== null;
      if (
        performance.now() - suppressClickRef.current < 500 &&
        (targetIsImage || startedOnImage)
      ) {
        e.stopPropagation();
        pointerDownTargetRef.current = null;
        pointerDownPos.current = null;
        return;
      }

      if (targetIsImage || startedOnImage) {
        handleTapClose(e);
        return;
      }

      e.stopPropagation();
      pointerDownTargetRef.current = null;
      if (pointerDownPos.current) {
        const dx = Math.abs(e.clientX - pointerDownPos.current.x);
        const dy = Math.abs(e.clientY - pointerDownPos.current.y);
        pointerDownPos.current = null;
        if (dx >= 5 || dy >= 5) return;
      }

      clearTapTimer();
      lastTapRef.current = null;
      close();
    },
    [close, clearTapTimer, handleTapClose],
  );

  // 原生 dblclick 兜底（鼠标/触控板）；触屏双击已被上面的 tap 逻辑处理时忽略。
  const handleDoubleClick = useCallback(
    (e: React.MouseEvent) => {
      e.stopPropagation();
      if (performance.now() - suppressDblClickRef.current < 500) return;
      zoom.toggleZoomAt(e.clientX, e.clientY);
    },
    [zoom],
  );

  const handleOverlayClick = useCallback(
    (event: React.MouseEvent) => {
      // 只关闭真正的遮罩点击；页码/工具栏等子元素冒泡不上来
      if (event.target !== event.currentTarget) return;
      close();
    },
    [close],
  );

  const handleToggleStarred = useCallback(() => {
    if (entry) {
      const newStarred = !entry.starred;
      markAsStarred(
        { id: entry.id, starred: newStarred },
        {
          onSuccess: () => {
            updateEntryStarred(newStarred);
          },
        },
      );
    }
  }, [entry, markAsStarred, updateEntryStarred]);

  const publishedAt = entry?.publishedAt
    ? formatRelativeTime(entry.publishedAt, t)
    : null;

  /**
   * 切到下一条目时给一条简洁提示（来源 + 标题）。
   * 只在「画廊里跨条目」时出现 —— 同一条目内切图不需要提示（用户 2026-09-17 要求）。
   */
  const hasGallery = gallery.length > 1;
  const [switchHint, setSwitchHint] = useState<string | null>(null);
  const lastHintedEntryRef = useRef<string | null>(null);
  useEffect(() => {
    if (!isOpen || !hasGallery || !entry) return;
    if (lastHintedEntryRef.current === null) {
      lastHintedEntryRef.current = entry.id;
      return;
    }
    if (lastHintedEntryRef.current === entry.id) return;
    lastHintedEntryRef.current = entry.id;
    const source = feed?.title ? `${feed.title} · ` : "";
    setSwitchHint(`${source}${displayTitle || ""}`.trim());
    const timer = setTimeout(() => setSwitchHint(null), 1800);
    return () => clearTimeout(timer);
  }, [entry, feed, hasGallery, isOpen, displayTitle]);

  return (
    <AnimatePresence onExitComplete={reset}>
      {isOpen && (
        <motion.div
          initial={{ opacity: 0 }}
          animate={{ opacity: 1 }}
          exit={{ opacity: 0 }}
          transition={{ duration: 0.2 }}
          className="fixed inset-0 z-50 flex flex-col bg-black/90 h-dvh"
          role="dialog"
          aria-modal="true"
          data-overlay
          onClick={handleOverlayClick}
        >
          {/* Content container */}
          <div className="flex min-h-0 flex-1 flex-col">
            {/* Top right buttons */}
            <div className="absolute right-[calc(1rem+env(safe-area-inset-right,0px))] top-[calc(1rem+env(safe-area-inset-top,0px))] z-10 flex gap-2">
              {/* Star button */}
              <button
                type="button"
                className={cn(
                  "flex size-10 items-center justify-center rounded-full bg-white/10 text-white transition-colors hover:bg-white/20",
                  entry?.starred &&
                    "bg-amber-500/20 text-amber-500 hover:bg-amber-500/30",
                )}
                onClick={(e) => {
                  e.stopPropagation();
                  handleToggleStarred();
                }}
                title={
                  entry?.starred
                    ? t("entry.remove_from_starred")
                    : t("entry.add_to_starred")
                }
              >
                <svg
                  className="size-5"
                  viewBox="0 0 24 24"
                  fill={entry?.starred ? "currentColor" : "none"}
                  stroke="currentColor"
                  strokeWidth={2}
                >
                  <path
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    d="M12 2l3.09 6.26L22 9.27l-5 4.87 1.18 6.88L12 17.77l-6.18 3.25L7 14.14 2 9.27l6.91-1.01L12 2z"
                  />
                </svg>
              </button>
              {/* Open original page */}
              {entry?.url && (
                <a
                  href={entry.url}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="flex size-10 items-center justify-center rounded-full bg-white/10 text-white transition-colors hover:bg-white/20"
                  onClick={(e) => e.stopPropagation()}
                >
                  <svg
                    className="size-5"
                    fill="none"
                    viewBox="0 0 24 24"
                    stroke="currentColor"
                  >
                    <path
                      strokeLinecap="round"
                      strokeLinejoin="round"
                      strokeWidth={2}
                      d="M10 6H6a2 2 0 00-2 2v10a2 2 0 002 2h10a2 2 0 002-2v-4M14 4h6m0 0v6m0-6L10 14"
                    />
                  </svg>
                </a>
              )}
              {/* Close button */}
              <button
                type="button"
                className="flex size-10 items-center justify-center rounded-full bg-white/10 text-white transition-colors hover:bg-white/20"
                onClick={close}
              >
                <svg
                  className="size-6"
                  fill="none"
                  viewBox="0 0 24 24"
                  stroke="currentColor"
                >
                  <path
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    strokeWidth={2}
                    d="M6 18L18 6M6 6l12 12"
                  />
                </svg>
              </button>
            </div>

            {/* 顶部安全区：右上角按钮占 16–56px，再留 8px；图片再高再宽也不压按钮、不顶到视口顶 */}
            <div
              aria-hidden
              className="h-[calc(4rem+env(safe-area-inset-top,0px))] shrink-0"
            />

            {/* Image carousel：relative 让左右箭头的 top-1/2 按图片区（不含底部信息栏）居中 */}
            <div className="relative flex min-h-0 flex-1 items-center justify-center safe-area-x">
              {images.length === 1 ? (
                <motion.div
                  initial={{ scale: 0.9, opacity: 0 }}
                  animate={{ scale: 1, opacity: 1 }}
                  exit={{ scale: 0.9, opacity: 0 }}
                  transition={{ duration: 0.2 }}
                  className="relative flex size-full touch-none items-center justify-center"
                  ref={zoom.containerRef}
                  {...zoom.handlers}
                  onDoubleClick={handleDoubleClick}
                  onPointerDown={(e) => {
                    handleCarouselPointerDown(e);
                    zoom.handlers.onPointerDown?.(e);
                  }}
                  onPointerUp={handleStagePointerUp}
                  onPointerCancel={handleStagePointerCancel}
                  onClick={handleStageClick}
                >
                  <AuthedImage
                    ref={zoom.imageRef}
                    src={images[0]}
                    alt=""
                    draggable={false}
                    onLoad={zoom.onImageLoad}
                    className="max-h-full max-w-full object-contain"
                    style={zoom.style}
                  />
                  {/* Video play overlay */}
                  {isVideoThumbnail(entry?.thumbnailUrl) && entry?.url && (
                    <a
                      href={entry.url}
                      target="_blank"
                      rel="noopener noreferrer"
                      className="absolute flex items-center justify-center transition-transform hover:scale-110"
                      onClick={(e) => e.stopPropagation()}
                    >
                      <Play className="size-20 fill-white text-white drop-shadow-lg" />
                    </a>
                  )}
                </motion.div>
              ) : (
                <div
                  ref={zoom.containerRef}
                  className="size-full min-h-0 touch-none"
                  {...zoom.handlers}
                  onDoubleClick={handleDoubleClick}
                  onPointerUp={handleStagePointerUp}
                  onPointerCancel={handleStagePointerCancel}
                  onClick={handleStageClick}
                >
                <div
                  ref={emblaRef}
                  className="size-full min-h-0 overflow-hidden touch-manipulation"
                  style={{ touchAction: "none" }}
                  onPointerDown={handleCarouselPointerDown}
                  onClick={handleStageClick}
                >
                  <div className="flex size-full min-h-0 touch-pan-y will-change-transform">
                    {images.map((src, index) => (
                      <div
                        key={src}
                        className="flex min-h-0 min-w-0 flex-[0_0_100%] items-center justify-center px-0 will-change-transform sm:px-2 lg:px-4"
                      >
                        <AuthedImage
                          ref={index === currentIndex ? zoom.imageRef : undefined}
                          src={src}
                          alt=""
                          draggable={false}
                          onLoad={
                            index === currentIndex ? zoom.onImageLoad : undefined
                          }
                          className="max-h-full max-w-full object-contain"
                          style={index === currentIndex ? zoom.style : undefined}
                          loading={
                            Math.abs(index - currentIndex) <= 1
                              ? "eager"
                              : "lazy"
                          }
                        />
                      </div>
                    ))}
                  </div>
                </div>
                </div>
              )}

              {/* Navigation arrows —— 同条目多图，或画廊里还有别的条目时都要出现 */}
              {(images.length > 1 || gallery.length > 1) && (
                <>
                  <button
                    type="button"
                    className={cn(
                      "absolute left-4 top-1/2 z-10 flex size-10 -translate-y-1/2 items-center justify-center rounded-full bg-white/10 text-white transition-colors",
                      currentIndex === 0 && galleryIndex === 0
                        ? "invisible"
                        : "hover:bg-white/20",
                    )}
                    onClick={(e) => {
                      e.stopPropagation();
                      // 画廊里退到尽头时，交给 store 切到上一个条目（embla 只管本条目的图）
                      if (currentIndex === 0 && galleryIndex > 0) {
                        prev();
                        return;
                      }
                      emblaApi?.scrollPrev();
                    }}
                    disabled={currentIndex === 0 && galleryIndex === 0}
                  >
                    <svg
                      className="size-6"
                      fill="none"
                      viewBox="0 0 24 24"
                      stroke="currentColor"
                    >
                      <path
                        strokeLinecap="round"
                        strokeLinejoin="round"
                        strokeWidth={2}
                        d="M15 19l-7-7 7-7"
                      />
                    </svg>
                  </button>
                  <button
                    type="button"
                    className={cn(
                      "absolute right-4 top-1/2 z-10 flex size-10 -translate-y-1/2 items-center justify-center rounded-full bg-white/10 text-white transition-colors",
                      currentIndex === images.length - 1 &&
                      galleryIndex === gallery.length - 1
                        ? "invisible"
                        : "hover:bg-white/20",
                    )}
                    onClick={(e) => {
                      e.stopPropagation();
                      // 图片切到头 → 跳到下一条目（用户要的就是这个）
                      if (
                        currentIndex === images.length - 1 &&
                        galleryIndex < gallery.length - 1
                      ) {
                        next();
                        return;
                      }
                      emblaApi?.scrollNext();
                    }}
                    disabled={
                      currentIndex === images.length - 1 &&
                      galleryIndex === gallery.length - 1
                    }
                  >
                    <svg
                      className="size-6"
                      fill="none"
                      viewBox="0 0 24 24"
                      stroke="currentColor"
                    >
                      <path
                        strokeLinecap="round"
                        strokeLinejoin="round"
                        strokeWidth={2}
                        d="M9 5l7 7-7 7"
                      />
                    </svg>
                  </button>
                </>
              )}
            </div>

            {/* 跨条目切换的简洁提示（来源 · 标题），1.8s 自动消失 */}
            <AnimatePresence>
              {switchHint && (
                <motion.div
                  initial={{ opacity: 0, y: -8 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: -8 }}
                  transition={{ duration: 0.18 }}
                  className="pointer-events-none absolute left-1/2 top-[calc(1rem+env(safe-area-inset-top,0px))] z-20 max-w-[min(80vw,32rem)] -translate-x-1/2 truncate rounded-full bg-black/70 px-4 py-1.5 text-sm text-white/90 backdrop-blur-sm"
                >
                  {switchHint}
                </motion.div>
              )}
            </AnimatePresence>

            {/* 底部玻璃控制条：标题 + 来源时间 + 计数一行，下方缩略图条。
                参与 flex 布局（不 absolute 盖在图片上），短屏也不会挡住主图底部 / 吞掉点击。
                只留「这条是什么、现在在第几张」，正文留给正文页，不在灯箱里堆长文。 */}
            <div
              className="relative z-10 shrink-0 px-3 pb-[max(0.75rem,env(safe-area-inset-bottom,0px))] pt-2 sm:px-6"
              onClick={(e) => e.stopPropagation()}
            >
              <div className="mx-auto max-w-3xl rounded-2xl border border-white/15 bg-white/10 px-4 py-3 backdrop-blur-[20px] backdrop-saturate-150">
                <div className="flex flex-wrap items-baseline gap-x-3 gap-y-1">
                  {displayTitle && (
                    <h2 className="min-w-0 flex-1 basis-full truncate text-sm font-medium text-white sm:basis-0 sm:text-[15px]">
                      {displayTitle}
                    </h2>
                  )}
                  {/* 来源 · 时间 */}
                  <div className="flex min-w-0 items-center gap-1.5 text-xs text-white/60">
                    <span className="truncate">
                      {feed?.title || t("entry.unknown_feed")}
                    </span>
                    {publishedAt && (
                      <>
                        <span className="shrink-0">·</span>
                        <span className="shrink-0">{publishedAt}</span>
                      </>
                    )}
                  </div>
                  {/* 计数：条目内第几张 · 画廊里第几条（能跨条目浏览时才有意义） */}
                  {(images.length > 1 || gallery.length > 1) && (
                    <div className="ml-auto flex shrink-0 items-center gap-1.5 text-xs tabular-nums text-white/80">
                      {images.length > 1 && (
                        <span>
                          {currentIndex + 1} / {images.length}
                        </span>
                      )}
                      {images.length > 1 && gallery.length > 1 && (
                        <span className="text-white/40">·</span>
                      )}
                      {gallery.length > 1 && (
                        <span data-testid="gallery-counter">
                          {galleryIndex + 1} / {gallery.length}
                        </span>
                      )}
                    </div>
                  )}
                </div>

                {/* 多图条目：底部缩略图画廊（全部图片一排，当前张高亮，点任意一张直达） */}
                {images.length > 1 && (
                  <div
                    data-testid="lightbox-thumb-strip"
                    className="mt-2.5 flex gap-1.5 overflow-x-auto [-ms-overflow-style:none] [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
                  >
                    {images.map((src, index) => {
                      const active = index === currentIndex;
                      return (
                        <button
                          key={`${src}-${index}`}
                          type="button"
                          ref={active ? activeThumbRef : undefined}
                          data-testid={`lightbox-thumb-${index}`}
                          data-active={active ? "true" : undefined}
                          aria-label={t("entry.image_thumb_index", {
                            index: index + 1,
                            total: images.length,
                          })}
                          aria-current={active ? "true" : undefined}
                          onClick={(e) => {
                            e.stopPropagation();
                            setIndex(index);
                            emblaApi?.scrollTo(index);
                          }}
                          className={cn(
                            "relative h-10 w-10 shrink-0 overflow-hidden rounded-lg bg-white/10 transition-opacity duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-white sm:h-11 sm:w-11",
                            active
                              ? "ring-2 ring-white"
                              : "opacity-55 hover:opacity-100",
                          )}
                        >
                          <AuthedImage
                            src={src}
                            alt=""
                            draggable={false}
                            loading="lazy"
                            className="size-full object-cover"
                          />
                        </button>
                      );
                    })}
                  </div>
                )}
              </div>
            </div>
          </div>
        </motion.div>
      )}
    </AnimatePresence>
  );
}
