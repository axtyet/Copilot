import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type RefObject,
} from "react";
import {
  useMarkManyAsRead,
  useRemoveFromUnreadList,
  useRemoveReadEntriesFromUnreadList,
} from "@/hooks/useEntries";
import type { Entry } from "@/types/api";
import type { ScrollSurface } from "./scroll-surface";
import { clearDeferredRemovals, deferEntryRemoval, deferredRemovalIds as getDeferredRemovalIds } from "./deferred-removal";

const MARK_READ_ON_SCROLL_BATCH_DELAY_MS = 200;
const MARK_READ_ON_SCROLL_GRACE_MS = 1000;
/** 「看到即已读」（Folo 语义）下，条目需在视口停留这么久才算读过 */
const MARK_READ_ON_VISIBLE_DWELL_MS = 600;

/**
 * 58-2（用户 2026-10-29「通知视图滚出顶部失效」）：
 * 一个滚动目标可能代表**多条**条目 —— 通知时间线把同一时间桶里太密集的条目吸成
 * 一个「小节点 + N 条」的簇，那些条目完全没有自己的 DOM 节点（`[data-entry-id]`），
 * IntersectionObserver 永远观察不到，于是滚出顶部也不会标已读。
 * 簇行上挂了 `data-cluster-entry-ids`（仅收起时）；这里把两种目标统一成 id 列表。
 */
function readTargetEntryIds(target: HTMLElement): string[] {
  const single = target.dataset.entryId;
  if (single) return [single];
  const cluster = target.dataset.clusterEntryIds;
  if (!cluster) return [];
  return cluster.split(",").filter(Boolean);
}

/**
 * 脱离文档 / 完全未渲染（display:none 等）的节点：Chrome 的 IntersectionObserver
 * 回调里 `boundingClientRect` 各项均为 0。这种回调不代表「滚出顶部」。
 */
function isZeroBoundingRect(rect: DOMRectReadOnly | undefined): boolean {
  return (
    !!rect &&
    rect.top === 0 &&
    rect.bottom === 0 &&
    rect.left === 0 &&
    rect.right === 0 &&
    rect.width === 0 &&
    rect.height === 0
  );
}

/** 滚动已读的判定时机 */
export type ScrollMarkReadTiming = "scrollPast" | "onVisible";

interface UseScrollMarkReadOptions {
  surface: ScrollSurface;
  contentRootRef: RefObject<HTMLDivElement | null>;
  entries: Entry[];
  enabled: boolean;
  unreadOnly: boolean;
  hasNextPage: boolean;
  resetKey: string;
  /** 滚出顶部才算读过（默认）／进入视口停留片刻就算读过（Folo 语义） */
  timing?: ScrollMarkReadTiming;
  /**
   * 按条目解析滚动判定时机（推荐视图「跟随所属视图」用）：
   * 返回 null = 该条目不参与滚动 / 停留自动标已读；不传则整列表统一按 `timing`。
   */
  entryTiming?: (entry: Entry) => ScrollMarkReadTiming | null;
  /**
   * 返回 true 的条目**永不**参与滚动/停留自动标已读（R18 保护用：
   * 被模糊的内容除非用户主动点进正文，否则滑过去不算消费）。
   * 显式操作（点进详情、手动标已读）不受影响。
   */
  shouldSkipEntry?: (entry: Entry) => boolean;
  /**
   * 20-3（用户 2026-09-18）：标成已读后**先不摘掉**这些条目（默认 true）。
   *
   * 边滚边摘会把下面的条目往上顶（往回滚时最容易看到「位置在跳」）；
   * 推迟到「离开当前列表」时（`resetKey` 变化）一次摘掉 —— 也就是用户要的
   * 「切换离开当前视图 / 换订阅再回来，这些已读条目才消失」。
   */
  deferRemoval?: boolean;
}

interface UseScrollMarkReadResult {
  endPaddingHeight: number;
}

