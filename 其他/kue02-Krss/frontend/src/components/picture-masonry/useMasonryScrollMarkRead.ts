import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useMarkManyAsRead, useRemoveFromUnreadList } from "@/hooks/useEntries";
import type { Entry } from "@/types/api";
import type {
  ScrollSurface,
  ScrollViewportRect,
} from "@/components/entry-list/scroll-surface";

const MARK_READ_ON_SCROLL_BATCH_DELAY_MS = 200;
const MARK_READ_ON_SCROLL_GRACE_MS = 1000;

interface UseMasonryScrollMarkReadOptions {
  scrollElement: HTMLElement | null;
  scrollSurface: ScrollSurface;
  entries: Entry[];
  enabled: boolean;
  unreadOnly: boolean;
  hasNextPage: boolean;
  resetKey: string;
  /** R18 保护等场景：命中的条目跳过滚动自动已读，必须主动点开才标。 */
  shouldSkipEntry?: (entry: Entry) => boolean;
}

interface UseMasonryScrollMarkReadResult {
  endPaddingHeight: number;
}

interface AnchorSnapshot {
  id: string;
  top: number;
}

function findVisibleAnchor(
  root: HTMLElement,
  viewport: ScrollViewportRect,
  excludingIds: Set<string>,
): AnchorSnapshot | null {
  let anchor: AnchorSnapshot | null = null;

  for (const item of root.querySelectorAll<HTMLElement>("[data-entry-id]")) {
    const entryId = item.dataset.entryId;
    if (!entryId || excludingIds.has(entryId)) continue;

    const rect = item.getBoundingClientRect();
    if (rect.bottom <= viewport.top || rect.top >= viewport.bottom) continue;
    if (!anchor || rect.top < anchor.top) {
      anchor = { id: entryId, top: rect.top };
    }
  }

  return anchor;
}

function findEntryElement(
  root: HTMLElement,
  entryId: string,
): HTMLElement | null {
  for (const item of root.querySelectorAll<HTMLElement>("[data-entry-id]")) {
    if (item.dataset.entryId === entryId) return item;
  }
  return null;
}

/**
 * 同一条目可能占多个格子（图片视图「多图叠加」关闭时一张图一格）：
 * 只要还有任一格子没滚出顶部（底边仍在视口顶之下），就不算看完，先不标已读。
 * 等最后一个格子也滚出顶部时，那次 IntersectionObserver 回调再放行。
 */
function hasEntryNodeNotScrolledPastTop(
  root: HTMLElement,
  entryId: string,
  rootTop: number,
): boolean {
  for (const item of root.querySelectorAll<HTMLElement>("[data-entry-id]")) {
    if (item.dataset.entryId !== entryId) continue;
    if (item.getBoundingClientRect().bottom > rootTop) return true;
  }
  return false;
}

/** 这一格在条目里的位置：PictureMasonry 在格子上写了 data-entry-tile-index/count，缺省视为单格 */
function readEntryTilePosition(element: HTMLElement): {
  index: number;
  count: number;
} {
  const index = Number(element.dataset.entryTileIndex);
  const count = Number(element.dataset.entryTileCount);
  return {
    index: Number.isInteger(index) && index >= 0 ? index : 0,
    count: Number.isInteger(count) && count > 0 ? count : 1,
  };
}

/** 条目总共会占几格：优先取格子上的 tileCount，兼容老节点时回退扫描已挂载格子 */
function getEntryTileCount(
  root: HTMLElement,
  entryId: string,
  fallback: number,
): number {
  let count = fallback;
  for (const item of root.querySelectorAll<HTMLElement>("[data-entry-id]")) {
    if (item.dataset.entryId !== entryId) continue;
    const parsed = Number(item.dataset.entryTileCount);
    if (Number.isInteger(parsed) && parsed > count) count = parsed;
  }
  return Math.max(count, 1);
}

