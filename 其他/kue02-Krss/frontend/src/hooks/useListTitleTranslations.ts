/**
 * 通用「列表标题翻译」钩子：任何列表视图挂上去，就按**可见性 + 顺序 + 静默**地批量
 * 翻译标题与摘要（写进 `translation-store` 的 list 槽），组件自己再从 store 读译文。
 *
 * ## 为什么单独抽一层
 *
 * 之前的列表标题翻译逻辑长在 `EntryList.tsx` 里（IntersectionObserver + 500ms 防抖 +
 * `translateArticlesBatch`），跟文章列表组件死死耦合。图片 / 视频 / rows 三个视图要复用，
 * 但三边各写一遍必然漂移出「有的视图翻了、有的没翻」。这里把它抽成不依赖具体 DOM 的钩子，
 * 只要求卡片/行上带 `data-entry-id`（值 = entry.id）。
 *
 * ## 四条硬边界（与 `useListTranslations` 同口径）
 *
 * - **按需**：只有过候选门的条目才会被真正送批（见 `enqueueIfEligible` 的依次判定）；
 * - **顺序优先**：`ready` 是集合，但发送前用 `entries` 顺序重排，先看到的先翻；
 * - **全程静默**：失败只记冷却、不弹 toast、不写失败态（列表卡片的失败态交给组件自己决定）；
 * - **可取消**：换列表 / 换语言 / 卸载 ⇒ `cancelBatchTranslations(poolKey)` + 清账本 +
 *   清定时器，旧回调靠 generation 自我作废。
 */

import { useCallback, useEffect, useMemo, useRef } from "react";
import type { RefObject } from "react";
import { translationActions } from "@/stores/translation-store";
import { resolveEntryAutoTranslate } from "@/lib/auto-translate";
import { needsListTranslation } from "@/lib/language-detect-async";
import { stripHtml } from "@/lib/html-utils";
import {
  cancelBatchTranslations,
  translateArticlesBatch,
} from "@/services/translation-service";
import type { Entry, Feed } from "@/types/api";

/** 每次最多提交多少条（后端单批上限 100，默认 50 留余量） */
const DEFAULT_BATCH_SIZE = 50;
/** 防抖：进入可见集合后攒 500ms 再发，避免滚动时每条都单独发一批 */
const DEBOUNCE_MS = 500;
/** 没有滚动容器 / 环境不支持 IntersectionObserver 时，退化为只看前 N 条 */
const FALLBACK_VISIBLE_LIMIT = 20;
/** 失败冷却时长：与 `EntryList` 的列表翻译冷却同口径，过了还能再试一次 */
const COOLDOWN_MS = 5 * 60 * 1000;

export interface UseListTitleTranslationsOptions {
  entries: Entry[];
  feedsById: Map<string, Feed>;
  /** 全局/视图级自动翻译开关 */
  autoTranslate: boolean;
  /** 目标语言，例如 "zh-CN" */
  targetLanguage: string;
  /** 视图是否处于激活状态（非激活不排队） */
  enabled: boolean;
  /** 换列表/换筛选时变化，用于清账本与取消在飞批次 */
  resetKey: string;
  /** 批次池标识，必须每个视图唯一，例如 "picture" / "video" / "rows" */
  poolKey: string;
  /** 列表滚动容器；给了就按 IntersectionObserver 只翻可见附近的行 */
  containerRef?: RefObject<HTMLElement | null>;
  /** 每次最多提交多少条（默认 50，后端单批上限 100） */
  batchSize?: number;
}

/** 本轮（同一个 resetKey 生命周期）的账本，全部放在 ref 里，避免异步回调读陈旧快照 */
interface HookState {
  /** 已处理过（已翻 / 已排队 / 判定不用翻 / 失败冷却）的条目 id，避免重复处理 */
  handled: Set<string>;
  /** 失败冷却：条目 id → 冷却到期时间戳（毫秒），过期后允许重试 */
  cooldown: Map<string, number>;
  /** 通过全部候选门、等待送批的条目 id（发送前按 entries 顺序重排） */
  ready: Set<string>;
  /** 语言检测结果缓存：entryId → 是否需要翻（避免同一 id 反复 await） */
  needsCache: Map<string, boolean>;
  /** 正在检测中的条目（防止并发重复 await 同一条） */
  detecting: Set<string>;
  /** IntersectionObserver 观察到的、进入过可见区的条目 id */
  visible: Set<string>;
  /** 换列表时自增，旧一轮的回调据此自我作废 */
  generation: number;
}

