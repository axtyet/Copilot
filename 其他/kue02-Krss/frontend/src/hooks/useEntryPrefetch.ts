/**
 * 「条目进视口就后台预载」的接入层：视口观测 → 入队 → 跑请求 → 写回缓存。
 *
 * 与正文页（`useReadability` / `useAISummary` / `useAITranslation`）的分工：
 * 本 hook 只负责**提前**把活干完，并把结果放到正文页会读的地方：
 *   - 正文 → 后端 `readableContent` 落库 + 写进 react-query 的 `["entry", id]` 与
 *     `["entries"]` 缓存（打开时 `useEntry` 直接命中 ⇒ 零等待）
 *   - 摘要 → 后端 AI 缓存（打开时 `streamSummary` 直接回 `{cached:true}` 秒出）
 *   - 翻译 → 只叫后端「后台翻好落缓存」（50-1：不占长连接；打开时流式接口命中缓存）
 *   - 图片 → 头几张顺带 warm 进后端代理缓存（50-2）
 *
 * 全程静默：失败不弹 toast。打开路径上那两条「已自动开启阅读模式 / 正在翻译」
 * 的提示**原样保留** —— 那是「打开」这个动作的交代，不是预载的。
 */

import { useEffect, useRef, type RefObject } from "react";
import { queryClient } from "@/lib/queryClient";
import {
  fetchCachedTranslations,
  fetchReadableContent,
  streamSummary,
  warmTranslate,
} from "@/api";
import { PrefetchQueue } from "@/services/prefetch-queue";
import { translationActions } from "@/stores/translation-store";
import { warmEntryImages } from "@/lib/warm-images";
import {
  buildPrefetchTask,
  summaryWorthPrefetching,
  translateWorthPrefetching,
  type PrefetchContext,
  type PrefetchPlan,
} from "@/services/entry-prefetch-plan";
import type { Entry, Feed } from "@/types/api";

/** 固定并发（2026-12-25 起设置项已移除，统一固定为 5）：正文抓取是网络往返，摘要/翻译是模型往返，都不适合一屏几十条齐发 */
export const DEFAULT_PREFETCH_CONCURRENCY = 5;
/** 上限（设置项已移除，固定档 5 即上限 —— 再高对模型通道没有意义） */
export const MAX_PREFETCH_CONCURRENCY = 5;

/** 视口预热距离：比 `useScrollMarkRead` 的判定带更远，让请求在用户点到之前就跑完 */
const PREFETCH_ROOT_MARGIN = "400px 0px";

interface UseEntryPrefetchOptions {
  /** 列表里已加载的条目（按列表顺序，顺序即优先级） */
  entries: Entry[];
  /** feedId → feed（订阅级三态覆盖） */
  feedsById: Map<string, Feed>;
  context: PrefetchContext;
  /** 滚动容器（null = 文档滚动，与 `scroll-surface` 的口径一致） */
  intersectionRoot: HTMLElement | null;
  /** 列表视口节点（观察它里面的 `[data-entry-id]` 行） */
  contentRootRef: RefObject<HTMLElement | null>;
  /** 总开关（设置项）；关掉 = 回到「点开才抓」的行为 */
  enabled: boolean;
  /** 换列表 / 换视图时变，用来把在跑的预载整个撤掉 */
  resetKey: string;
  concurrency?: number;
}

/**
 * 预载等译文落缓存的上限：翻译明确失败时立刻回退源内容做摘要，不占死队列；
 * 超时仍 pending（translating / 无结论）或本轮被取消时跳过摘要预取，留给正文页在
 * translationSettled 后生成（useAISummary 的 gateReady 会等翻译收敛）。
 */
const PREFETCH_TRANSLATION_WAIT_MS = 45_000;
const PREFETCH_TRANSLATION_POLL_MS = 500;

function sleepWithSignal(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    if (signal.aborted) {
      resolve();
      return;
    }
    const timer = setTimeout(() => {
      signal.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    const onAbort = () => {
      clearTimeout(timer);
      resolve();
    };
    signal.addEventListener("abort", onAbort, { once: true });
  });
}

/** 等译文的结果：拿到译文 / 明确失败（含 done 无译文）/ 超时仍 pending 或被取消 */
type PrefetchedTranslation =
  | { status: "translated"; content: string }
  | { status: "failed" }
  | { status: "pending" };