export function useScrollMarkRead({
  surface,
  contentRootRef,
  entries,
  enabled,
  unreadOnly,
  hasNextPage,
  resetKey,
  timing = "scrollPast",
  entryTiming,
  deferRemoval = true,
  shouldSkipEntry,
}: UseScrollMarkReadOptions): UseScrollMarkReadResult {
  const { mutate: markManyAsRead } = useMarkManyAsRead();
  const removeFromUnreadList = useRemoveFromUnreadList();
  const removeReadEntriesFromUnreadList = useRemoveReadEntriesFromUnreadList();
  const seenEntryIds = useRef(new Set<string>());
  const markedReadIds = useRef(new Set<string>());
  /**
   * 20-3：延迟摘除模式下，本段滚动标成已读、但**还没**从「只看未读」列表里摘掉的条目。
   * 离开这个列表（`resetKey` 变化）时一次性摘掉。
   */
  const deferredRemovalIds = useRef(new Set<string>());
  const pendingReadEntries = useRef(new Map<string, number>());
  const dwellTimers = useRef(new Map<string, ReturnType<typeof setTimeout>>());
  const batchTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const graceTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const session = useRef(0);
  const graceUntil = useRef(0);
  /**
   * 「看到即已读」（onVisible）下的连锁问题：
   * 一屏条目停留 600ms 就标已读 → 在「只看未读」列表里被移除 → 列表上移把下一屏顶进视口 →
   * 又停留 600ms 又标已读……用户什么都没做，整列表自己读完消失了（实测 12 秒掉 15 条）。
   * 所以一批标记完成后，必须等用户真的再滚一次才继续判定。
   */
  const awaitingUserScroll = useRef(false);
  /** 自己补偿滚动的时间窗，用来把自己触发的 scroll 事件和用户滚动区分开 */
  const programmaticScrollUntil = useRef(0);
  const [observerVersion, setObserverVersion] = useState(0);
  const endPaddingHeightRef = useRef(0);
  const [scrollLayout, setScrollLayout] = useState({
    containerHeight: 0,
    naturalContentOverflows: false,
  });

  const entriesIdentityKey = useMemo(
    () => entries.map((entry) => entry.id).join("\u0000"),
    [entries],
  );
  /**
   * 22-3：`flushReadQueue` 要知道「这一批 id 在列表里是第几条、条目对象长什么样」，
   * 才能在重拉把条目换掉之后按原位插回去。回调自己不该依赖 `entries`（会跟着每页数据换引用），
   * 所以用 latest ref 取当前值（与 EntryList 里 `scrollKeyRef` 同一套做法）。
   */
  const entriesRef = useRef(entries);
  entriesRef.current = entries;
  /** 按条目解析出的时机（仅 entryTiming 模式）；null = 整列表统一按 timing */
  const timingByEntryId = useMemo(() => {
    if (!entryTiming) return null;
    const map = new Map<string, ScrollMarkReadTiming>();
    for (const entry of entries) {
      const entryMode = entryTiming(entry);
      if (entryMode) map.set(entry.id, entryMode);
    }
    return map;
  }, [entries, entryTiming]);
  const timingForEntryId = useCallback(
    (entryId: string): ScrollMarkReadTiming | null => {
      if (timingByEntryId) return timingByEntryId.get(entryId) ?? null;
      return timing;
    },
    [timingByEntryId, timing],
  );
  const hasUnreadEntries = useMemo(
    () =>
      entries.some(
        (entry) =>
          !entry.read &&
          !shouldSkipEntry?.(entry) &&
          (timingByEntryId ? timingByEntryId.has(entry.id) : true),
      ),
    [entries, shouldSkipEntry, timingByEntryId],
  );
  /** 「滚动标已读」需要把最后几条能继续滚过判定线，预留一整屏高度 */
  const scrollReadEndPadding =
    enabled &&
    hasUnreadEntries &&
    !hasNextPage &&
    scrollLayout.naturalContentOverflows
      ? scrollLayout.containerHeight
      : 0;
  /**
   * 第二栏体验优化（用户 2026-12-23）：列表滑到底后还能继续下滚，露出约半屏（≈40vh）空白，
   * 避免最后一条紧贴底边。只在「内容自然就超出一屏（可滚动）且已无下一页」时生效 ——
   * 短列表不制造多余滚动条。与滚动标已读的预留取**较大值**，避免两条空白叠加成两屏。
   */
  const BOTTOM_BLANK_RATIO = 0.4;
  const bottomBlank =
    !hasNextPage && scrollLayout.naturalContentOverflows
      ? Math.round(scrollLayout.containerHeight * BOTTOM_BLANK_RATIO)
      : 0;
  const endPaddingHeight = Math.max(scrollReadEndPadding, bottomBlank);

  useEffect(() => {
    endPaddingHeightRef.current = endPaddingHeight;
  }, [endPaddingHeight]);

  const measureScrollLayout = useCallback(() => {
    const contentRoot = contentRootRef.current;
    if (!contentRoot) return;

    const containerHeight = surface.getViewportRect().height;
    const naturalScrollHeight = Math.max(
      0,
      contentRoot.scrollHeight - endPaddingHeightRef.current,
    );
    const naturalContentOverflows = naturalScrollHeight > containerHeight + 1;

    setScrollLayout((current) => {
      if (
        current.containerHeight === containerHeight &&
        current.naturalContentOverflows === naturalContentOverflows
      ) {
        return current;
      }

      return { containerHeight, naturalContentOverflows };
    });
  }, [contentRootRef, surface]);

  useEffect(() => {
    const contentRoot = contentRootRef.current;
    if (!contentRoot) return;

    measureScrollLayout();
    const handleResize = () => measureScrollLayout();
    if (surface.kind === "document") {
      window.addEventListener("resize", handleResize);
    }

    if (typeof ResizeObserver === "undefined") {
      return () => window.removeEventListener("resize", handleResize);
    }

    const observer = new ResizeObserver(measureScrollLayout);
    observer.observe(contentRoot);
    for (const child of Array.from(contentRoot.children)) {
      observer.observe(child);
    }

    return () => {
      observer.disconnect();
      window.removeEventListener("resize", handleResize);
    };
  }, [contentRootRef, measureScrollLayout, surface.kind]);

  useEffect(() => {
    measureScrollLayout();
  }, [entriesIdentityKey, enabled, hasNextPage, measureScrollLayout]);

  useEffect(() => {
    /**
     * 20-3：离开这个列表（换订阅 / 换视图 / 换内容类型 —— `resetKey` 就是这三样的组合）时，
     * 把上一段滚动标掉的条目**一次摘掉**：回来时它们就不在了。
     * 这就是用户要的「切换离开当前视图、或换订阅再回来，这些已读条目才消失」——
     * 延迟摘除模式下 flush 阶段不摘（否则条目被往上顶）。
     *
     * 24-1：点开看过的条目（EntryContent 卸载时记的）也在同一张记账里，
     * 一起摘 —— 否则它们会一直留在缓存里不消失。
     */
    const pendingIds = new Set<string>([
      ...deferredRemovalIds.current,
      ...getDeferredRemovalIds(),
    ]);
    if (pendingIds.size > 0) {
      removeFromUnreadList(pendingIds);
      deferredRemovalIds.current.clear();
    }

    /**
     * 兜底：把「只看未读」缓存里所有 read=true 的条目一并摘掉。
     * 解决「点开条目」路径（EntryContent 卸载走 deferUnreadRemovals）和「滚动批次还没落账
     * 就导航」竞态下的漏记账 —— 这些已读条目会留在 unreadOnly 缓存里，表现为「已读却不消失」，
     * 只有刷新或重拉才清。离开列表时按 read 扫一遍，谁读过就统一摘，不依赖具体 id 记账。
     */
    removeReadEntriesFromUnreadList();

    // 22-3：同时把「先别消失」的记账清掉 —— 这一步之后回来的列表本来就不该再有它们
    clearDeferredRemovals();

    seenEntryIds.current.clear();
    markedReadIds.current.clear();
    pendingReadEntries.current.clear();
    awaitingUserScroll.current = false;
    session.current += 1;

    if (batchTimer.current) {
      clearTimeout(batchTimer.current);
      batchTimer.current = null;
    }
    if (graceTimer.current) {
      clearTimeout(graceTimer.current);
      graceTimer.current = null;
    }
  }, [removeFromUnreadList, removeReadEntriesFromUnreadList, resetKey]);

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

  useEffect(() => {
    if (!enabled) return;

    // 容错：单测里的 surface 桩可能没实现 subscribe
    if (typeof surface.subscribe !== "function") return;

    const unsubscribe = surface.subscribe(() => {
      // 自己为补偿高度做的滚动不算「用户滚了」
      if (Date.now() < programmaticScrollUntil.current) return;
      if (!awaitingUserScroll.current) return;

      awaitingUserScroll.current = false;
      // 重新观察一遍：让此刻在视口里的条目重新开始计时
      setObserverVersion((version) => version + 1);
    });

    return unsubscribe;
  }, [enabled, surface]);

  const flushReadQueue = useCallback(() => {
    if (batchTimer.current) {
      clearTimeout(batchTimer.current);
      batchTimer.current = null;
    }

    const pendingEntries = pendingReadEntries.current;
    if (pendingEntries.size === 0) return;

    const ids = Array.from(pendingEntries.keys());
    const removedHeight = Array.from(pendingEntries.values()).reduce(
      (sum, height) => sum + height,
      0,
    );
    const currentSession = session.current;
    pendingEntries.clear();

    markManyAsRead(
      { ids, read: true, skipInvalidate: true },
      {
        onSuccess: () => {
          if (!unreadOnly || session.current !== currentSession) return;

          /**
           * 20-3（默认档）：**先不摘**。记账到 deferredRemovalIds，等离开这个列表时一起摘。
           * 不摘就不会把下面的条目往上顶，也就不需要「补偿滚动」和「等用户再滚一次」那套自锁。
           *
           * 22-3：光「不摘」还不够 —— 列表内容来自 `["entries"]` 查询，「刷新跑完 / 手动刷新 /
           * 重新聚焦」引发的重拉会把这些已读条目整批换掉。所以同时把条目本体与它在列表里的
           * 下标交给 `deferred-removal`，渲染时按原位插回去（详见那个模块的说明）。
           */
          if (deferRemoval) {
            const list = entriesRef.current;
            const positions = new Map(
              list.map((entry, index) => [entry.id, { entry, index }]),
            );
            for (const id of ids) {
              deferredRemovalIds.current.add(id);
              const position = positions.get(id);
              if (position) {
                // 这一批刚被判成已读（缓存的乐观更新也写了 read=true），记已读态那份
                deferEntryRemoval(id, { ...position.entry, read: true }, position.index);
              }
            }
            return;
          }

          removeFromUnreadList(new Set(ids));
          // 别让「移除 → 顶上来 → 再标」自己转起来
          awaitingUserScroll.current = true;

          if (removedHeight <= 0) return;
          requestAnimationFrame(() => {
            if (session.current !== currentSession) return;
            programmaticScrollUntil.current = Date.now() + 200;
            surface.scrollBy(-removedHeight);
          });
        },
        onError: () => {
          for (const id of ids) {
            markedReadIds.current.delete(id);
            seenEntryIds.current.delete(id);
          }
        },
      },
    );
  }, [markManyAsRead, removeFromUnreadList, surface, unreadOnly, deferRemoval]);

  const queueRead = useCallback(
    (entryId: string, removedHeight: number) => {
      if (!pendingReadEntries.current.has(entryId)) {
        pendingReadEntries.current.set(entryId, removedHeight);
      }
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
    const contentRoot = contentRootRef.current;
    if (
      !enabled ||
      !contentRoot ||
      typeof IntersectionObserver === "undefined"
    ) {
      return;
    }

    const unreadIds = new Set(
      entries
        .filter(
          (entry) =>
            !entry.read &&
            !shouldSkipEntry?.(entry) &&
            timingForEntryId(entry.id) !== null,
        )
        .map((entry) => entry.id),
    );
    if (unreadIds.size === 0) return;

    const viewport = surface.getViewportRect();
    const rootMargin =
      surface.kind === "document"
        ? `-${Math.ceil(viewport.top)}px 0px 0px 0px`
        : "0px";
    const observer = new IntersectionObserver(
      (items) => {
        for (const item of items) {
          const target = item.target as HTMLElement;
          // 节点被 React 替换 / 卸载后（典型：推荐视图里社媒卡离屏占位节点进入
          // inView 后被换成真实卡片，根节点由 div 变为 ContextMenu），浏览器会对
          // 已脱离文档的旧节点补发一次 isIntersecting=false、rect/rootBounds 全 0
          // 的回调。若继续走下面的 `boundingClientRect.bottom <= rootTop` 判定，
          // 刚进过视口的条目会被当成「滚出顶部」立刻标已读（2026-12-26 用户报
          // 推荐视图社媒条目「看到就直接标已读」）。零尺寸节点不做任何已读判定。
          if (!item.isIntersecting && isZeroBoundingRect(item.boundingClientRect)) {
            observer.unobserve(target);
            continue;
          }
          const targetIds = readTargetEntryIds(target).filter((id) =>
            unreadIds.has(id),
          );
          if (targetIds.length === 0) {
            observer.unobserve(target);
            continue;
          }
          const pendingIds = targetIds.filter(
            (id) => !markedReadIds.current.has(id),
          );
          if (pendingIds.length === 0) {
            observer.unobserve(target);
            continue;
          }
          /** 一个簇行 / 一张卡片只挂一个 dwell 计时器（键取第一个未读 id） */
          const dwellKey = `target:${targetIds[0]}`;

          if (item.isIntersecting) {
            for (const id of pendingIds) seenEntryIds.current.add(id);

            // Folo 语义：进入视口后停留片刻即视为已读（按条目解析：只对 onVisible 的条目计时）
            const visiblePendingIds = pendingIds.filter(
              (id) => timingForEntryId(id) === "onVisible",
            );
            if (
              visiblePendingIds.length > 0 &&
              !dwellTimers.current.has(dwellKey)
            ) {
              const timer = setTimeout(() => {
                dwellTimers.current.delete(dwellKey);
                // 上一批刚移除完、用户还没再滚，先不判
                if (awaitingUserScroll.current) return;

                const rect = target.getBoundingClientRect();
                const viewportRect = surface.getViewportRect();
                // 定时器到点后再确认一次仍在视口内（快速划过不留痕）
                if (
                  rect.bottom < viewportRect.top ||
                  rect.top > viewportRect.bottom
                ) {
                  return;
                }

                const stillPending = targetIds.filter(
                  (id) =>
                    !markedReadIds.current.has(id) &&
                    timingForEntryId(id) === "onVisible",
                );
                const height = rect.height || target.offsetHeight || 0;
                stillPending.forEach((id, index) => {
                  markedReadIds.current.add(id);
                  // 簇行整块消失一次，只按一次高度补偿（其余条目不重复累加）
                  queueRead(id, index === 0 ? height : 0);
                });
              }, MARK_READ_ON_VISIBLE_DWELL_MS);

              dwellTimers.current.set(dwellKey, timer);
            }
            continue;
          }

          const pendingDwell = dwellTimers.current.get(dwellKey);
          if (pendingDwell) {
            clearTimeout(pendingDwell);
            dwellTimers.current.delete(dwellKey);
          }

          const rootTop = item.rootBounds?.top ?? surface.getViewportRect().top;
          const passedIds = targetIds.filter(
            (id) =>
              timingForEntryId(id) === "scrollPast" &&
              seenEntryIds.current.has(id) &&
              !markedReadIds.current.has(id),
          );
          if (
            passedIds.length === 0 ||
            item.boundingClientRect.bottom > rootTop
          ) {
            continue;
          }

          const removedHeight =
            target.getBoundingClientRect().height || target.offsetHeight || 0;
          passedIds.forEach((id, index) => {
            markedReadIds.current.add(id);
            queueRead(id, index === 0 ? removedHeight : 0);
          });
        }
      },
      {
        root: surface.getIntersectionRoot(),
        rootMargin,
        threshold: 0,
      },
    );

    const observeTarget = (item: HTMLElement): void => {
      const targetIds = readTargetEntryIds(item).filter((id) =>
        unreadIds.has(id),
      );
      if (targetIds.length === 0) return;
      if (targetIds.every((id) => markedReadIds.current.has(id))) return;

      const viewport = surface.getViewportRect();
      const itemRect = item.getBoundingClientRect();
      if (itemRect.bottom > viewport.top && itemRect.top < viewport.bottom) {
        for (const id of targetIds) seenEntryIds.current.add(id);
      }
      observer.observe(item);
    };

    for (const item of contentRoot.querySelectorAll<HTMLElement>(
      // 58-2：单个条目 + 通知时间线折叠簇（簇里 N 条共用一个 DOM 节点）
      "[data-entry-id], [data-cluster-entry-ids]",
    )) {
      observeTarget(item);
    }

    // 虚拟列表：滚动时视口外的行会被卸载、滚进来的行是新挂载的。IntersectionObserver 只
    // observe 首帧已存在的节点，滚动后新挂上的行永远发现不了，导致「滚动标已读」只覆盖
    // 首屏窗口。用 MutationObserver 监听 contentRoot 子树的新增节点与 data-entry-id 变更，
    // 把新出现的行补 observe（同元素重复 observe 是幂等的，不会重复计数）。
    const mutationObserver = new MutationObserver((records) => {
      for (const record of records) {
        if (record.type === "attributes") {
          if (record.target instanceof HTMLElement) observeTarget(record.target);
          continue;
        }
        record.addedNodes.forEach((node) => {
          if (!(node instanceof HTMLElement)) return;
          if (node.matches("[data-entry-id], [data-cluster-entry-ids]")) {
            observeTarget(node);
          }
          node
            .querySelectorAll<HTMLElement>(
              "[data-entry-id], [data-cluster-entry-ids]",
            )
            .forEach((child) => observeTarget(child));
        });
      }
    });
    mutationObserver.observe(contentRoot, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ["data-entry-id", "data-cluster-entry-ids"],
    });

    return () => {
      observer.disconnect();
      mutationObserver.disconnect();
      for (const timer of dwellTimers.current.values()) clearTimeout(timer);
      dwellTimers.current.clear();
    };
  }, [contentRootRef, entries, enabled, observerVersion, queueRead, surface, timingForEntryId, shouldSkipEntry]);

  return { endPaddingHeight };
}