function createInitialState(): HookState {
  return {
    handled: new Set<string>(),
    cooldown: new Map<string, number>(),
    ready: new Set<string>(),
    needsCache: new Map<string, boolean>(),
    detecting: new Set<string>(),
    visible: new Set<string>(),
    generation: 0,
  };
}

/**
 * 列表标题/摘要批量翻译钩子。挂上即生效，靠 `enabled` / `autoTranslate` / 语言检测
 * 三道门兜底，不需要调用方自己判断「这条要不要翻」。
 */
export function useListTitleTranslations(
  options: UseListTitleTranslationsOptions,
): void {
  const {
    entries,
    feedsById,
    autoTranslate,
    targetLanguage,
    enabled,
    resetKey,
    poolKey,
    containerRef,
    batchSize,
  } = options;

  const resolvedBatchSize = batchSize ?? DEFAULT_BATCH_SIZE;

  const stateRef = useRef<HookState>(createInitialState());
  /** 防抖计时器（合并同一批入队的多次 scheduleFlush） */
  const debounceTimerRef = useRef<number | null>(null);
  /** 失败冷却到期后的重试计时器（resetKey / 卸载时统一清掉） */
  const retryTimersRef = useRef<Set<number>>(new Set());
  /**
   * `enqueueIfEligible` 的稳定引用：`flush` 定义在它之前（避免两个 useCallback
   * 循环依赖），冷却到期后的重试通过 ref 回到它，不把 flush 的依赖链拉长。
   */
  const enqueueRef = useRef<(entry: Entry, generation: number) => void>(
    () => {},
  );
  /** 每个 generation 只允许一个送批循环在跑，避免并发多批互相 abort */
  const flushStateRef = useRef<{ generation: number; running: boolean }>({
    generation: -1,
    running: false,
  });

  /**
   * 回调里要读**此刻**的 props（entries / 语言 / 开关 / 订阅表 / 批大小），
   * 不能拿 effect 闭包里那份快照 —— 否则滚动出新条目后还在用旧的 entries 顺序。
   */
  const latestRef = useRef({
    entries,
    feedsById,
    autoTranslate,
    targetLanguage,
    enabled,
    batchSize: resolvedBatchSize,
  });
  useEffect(() => {
    latestRef.current = {
      entries,
      feedsById,
      autoTranslate,
      targetLanguage,
      enabled,
      batchSize: resolvedBatchSize,
    };
  }, [
    entries,
    feedsById,
    autoTranslate,
    targetLanguage,
    enabled,
    resolvedBatchSize,
  ]);

  /**
   * 用「条目 id 串」做 memo key：`entries` 数组引用每次渲染都变（上游 useMemo 未必稳定），
   * 但内容没变时不该重挂观察器。只有 id 序列真的变了才重扫。
   */
  const entriesKey = useMemo(() => {
    if (entries.length === 0) return "";
    let key = String(entries.length);
    for (const entry of entries) key += `|${entry.id}`;
    return key;
  }, [entries]);

  /**
   * 送批核心：反复取「ready 里按 entries 顺序最靠前的 batchSize 条」发一批，await 完再取下一批
   * （顺序优先，绝不并发多批）。失败只记冷却，静默继续下一条目。
   */
  const flush = useCallback(
    async (generation: number): Promise<void> => {
      const fs = flushStateRef.current;
      if (fs.running && fs.generation === generation) return;
      flushStateRef.current = { generation, running: true };
      try {
        while (stateRef.current.generation === generation) {
          const state = stateRef.current;
          const ordered = latestRef.current.entries.filter((entry) =>
            state.ready.has(entry.id),
          );
          if (ordered.length === 0) break;
          const batch = ordered.slice(0, latestRef.current.batchSize);
          for (const entry of batch) state.ready.delete(entry.id);
          const items = batch.map((entry) => ({
            id: entry.id,
            title: entry.title ?? "",
            summary: entry.content
              ? stripHtml(entry.content).slice(0, 200)
              : null,
          }));
          try {
            await translateArticlesBatch(
              items,
              latestRef.current.targetLanguage,
              poolKey,
            );
          } catch (error) {
            if (stateRef.current.generation !== generation) break;
            // 取消不是失败：直接收工，等新一代接管
            if (error instanceof Error && error.name === "AbortError") break;
            // 静默：这批记冷却（5 分钟），冷却期内不再试；到点后放回候选，
            // 免得一次网络抖动让整屏标题永远停在原文。
            for (const entry of batch) {
              stateRef.current.cooldown.set(entry.id, Date.now() + COOLDOWN_MS);
              stateRef.current.handled.delete(entry.id);
              const timer = window.setTimeout(() => {
                retryTimersRef.current.delete(timer);
                const current = stateRef.current;
                if (current.generation !== generation) return;
                current.cooldown.delete(entry.id);
                current.visible.delete(entry.id);
                enqueueRef.current(entry, generation);
              }, COOLDOWN_MS);
              retryTimersRef.current.add(timer);
            }
          }
        }
      } finally {
        if (flushStateRef.current.generation === generation) {
          flushStateRef.current.running = false;
        }
      }
    },
    [poolKey],
  );

  /** 500ms 防抖：同一 tick 内多条入队只发一次 */
  const scheduleFlush = useCallback(
    (generation: number): void => {
      if (debounceTimerRef.current !== null) {
        window.clearTimeout(debounceTimerRef.current);
      }
      debounceTimerRef.current = window.setTimeout(() => {
        debounceTimerRef.current = null;
        void flush(generation);
      }, DEBOUNCE_MS);
    },
    [flush],
  );

  /**
   * 逐条过候选门，通过就放进 `ready` 并预约送批。
   * 门的顺序固定：enabled → 自动翻译三态 → 用户没手动关 → store 无译文 → 语言检测。
   */
  const enqueueIfEligible = useCallback(
    async (entry: Entry, generation: number): Promise<void> => {
      const state = stateRef.current;
      if (state.generation !== generation) return;
      if (!latestRef.current.enabled) return;
      const cooldownUntil = state.cooldown.get(entry.id);
      if (cooldownUntil !== undefined) {
        if (cooldownUntil > Date.now()) return;
        state.cooldown.delete(entry.id);
      }
      if (state.handled.has(entry.id)) return;

      const {
        targetLanguage: language,
        autoTranslate: globalAuto,
        feedsById: feeds,
      } = latestRef.current;

      // 门 1：自动翻译三态（条目级 > 订阅级 > 全局）
      if (
        !resolveEntryAutoTranslate({
          entry,
          feed: feeds.get(entry.feedId),
          aiSettings: { autoTranslate: globalAuto },
        })
      ) {
        return;
      }
      // 门 2：用户在这一条上手动关掉翻译
      if (translationActions.isDisabled(entry.id)) return;
      // 门 3：store 里 list 槽已有译文标题 ⇒ 不必再翻
      if (translationActions.get(entry.id, language, false)?.title) {
        state.handled.add(entry.id);
        return;
      }
      // 门 4：语言检测（结果按 entry id 缓存，避免重复 await）
      let needs = state.needsCache.get(entry.id);
      if (needs === undefined) {
        if (state.detecting.has(entry.id)) return; // 已有一次检测在路上
        state.detecting.add(entry.id);
        try {
          needs = await needsListTranslation(
            entry.title ?? "",
            stripHtml(entry.content ?? "").slice(0, 200),
            language,
          );
        } catch {
          needs = true; // 检测本身失败就别白丢一次机会，交给后端翻
        } finally {
          state.detecting.delete(entry.id);
        }
        if (state.generation !== generation) return;
        if (!latestRef.current.enabled) return;
        state.needsCache.set(entry.id, needs);
      }
      if (!needs) {
        state.handled.add(entry.id);
        return;
      }
      state.handled.add(entry.id);
      state.ready.add(entry.id);
      scheduleFlush(generation);
    },
    [scheduleFlush],
  );

  useEffect(() => {
    enqueueRef.current = (entry: Entry, generation: number): void => {
      void enqueueIfEligible(entry, generation);
    };
  }, [enqueueIfEligible]);

  /**
   * 换列表 / 换筛选 / 换语言：作废旧回调、清账本、取消该池在飞批次、清定时器。
   * 用 generation 让所有在途的检测 / 送批回调失效。
   */
  useEffect(() => {
    const state = stateRef.current;
    state.generation += 1;
    state.handled.clear();
    state.cooldown.clear();
    for (const timer of retryTimersRef.current) window.clearTimeout(timer);
    retryTimersRef.current.clear();
    state.ready.clear();
    state.needsCache.clear();
    state.detecting.clear();
    state.visible.clear();
    if (debounceTimerRef.current !== null) {
      window.clearTimeout(debounceTimerRef.current);
      debounceTimerRef.current = null;
    }
    return () => {
      // 依赖变化或卸载：作废旧回调并撤掉本池的批次
      state.generation += 1;
      if (debounceTimerRef.current !== null) {
        window.clearTimeout(debounceTimerRef.current);
        debounceTimerRef.current = null;
      }
      for (const timer of retryTimersRef.current) window.clearTimeout(timer);
      retryTimersRef.current.clear();
      cancelBatchTranslations(poolKey);
    };
  }, [resetKey, poolKey, targetLanguage]);

  /**
   * 可见性观察：给了滚动容器就用 IntersectionObserver 只看可见附近的行（进入过就记下），
   * 否则（或 jsdom 不支持 IO）退化为 `entries.slice(0, 20)`。
   * `entries` 变化后要重挂（行节点是新的）；`resetKey` / 语言变化后也要重扫。
   *
   * `autoTranslate` / `feedsById` 必须进依赖：AI 设置与订阅表通常比条目晚到，
   * 只挂一次会让首屏条目按「开关还没加载 = false」判定完就再也没机会翻（实测踩过）。
   * 重扫前清掉 `visible`：新观察器只会为当前挂着的节点重新回调一次，旧记录会让它们
   * 被当成「已看过」直接跳过。真正防重复的是 `handled` / `needsCache`。
   */
  useEffect(() => {
    if (!enabled) return;
    const state = stateRef.current;
    const generation = state.generation;
    state.visible.clear();

    const consider = (entry: Entry | undefined): void => {
      if (!entry) return;
      void enqueueIfEligible(entry, generation);
    };

    const node = containerRef?.current ?? null;
    if (!node || typeof IntersectionObserver === "undefined") {
      // 退化路径读最新 entries（不在依赖里放 entries 数组引用，避免无限重挂）
      for (const entry of latestRef.current.entries.slice(
        0,
        FALLBACK_VISIBLE_LIMIT,
      )) {
        consider(entry);
      }
      return;
    }

    const observer = new IntersectionObserver(
      (items) => {
        for (const item of items) {
          if (!item.isIntersecting) continue;
          const id = (item.target as HTMLElement).dataset.entryId;
          if (!id || state.visible.has(id)) continue;
          state.visible.add(id);
          const entry = latestRef.current.entries.find((e) => e.id === id);
          consider(entry);
        }
      },
      { rootMargin: "200px 0px" },
    );

    // 虚拟列表（VirtuosoMasonry / 虚拟行）滚动时会**不断挂载新卡片**，
    // 只在 effect 里扫一次 DOM 会让首屏之后的卡片永远不被观察 —— 用
    // MutationObserver 把后来挂上的节点补进观察集合。
    const observed = new WeakSet<Element>();
    const scan = (): void => {
      if (stateRef.current.generation !== generation) return;
      for (const item of node.querySelectorAll<HTMLElement>("[data-entry-id]")) {
        if (observed.has(item)) continue;
        observed.add(item);
        observer.observe(item);
      }
    };
    scan();

    let mutationObserver: MutationObserver | null = null;
    if (typeof MutationObserver !== "undefined") {
      mutationObserver = new MutationObserver(() => scan());
      mutationObserver.observe(node, { childList: true, subtree: true });
    }

    return () => {
      mutationObserver?.disconnect();
      observer.disconnect();
    };
  }, [
    entriesKey,
    enabled,
    autoTranslate,
    feedsById,
    resetKey,
    targetLanguage,
    containerRef,
    enqueueIfEligible,
  ]);
}