/**
 * 等一条后台翻译落缓存并返回译文 HTML。
 * 没起翻译任务时不会调用；调用后轮询短连接（不开 SSE），直到拿到译文、判定失败或超时。
 * 注意区分「失败」与「超时仍 pending」：前者回退源正文做摘要，后者本轮不做摘要预取。
 */
async function waitForPrefetchedTranslation(
  entryId: string,
  isReadability: boolean,
  signal: AbortSignal,
  waitMs: number = PREFETCH_TRANSLATION_WAIT_MS,
): Promise<PrefetchedTranslation> {
  const deadline = Date.now() + waitMs;
  while (Date.now() < deadline && !signal.aborted) {
    try {
      const response = await fetchCachedTranslations(
        [entryId],
        isReadability,
        signal,
      );
      const content = response.translations?.[entryId]?.content;
      if (content) return { status: "translated", content };
      const status = response.statuses?.[entryId]?.status;
      // 明确失败 / 已结束却没有译文：维持既有回退（源内容摘要），不空等到超时
      if (status === "failed" || status === "done") return { status: "failed" };
    } catch {
      if (signal.aborted) return { status: "pending" };
    }
    const remaining = deadline - Date.now();
    if (remaining <= 0) break;
    await sleepWithSignal(
      Math.min(PREFETCH_TRANSLATION_POLL_MS, remaining),
      signal,
    );
  }
  return { status: "pending" };
}

function translationTitleForEntry(
  entryId: string,
  language: string,
): string | undefined {
  const title = translationActions.get(entryId, language)?.title;
  return title?.trim() ? title : undefined;
}

/**
 * 把一条条目的预载真跑起来。
 * 抽成独立函数是为了能在单测里直接断言「请求顺序 / 缓存回写」，
 * 而不必挂 React 与 IntersectionObserver。
 */
export async function runEntryPrefetch(args: {
  entry: Entry;
  plan: PrefetchPlan;
  context: PrefetchContext;
  signal: AbortSignal;
  onReadable: (entryId: string, html: string) => void;
  /** 等译文落缓存的上限（毫秒）；不传用默认值。抽成参数只为单测能覆盖超时分支 */
  translationWaitMs?: number;
}): Promise<void> {
  const { entry, plan, context, signal, onReadable, translationWaitMs } = args;

  // 1) 阅读模式：先把正文抓回来（后端落库），并写进缓存 ⇒ 打开时零等待
  let readableContent = entry.readableContent;
  if (plan.readerMode && !readableContent && entry.url) {
    readableContent = await fetchReadableContent(entry.id, signal, false, true);
    if (readableContent) onReadable(entry.id, readableContent);
  }

  // 与正文页一致：阅读模式生效时摘要/翻译都基于 readableContent，否则基于源内容
  const useReadable = plan.readerMode && Boolean(readableContent);
  const content = useReadable ? readableContent : entry.content;
  if (!content) return;

  // 2) 翻译（50-1 改法：只叫后端「后台翻好落缓存」，请求立即返回 202，不占长连接）
  //
  // 顺序约束：摘要必须等全文（上面第 1 步）和翻译都完成后再做；如果翻好了，
  // 摘要直接基于译文，输出也跟着是目标语言。
  const wantsTranslate =
    plan.autoTranslate &&
    (await translateWorthPrefetching(entry, context.targetLanguage).catch(
      () => true,
    ));
  let startedTranslate = false;
  if (wantsTranslate) {
    try {
      await warmTranslate({
        entryId: entry.id,
        content,
        title: entry.title ?? undefined,
        isReadability: useReadable,
      });
      startedTranslate = true;
    } catch {
      // 预载失败不该影响别的任务；用户点开时会照旧自己发一次
    }
    // 50-2：顺带把正文头几张图也 warm 进代理缓存（后端落盘后，点开就是毫秒级）；
    // 预载信号随预载任务一起取消（换列表 / 卸载时撤掉在途的低优先级预取）
    warmEntryImages(content, entry.url, undefined, signal);
  }

  // 3) 摘要：等翻译完成后基于译文生成；翻译明确失败时回退当前正文；
  //    超时仍 pending（或本轮被取消）则跳过摘要预取，不把未翻译的源正文摘要写进缓存，
  //    留给正文页在 translationSettled 后生成（useAISummary 的 gateReady 会等翻译收敛）。
  //    结果只落进后端缓存（打开时 streamSummary 会回 {cached:true}）。
  if (plan.autoSummary && summaryWorthPrefetching(entry)) {
    let summaryContent = content;
    let summaryTitle = entry.title ?? undefined;
    if (startedTranslate) {
      const translation = await waitForPrefetchedTranslation(
        entry.id,
        useReadable,
        signal,
        translationWaitMs,
      );
      if (translation.status === "pending") {
        return;
      }
      if (translation.status === "translated") {
        summaryContent = translation.content;
      }
      // failed（含 done 但无译文）：维持现有回退，用源正文生成摘要
      const cachedTitle = translationTitleForEntry(
        entry.id,
        context.targetLanguage,
      );
      if (cachedTitle) summaryTitle = cachedTitle;
    }

    const stream = streamSummary(
      {
        entryId: entry.id,
        content: summaryContent,
        title: summaryTitle,
        isReadability: useReadable,
      },
      signal,
    );
    // 必须把流读完：只取首块就退出会把连接挂在半路，后端那次生成也就白跑了
    for await (const _chunk of stream) void _chunk;
  }
}