export function useMasonryScrollMarkRead({
  scrollElement,
  scrollSurface,
  entries,
  enabled,
  unreadOnly,
  hasNextPage,
  resetKey,
  shouldSkipEntry,
}: UseMasonryScrollMarkReadOptions): UseMasonryScrollMarkReadResult {
  const { mutate: markManyAsRead } = useMarkManyAsRead();
  const removeFromUnreadList = useRemoveFromUnreadList();
  const seenEntryIds = useRef(new Set<string>());
  const markedReadIds = useRef(new Set<string>());
  /** 多格条目里已滚出顶部的格子下标（entryId -> Set<tileIndex>)：虚拟化下未挂载的格子不在 DOM 里也能核对 */
  const scrolledPastTiles = useRef(new Map<string, Set<number>>());
  const pendingReadEntryIds = useRef(new Set<string>());
  const batchTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const graceTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const session = useRef(0);
  const graceUntil = useRef(0);
  const [observerVersion, setObserverVersion] = useState(0);
  const endPaddingHeightRef = useRef(0);
  const [scrollLayout, setScrollLayout] = useState({
    viewportHeight: 0,
    naturalContentOverflows: false,
  });
  const scrollElementRef = useRef<HTMLElement | null>(scrollElement);

  const entriesIdentityKey = useMemo(
    () => entries.map((entry) => entry.id).join("\u0000"),
    [entries],
  );
  const hasUnreadEntries = useMemo(
    () =>
      entries.some(
        (entry) => !entry.read && !(shouldSkipEntry?.(entry) ?? false),
      ),
    [entries, shouldSkipEntry],
  );
  const scrollReadEndPadding =
    enabled &&
    hasUnreadEntries &&
    !hasNextPage &&
    scrollLayout.naturalContentOverflows
      ? scrollLayout.viewportHeight
      : 0;
  // 与列表页一致：内容自然超出一屏且无下一页时，滑到底还能再露出约 40% 视口留白。
  const BOTTOM_BLANK_RATIO = 0.4;
  const bottomBlank =
    !hasNextPage && scrollLayout.naturalContentOverflows
      ? Math.round(scrollLayout.viewportHeight * BOTTOM_BLANK_RATIO)
      : 0;
  const endPaddingHeight = Math.max(scrollReadEndPadding, bottomBlank);

  useEffect(() => {
    scrollElementRef.current = scrollElement;
  }, [scrollElement]);
  useEffect(() => {
    endPaddingHeightRef.current = endPaddingHeight;
  }, [endPaddingHeight]);

  const measureScrollLayout = useCallback(() => {
    if (!scrollElement) return;

    const viewportHeight = scrollSurface.getViewportRect().height;
    const naturalScrollHeight = Math.max(
      0,
      scrollSurface.getScrollHeight() - endPaddingHeightRef.current,
    );
    const naturalContentOverflows = naturalScrollHeight > viewportHeight + 1;

    setScrollLayout((current) => {
      if (
        current.viewportHeight === viewportHeight &&
        current.naturalContentOverflows === naturalContentOverflows
      ) {
        return current;
      }

      return { viewportHeight, naturalContentOverflows };
    });
  }, [scrollElement, scrollSurface]);

  useEffect(() => {
    if (!scrollElement) return;

    measureScrollLayout();

    if (typeof ResizeObserver === "undefined") return;

    const observer = new ResizeObserver(measureScrollLayout);
    observer.observe(scrollElement);
    for (const child of Array.from(scrollElement.children)) {
      observer.observe(child);
    }

    return () => {
      observer.disconnect();
    };
  }, [measureScrollLayout, scrollElement]);

  useEffect(() => {
    measureScrollLayout();
  }, [entriesIdentityKey, enabled, hasNextPage, measureScrollLayout]);

  useEffect(() => {
    seenEntryIds.current.clear();
    markedReadIds.current.clear();
    scrolledPastTiles.current.clear();
    pendingReadEntryIds.current.clear();
    session.current += 1;

    if (batchTimer.current) {
      clearTimeout(batchTimer.current);
      batchTimer.current = null;
    }
    if (graceTimer.current) {
      clearTimeout(graceTimer.current);
      graceTimer.current = null;
    }
  }, [resetKey]);

  useEffect(() => {
    seenEntryIds.current.clear();
    markedReadIds.current.clear();
    scrolledPastTiles.current.clear();
    session.current += 1;
  }, [scrollElement]);

  useEffect(() => {
    return () => {
      if (batchTimer.current) {
        clearTimeout(batchTimer.current);
        batchTimer.current = null;
      }
      if (graceTimer.current) {
        clearTimeout(graceTimer.current);
        graceTimer.current = null;
      }
    };
  }, []);

  useEffect(() => {
    if (!enabled) return;

    seenEntryIds.current.clear();
    scrolledPastTiles.current.clear();
    graceUntil.current = Date.now() + MARK_READ_ON_SCROLL_GRACE_MS;
    if (graceTimer.current) {
      clearTimeout(graceTimer.current);
    }
    graceTimer.current = setTimeout(() => {
      graceTimer.current = null;
      setObserverVersion((version) => version + 1);
    }, MARK_READ_ON_SCROLL_GRACE_MS);

    return () => {
      if (graceTimer.current) {
        clearTimeout(graceTimer.current);
        graceTimer.current = null;
      }
    };
  }, [entriesIdentityKey, enabled]);

  const flushReadQueue = useCallback(
    function flushReadQueue() {
      if (batchTimer.current) {
        clearTimeout(batchTimer.current);
        batchTimer.current = null;
      }

      const pendingIds = pendingReadEntryIds.current;
      if (pendingIds.size === 0) return;

      const node = scrollElementRef.current;
      if (!node) {
        batchTimer.current = setTimeout(
          flushReadQueue,
          MARK_READ_ON_SCROLL_BATCH_DELAY_MS,
        );
        return;
      }

      const ids = Array.from(pendingIds);
      pendingIds.clear();

      const idSet = new Set(ids);
      const anchor = findVisibleAnchor(
        node,
        scrollSurface.getViewportRect(),
        idSet,
      );
      const currentSession = session.current;

      markManyAsRead(
        { ids, read: true, skipInvalidate: true },
        {
          onSuccess: () => {
            if (!unreadOnly || session.current !== currentSession) return;

            removeFromUnreadList(idSet);

            if (!anchor) return;
            requestAnimationFrame(() => {
              if (
                session.current !== currentSession ||
                scrollElementRef.current !== node
              )
                return;
              const nextAnchor = findEntryElement(node, anchor.id);
              if (!nextAnchor) return;

              scrollSurface.scrollBy(
                nextAnchor.getBoundingClientRect().top - anchor.top,
              );
            });
          },
          onError: () => {
            for (const id of ids) {
              markedReadIds.current.delete(id);
              seenEntryIds.current.delete(id);
              scrolledPastTiles.current.delete(id);
            }
          },
        },
      );
    },
    [markManyAsRead, removeFromUnreadList, scrollSurface, unreadOnly],
  );

  const queueRead = useCallback(
    (entryId: string) => {
      pendingReadEntryIds.current.add(entryId);
      if (batchTimer.current) return;

      const remainingGraceMs = Math.max(0, graceUntil.current - Date.now());
      batchTimer.current = setTimeout(
        flushReadQueue,
        remainingGraceMs + MARK_READ_ON_SCROLL_BATCH_DELAY_MS,
      );
    },
    [flushReadQueue],
  );

  useEffect(() => {
    if (
      !enabled ||
      !scrollElement ||
      typeof IntersectionObserver === "undefined"
    )
      return;

    const unreadIds = new Set(
      entries
        .filter(
          (entry) => !entry.read && !(shouldSkipEntry?.(entry) ?? false),
        )
        .map((entry) => entry.id),
    );
    if (unreadIds.size === 0) return;

    const observer = new IntersectionObserver(
      (items) => {
        for (const item of items) {
          const target = item.target as HTMLElement;
          const entryId = target.dataset.entryId;
          if (
            !entryId ||
            !unreadIds.has(entryId) ||
            markedReadIds.current.has(entryId)
          )
            continue;

          const rootTop =
            item.rootBounds?.top ?? scrollSurface.getViewportRect().top;
          if (item.isIntersecting) {
            seenEntryIds.current.add(entryId);
            continue;
          }

          // 只处理「已滚出顶部」的格子：从底部离开可视区不算看完
          if (item.boundingClientRect.bottom > rootTop) {
            continue;
          }

          // 记下这一格已滚出顶部（虚拟化下已卸载的格子不在 DOM 里，靠这格账核对）
          const tile = readEntryTilePosition(target);
          let pastTiles = scrolledPastTiles.current.get(entryId);
          if (!pastTiles) {
            pastTiles = new Set<number>();
            scrolledPastTiles.current.set(entryId, pastTiles);
          }
          pastTiles.add(tile.index);

          if (!seenEntryIds.current.has(entryId)) {
            continue;
          }

          // 已挂载的同条目格子里还有没滚出顶部的，继续等
          if (hasEntryNodeNotScrolledPastTop(scrollElement, entryId, rootTop)) {
            continue;
          }

          // 同一条目的每一格都滚出过顶部才整条标读：
          // 多图叠加关闭时一条目占多格，虚拟化下部分格子可能还没挂载（不在 DOM 里），
          // 只看已挂载节点会在上半部分滚出时提前标读、把整条从 unreadOnly 列表里移除。
          const tileCount = getEntryTileCount(scrollElement, entryId, tile.count);
          if (pastTiles.size < tileCount) {
            continue;
          }

          markedReadIds.current.add(entryId);
          queueRead(entryId);
        }
      },
      { root: scrollSurface.getIntersectionRoot(), threshold: 0 },
    );

    const observedItems = new WeakMap<Element, string>();
    const observeEntryItems = () => {
      const viewport = scrollSurface.getViewportRect();
      for (const item of scrollElement.querySelectorAll<HTMLElement>(
        "[data-entry-id]",
      )) {
        const entryId = item.dataset.entryId;
        if (
          !entryId ||
          !unreadIds.has(entryId) ||
          markedReadIds.current.has(entryId)
        )
          continue;
        if (observedItems.get(item) === entryId) continue;

        const itemRect = item.getBoundingClientRect();
        if (itemRect.bottom > viewport.top && itemRect.top < viewport.bottom) {
          seenEntryIds.current.add(entryId);
        }

        if (!observedItems.has(item)) {
          observer.observe(item);
        }
        observedItems.set(item, entryId);
      }
    };

    observeEntryItems();

    const mutationObserver =
      typeof MutationObserver === "undefined"
        ? null
        : new MutationObserver(observeEntryItems);
    mutationObserver?.observe(scrollElement, {
      childList: true,
      subtree: true,
    });

    return () => {
      mutationObserver?.disconnect();
      observer.disconnect();
    };
  }, [
    enabled,
    entries,
    shouldSkipEntry,
    observerVersion,
    queueRead,
    scrollElement,
    scrollSurface,
  ]);

  return { endPaddingHeight };
}