export function useEntryPrefetch({
  entries,
  feedsById,
  context,
  intersectionRoot,
  contentRootRef,
  enabled,
  resetKey,
  concurrency = DEFAULT_PREFETCH_CONCURRENCY,
}: UseEntryPrefetchOptions): void {
  const queueRef = useRef<PrefetchQueue | null>(null);
  if (queueRef.current === null) {
    queueRef.current = new PrefetchQueue({
      concurrency: clampConcurrency(concurrency),
    });
  }

  // 设置里调并发时不必重挂观察器，只改运行中的队列
  useEffect(() => {
    queueRef.current?.setConcurrency(clampConcurrency(concurrency));
  }, [concurrency]);

  const contextRef = useRef(context);
  const feedsByIdRef = useRef(feedsById);
  const entriesRef = useRef(entries);

  // 「latest ref」：观察器回调要用**此刻**最新的三态/订阅/列表，
  // 但它只在挂载与换列表时重建，不能把这些塞进依赖数组（那会让观察器反复重挂）。
  // 同步放进 effect 而不是渲染期写 ref（`react-hooks/refs` 规则）。
  useEffect(() => {
    contextRef.current = context;
    feedsByIdRef.current = feedsById;
    entriesRef.current = entries;
  }, [context, feedsById, entries]);

  /**
   * 把抓回来的正文写进两处缓存。定义在组件里但**不放进任何依赖数组** ——
   * 观察器那个 effect 本来就没有依赖，靠 observedRef 比对决定要不要重挂。
   */
  const onReadable = (entryId: string, html: string): void => {
    // 单条缓存 + 列表缓存都补上 readableContent：
    // 打开时 `useEntry` 直接命中；列表里那张卡若也走阅读模式，不必再等一次 GET
    queryClient.setQueryData(["entry", entryId], (old: Entry | undefined) =>
      old ? { ...old, readableContent: html } : old,
    );
    // 只回写真的含这条 id 的列表，并保留各查询原来的 dataUpdatedAt。
    // 否则每次预载正文都会把其它视图（当前不在前台的社媒根视图）刷成「刚更新」，
    // 切回去时激活补同步会被跳过，新条目看不到（2026-11-30 P1）。
    for (const query of queryClient.getQueryCache().findAll({
      queryKey: ["entries"],
    })) {
      const data = query.state.data as
        | { pages: { entries: Entry[] }[] }
        | undefined;
      if (!data?.pages) continue;
      const hit = data.pages.some((page) =>
        page.entries.some((entry) => entry.id === entryId),
      );
      if (!hit) continue;
      const updatedAt = query.state.dataUpdatedAt;
      queryClient.setQueryData<{ pages: { entries: Entry[] }[] }>(
        query.queryKey,
        (old) =>
          old
            ? {
                ...old,
                pages: old.pages.map((page) => ({
                  ...page,
                  entries: page.entries.map((entry) =>
                    entry.id === entryId
                      ? { ...entry, readableContent: html }
                      : entry,
                  ),
                })),
              }
            : old,
        { updatedAt },
      );
    }
  };

  /**
   * 观察器：没有依赖数组 —— ref 的 `current` 变化不会触发重渲，靠这里每次渲染比对
   * 「节点 / 开关 / 列表作用域 / root」是否变化，变了才重挂。
   *
   * 目标没变时**只补挂新行、不重建观察器**：条目是异步到的（首屏 query 回来才渲染），
   * 挂载那一刻列表里一行都没有，只扫一次的话后面所有行都不会被观测到 ——
   * 补扫必须按 DOM 节点去重（`observedNodes`），而「这条已经预载过」按 entryId 记
   * （`enqueued`），两者分开才不会因为补扫而重复预载。
   */
  const observedRef = useRef<{
    node: HTMLElement | null;
    root: HTMLElement | null;
    key: string;
    observer?: IntersectionObserver;
    observedNodes: WeakSet<Element>;
  } | null>(null);

  useEffect(() => {
    const queue = queueRef.current;
    if (!queue) return;

    const node = contentRootRef.current;
    const current = observedRef.current;
    const sameTarget =
      current !== null &&
      current.node === node &&
      current.root === intersectionRoot &&
      current.key === `${resetKey}\u0000${enabled ? "1" : "0"}`;

    if (!enabled || !node || typeof IntersectionObserver === "undefined") {
      if (current) {
        current.observer?.disconnect();
        observedRef.current = null;
      }
      queue.cancelAll();
      return;
    }

    // 目标没变 = 只补挂新渲染出来的行。分岔在这里而不是下面：
    // 下面的重建会把 `enqueued`（本次观察期已预载过）清空，等于让旧行再预载一次。
    if (sameTarget && current) {
      const observer = current.observer;
      if (observer) {
        for (const row of node.querySelectorAll<HTMLElement>("[data-entry-id]")) {
          if (current.observedNodes.has(row)) continue;
          current.observedNodes.add(row);
          observer.observe(row);
        }
      }
      return;
    }

    // 换列表 / 换视图 / 换 root：在跑的一律撤掉（已完成的仍留在后端缓存里，不亏）
    queue.cancelAll();
    current?.observer?.disconnect();

    /** 本次观察期里已经入过队的（滚出再滚回来不重复预载同一条） */
    const enqueued = new Set<string>();
    /** 已挂上观察器的 DOM 节点（同一个 entryId 的新行仍要挂 —— 新行是新节点） */
    const observedNodes = new WeakSet<Element>();

    const observer = new IntersectionObserver(
      (items) => {
        for (const item of items) {
          if (!item.isIntersecting) continue;
          const id = (item.target as HTMLElement).dataset.entryId;
          if (!id || enqueued.has(id)) continue;
          enqueued.add(id);

          const currentEntries = entriesRef.current;
          const entry = currentEntries.find((candidate) => candidate.id === id);
          if (!entry) continue;
          const task = buildPrefetchTask({
            entry,
            feed: feedsByIdRef.current.get(entry.feedId),
            context: contextRef.current,
            run: ({ entry: target, plan, signal }) =>
              runEntryPrefetch({
                entry: target,
                plan,
                context: contextRef.current,
                signal,
                onReadable,
              }),
          });
          if (!task) continue;
          // 优先级取**此刻**列表里的位置（而不是挂载时那份快照 —— 那时列表还是空的）：
          // 按视口顺序先进先出，先看到的条目先预载。
          const index = currentEntries.findIndex(
            (candidate) => candidate.id === id,
          );
          queue.enqueue([task], index >= 0 ? index : Number.MAX_SAFE_INTEGER);
        }
      },
      {
        root: intersectionRoot,
        rootMargin: PREFETCH_ROOT_MARGIN,
        threshold: 0,
      },
    );

    for (const row of node.querySelectorAll<HTMLElement>("[data-entry-id]")) {
      observedNodes.add(row);
      observer.observe(row);
    }

    observedRef.current = {
      node,
      root: intersectionRoot,
      key: `${resetKey}\u00001`,
      observer,
      observedNodes,
    };
  });

  // 卸载时把在跑的撤掉（退避重试的定时器也随之作废）
  useEffect(
    () => () => {
      observedRef.current?.observer?.disconnect();
      observedRef.current = null;
      queueRef.current?.cancelAll();
    },
    [],
  );
}

function clampConcurrency(value: number): number {
  if (!Number.isFinite(value)) return DEFAULT_PREFETCH_CONCURRENCY;
  return Math.min(MAX_PREFETCH_CONCURRENCY, Math.max(1, Math.round(value)));
}