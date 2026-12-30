import { useState, useCallback, useEffect, useRef, useMemo } from "react";
import { useTranslation } from "react-i18next";
import {
  streamTranslateBlocks,
  isTranslateInit,
  isTranslateBlockResult,
  isTranslateDone,
  isTranslateError,
  fetchCachedTranslations,
  type TranslateBlockData,
} from "@/api";
import { needsTranslation } from "@/lib/language-detect-async";
import { stripHtml } from "@/lib/html-utils";
import { isSuspiciousTranslation } from "@/lib/translation-sanity";
import {
  useTranslationStore,
  translationActions,
} from "@/stores/translation-store";
import { translateArticlesBatch } from "@/services/translation-service";
import {
  attachContentTranslation,
  claimContentTranslation,
  type ContentTranslationEvent,
} from "@/services/content-translation-inflight";
import { showToast } from "@/stores/toast-store";
import type { Entry } from "@/types/api";
import {
  buildBilingualBlocks,
  normalizedHtmlText,
} from "@/lib/translation-blocks";

/**
 * 自动翻译失败后最多自动尝试的次数（同一 `条目id|是否可读模式`）。
 * 失败会清 attemptKey 让下一轮 effect 再试一次，但到上限就保留 key 停止自动重试，
 * 避免网络/服务端持续失败时无限重试、无限弹 toast。用户仍可手动点按钮重试。
 */
const MAX_AUTO_TRANSLATE_ATTEMPTS = 2;

/**
 * 第四十三批（移动端性能）：把非关键的语言判定挪到空闲时段跑。
 *
 * `needsTranslation` 背后是 ELD（~1.5 MB n-gram 模型）。以前在本 hook 顶部静态
 * 引入同步版，打开正文首帧就把 ELD 解析进主线程关键路径（CPU 4x 下 profile 里
 * `eld_small.js` 160 samples）。现在改用 `@/lib/language-detect-async`（动态
 * `import()`，ELD 单独成 chunk），并且只在 `requestIdleCallback`（无则
 * `setTimeout 0`）里触发，避免和正文首帧抢主线程。
 *
 * 返回取消函数：effect 清理/入参变化时取消尚未执行的回调。
 */
function scheduleIdle(callback: () => void): () => void {
  const g = globalThis as {
    requestIdleCallback?: (
      cb: () => void,
      options?: { timeout: number },
    ) => number;
    cancelIdleCallback?: (handle: number) => void;
  };
  if (typeof g.requestIdleCallback === "function") {
    const handle = g.requestIdleCallback(callback, { timeout: 1000 });
    return () => {
      if (typeof g.cancelIdleCallback === "function") {
        g.cancelIdleCallback(handle);
      }
    };
  }
  const handle = setTimeout(callback, 0);
  return () => clearTimeout(handle);
}

interface UseAITranslationOptions {
  entry: Entry | undefined;
  isReadableActive: boolean;
  readableContent: string | null | undefined;
  autoTranslate: boolean;
  targetLanguage: string;
  /** 双语对照（issue #31）：译文下方/上方按块配原文，一段原文一段译文。 */
  bilingual?: boolean;
}

interface UseAITranslationReturn {
  isTranslating: boolean;
  /** 自动翻译是否已经有结论（已译好 / 不需要翻译 / 失败 / 手动关闭）；摘要要等它。 */
  translationSettled: boolean;
  hasTranslation: boolean;
  translationDisabled: boolean;
  displayTitle: string | null;
  translatedContent: string | null;
  translatedContentBlocks: Array<{
    key: string;
    html: string;
    /** 双语对照模式：该块对应的原文 HTML（未翻译 / 与译文相同则省略）。 */
    originalHtml?: string;
  }> | null;
  combinedTranslatedContent: string | null;
  /** REQ3：最近一次翻译失败的可见原因（无失败 = null）。 */
  translationError: string | null;
  handleToggleTranslation: () => Promise<void>;
}

export function useAITranslation({
  entry,
  isReadableActive,
  readableContent,
  autoTranslate,
  targetLanguage,
  bilingual = false,
}: UseAITranslationOptions): UseAITranslationReturn {
  const { t } = useTranslation();
  const [translatedContent, setTranslatedContent] = useState<string | null>(
    null,
  );
  /** 免费通道失败→模型兜底：同一次翻译只提示一次 */
  const fallbackToastShownRef = useRef(false);
  /**
   * 49-3（用户 2026-10-12「正在自动翻译弹框太多了」）：
   * 「正在自动翻译…」这一条**每条条目只弹一次** —— 原来每跑一遍自动翻译就弹一条，
   * 而打开一条条目在实际链路上会被触发两次（预载那条没落库时会再自己发一次），
   * 列表里快速切换条目就会叠起十几条一模一样的胶囊。
   */
  const autoTranslateToastShownRef = useRef(false);
  /**
   * 49-2（用户 2026-10-12「翻译只翻译了标题，正文没有翻译」）：
   * 逐块翻译失败时必须**说出来**，不能静默留原文 —— 免费通道只吃纯文本，带内联标记
   * （列表 / 代码）的块会交给模型；模型不可达时那些块就一直是原文，界面上看不出任何异常。
   */
  const failedBlockCountRef = useRef(0);
  const lastTranslateErrorRef = useRef<string | null>(null);
  const failureToastShownRef = useRef(false);
  const [originalBlocks, setOriginalBlocks] = useState<TranslateBlockData[]>(
    [],
  );
  const [translatedBlocks, setTranslatedBlocks] = useState<Map<number, string>>(
    new Map(),
  );
  const [isTranslating, setIsTranslating] = useState(false);
  const [translationSettled, setTranslationSettled] = useState(false);
  const [translationMode, setTranslationMode] = useState<boolean | null>(null);
  /** REQ3：最近一次翻译失败的可见原因（用于正文工具栏按钮转红 + hover 显示）。 */
  const [translationError, setTranslationError] = useState<string | null>(null);

  const translateAbortRef = useRef<AbortController | null>(null);
  const translateRequestedRef = useRef(false);
  const prevTranslateReadableRef = useRef(false);
  const manuallyDisabledRef = useRef(false);
  const requestSeqRef = useRef(0);
  const hasExistingTranslationRef = useRef(false);
  const isTranslatingRef = useRef(false);
  /**
   * 当前条目 id。异步回调（空闲里的 `needsTranslation` 返回后）用它确认条目没被切走 ——
   * 列表里快速切条目时，旧条目的异步结果绝不能落到新条目上（误触发翻译 / 误弹 toast）。
   */
  const activeEntryIdRef = useRef<string | undefined>(entry?.id);
  /**
   * 已经自动发起过翻译的 `条目id|是否可读模式`。自动翻译 effect 依赖 `isTranslating`，
   * 翻译失败 / 结束时 `isTranslating` 由 true→false 会再触发一次 effect；不挡住就会
   * 对同一条目无限重试（失败时每轮还弹一次 toast）。同一 key 只自动发起一次；
   * 切条目 / 切可读模式时 key 变化，自然允许重新发起。
   */
  const autoTranslateAttemptedKeyRef = useRef<string | null>(null);

  /**
   * 自动翻译失败的有限重试计数（按 attemptKey 记）。失败后清 attemptKey 让下一轮
   * effect 再试一次，但最多 `MAX_AUTO_TRANSLATE_ATTEMPTS` 次，到上限就保留 key
   * 停止自动重试，避免无限循环。
   */
  const autoTranslateRetryRef = useRef<{ key: string; count: number }>({
    key: "",
    count: 0,
  });
  /**
   * 失败重试信号：自动翻译失败且未到重试上限时 +1，作为自动翻译 effect 的依赖，
   * 强制它再跑一轮（只清 attemptKey 未必能让 effect 重新执行 —— isTranslating
   * true→false 可能被批到同一次渲染里，依赖值看起来没变）。
   */
  const [autoRetryTick, setAutoRetryTick] = useState(0);

  const clearTranslationState = useCallback(() => {
    setTranslatedContent(null);
    setOriginalBlocks([]);
    setTranslatedBlocks(new Map());
    setTranslationMode(null);
    setTranslationError(null);
    hasExistingTranslationRef.current = false;
  }, []);

  const cancelInFlightTranslation = useCallback(() => {
    requestSeqRef.current += 1;
    if (translateAbortRef.current) {
      translateAbortRef.current.abort();
      translateAbortRef.current = null;
    }
    setIsTranslating(false);
    isTranslatingRef.current = false;
  }, []);

  // Reset state when entry changes
  useEffect(() => {
    activeEntryIdRef.current = entry?.id;
    autoTranslateAttemptedKeyRef.current = null;
    cancelInFlightTranslation();
    clearTranslationState();
    setTranslationSettled(false);
    translateRequestedRef.current = false;
    prevTranslateReadableRef.current = false;
    manuallyDisabledRef.current = false;
    autoTranslateToastShownRef.current = false;
    failedBlockCountRef.current = 0;
    lastTranslateErrorRef.current = null;
    failureToastShownRef.current = false;
    setTranslationError(null);
  }, [entry?.id, cancelInFlightTranslation, clearTranslationState]);

  // Get cached translations from store
  const cachedTranslation = useTranslationStore((state) =>
    entry && autoTranslate
      ? state.getTranslation(entry.id, targetLanguage, isReadableActive)
      : undefined,
  );

  const cachedTitleTranslation = useTranslationStore((state) =>
    entry && autoTranslate
      ? state.getTranslation(entry.id, targetLanguage)
      : undefined,
  );

  const isTranslationForCurrentMode = translationMode === isReadableActive;
  const translatedContentForCurrentMode = isTranslationForCurrentMode
    ? translatedContent
    : null;

  /**
   * 是否已是目标语言（决定翻译按钮是否禁用）。**默认 false**（先当作「不是
   * 目标语言」，按钮可用），真正判定在空闲时段异步补上 —— 绝不用同步 ELD 阻塞
   * 正文首帧。`needsTranslation` 现在来自 `@/lib/language-detect-async`。
   */
  const [isAlreadyTargetLanguage, setIsAlreadyTargetLanguage] = useState(false);

  useEffect(() => {
    if (!entry) {
      setIsAlreadyTargetLanguage(false);
      return;
    }
    let cancelled = false;
    const cancelIdle = scheduleIdle(() => {
      void (async () => {
        try {
          // 全量 stripHtml 只在空闲时段跑：不要阻塞正文首帧（原来在 scheduleIdle
          // 之前同步解析整篇长文，正是「点条目正文加载瞬间」卡顿的主因）。
          const content = isReadableActive ? readableContent : entry.content;
          const summary = content ? stripHtml(content).slice(0, 200) : null;
          const needs = await needsTranslation(
            entry.title || "",
            summary,
            targetLanguage,
          );
          if (!cancelled) setIsAlreadyTargetLanguage(!needs);
        } catch {
          // 动态 import 失败（离线 / chunk 加载失败）就保持默认值，按钮照常可用
        }
      })();
    });
    return () => {
      cancelled = true;
      cancelIdle();
    };
  }, [entry, isReadableActive, readableContent, targetLanguage]);

  const displayTitle = useMemo(() => {
    if (!autoTranslate || !entry) return entry?.title || null;
    return cachedTitleTranslation?.title ?? entry.title ?? null;
  }, [autoTranslate, entry, cachedTitleTranslation?.title]);

  const combinedTranslatedContent = useMemo(() => {
    if (!isTranslationForCurrentMode) return null;
    // 脏译文（AI 回吐提示词模板）直接丢弃，回退原文，避免把提示词当正文显示
    if (
      translatedContentForCurrentMode &&
      isSuspiciousTranslation(translatedContentForCurrentMode)
    ) {
      return null;
    }
    if (translatedContentForCurrentMode) return translatedContentForCurrentMode;
    if (originalBlocks.length === 0) return null;
    return originalBlocks
      .map((block) => translatedBlocks.get(block.index) ?? block.html)
      .join("");
  }, [
    isTranslationForCurrentMode,
    translatedContentForCurrentMode,
    originalBlocks,
    translatedBlocks,
  ]);

  const rawContent = isReadableActive
    ? (readableContent ?? entry?.content ?? "")
    : (entry?.content ?? "");

  const translatedContentBlocks = useMemo(() => {
    if (!entry || !isTranslationForCurrentMode) return null;
    if (bilingual) {
      // 缓存命中 / 预载：只有一整段译文，浏览器侧按块规则重拆后与原文配对。
      if (translatedContentForCurrentMode) {
        return buildBilingualBlocks(
          entry.id,
          rawContent,
          translatedContentForCurrentMode,
        );
      }
      if (originalBlocks.length === 0) return null;
      return originalBlocks.map((block) => {
        const translated = translatedBlocks.get(block.index);
        const html = translated ?? block.html;
        const showOriginal =
          !!translated &&
          block.needTranslate &&
          normalizedHtmlText(block.html) !== normalizedHtmlText(translated) &&
          normalizedHtmlText(block.html).length > 0;
        return showOriginal
          ? { key: `${entry.id}-${block.index}`, html, originalHtml: block.html }
          : { key: `${entry.id}-${block.index}`, html };
      });
    }
    if (
      translatedContentForCurrentMode ||
      originalBlocks.length === 0
    ) {
      return null;
    }
    return originalBlocks.map((block) => ({
      key: `${entry.id}-${block.index}`,
      html: translatedBlocks.get(block.index) ?? block.html,
    }));
  }, [
    entry,
    isTranslationForCurrentMode,
    bilingual,
    rawContent,
    translatedContentForCurrentMode,
    originalBlocks,
    translatedBlocks,
  ]);

  const hasTranslation =
    !isTranslating &&
    isTranslationForCurrentMode &&
    !!(translatedContentForCurrentMode || originalBlocks.length > 0);

  /**
   * 处理一个翻译流事件。**自己发的流**与**预载转发来的流**共用这一份 ——
   * 两种来源的界面表现必须一致（逐块出、兜底提示只提示一次）。
   * 返回 `true` = 命中后端缓存、流可以提前结束。
   */
  const applyTranslateEvent = useCallback(
    (event: ContentTranslationEvent): boolean => {
      if ("cached" in event) {
        setTranslatedContent(event.content);
        setOriginalBlocks([]);
        setTranslatedBlocks(new Map());
        setTranslationError(null);
        return true;
      }

      if (isTranslateInit(event)) {
        setOriginalBlocks(event.blocks);
        return false;
      }

      if (isTranslateBlockResult(event)) {
        if (event.fallback && !fallbackToastShownRef.current) {
          fallbackToastShownRef.current = true;
          showToast(t("entry.translate_fallback_hint"));
        }
        setTranslatedBlocks((prev) => {
          const newMap = new Map(prev);
          newMap.set(event.index, event.html);
          return newMap;
        });
        return false;
      }

      // 49-2：失败的块要记账（收尾时给一句可见提示），但不在这里改「已翻译」状态 ——
      // 部分成功时其余块仍是有效译文，不能因为一块失败就把整篇打回原文。
      if (isTranslateError(event)) {
        failedBlockCountRef.current += 1;
        lastTranslateErrorRef.current = event.error;
        setTranslationError(event.error);
        return false;
      }

      // done 本身不改状态：收尾统一由流的结束（或订阅到的 done 承诺）负责
      if (isTranslateDone(event)) return false;
      return false;
    },
    [t],
  );

  const generateTranslation = useCallback(
    async (
      forReadability: boolean,
      options?: { allowAttach?: boolean },
    ): Promise<boolean> => {
      if (!entry) return false;

      const content = forReadability ? readableContent : entry.content;
      if (!content) return false;

      requestSeqRef.current += 1;
      if (translateAbortRef.current) {
        translateAbortRef.current.abort();
        translateAbortRef.current = null;
      }
      const requestSeq = requestSeqRef.current;

      setIsTranslating(true);
      isTranslatingRef.current = true;
      setTranslationSettled(false);
      setTranslatedContent(null);
      setOriginalBlocks([]);
      setTranslatedBlocks(new Map());
      hasExistingTranslationRef.current = false;
      setTranslationMode(forReadability);
      translateRequestedRef.current = true;
      // 49-2：每跑一次翻译重新记账（这次失败了要说，上次说过的不重复说）
      failedBlockCountRef.current = 0;
      lastTranslateErrorRef.current = null;
      setTranslationError(null);

      // 别人（预载）正在翻同一条 ⇒ 只订阅它的事件，**不重复跑一遍模型**。
      // 它结束时：store 里有结果就直接用；没有（失败 / 被取消）就落到下面自己补一次。
      if (options?.allowAttach !== false) {
        const attached = attachContentTranslation(
          entry.id,
          forReadability,
          targetLanguage,
          (event) => {
            if (requestSeqRef.current !== requestSeq) return;
            applyTranslateEvent(event);
          },
        );
        if (attached) {
          await attached;
          if (requestSeqRef.current !== requestSeq) return false;
          const prefetched = translationActions.get(
            entry.id,
            targetLanguage,
            forReadability,
          );
          if (prefetched?.content) {
            setTranslatedContent(prefetched.content);
            setTranslationError(null);
            setIsTranslating(false);
            isTranslatingRef.current = false;
            setTranslationSettled(true);
            return true;
          }
          // 预载那条没成 —— 继续往下走「自己发」这条路（不再递归订阅自己）
        }
      }

      // 自己当发起方：登记在途（预载撞上就不会再发一条），并把事件转发给订阅方
      const claim = claimContentTranslation(
        entry.id,
        forReadability,
        targetLanguage,
      );

      const abortController = new AbortController();
      translateAbortRef.current = abortController;

      try {
        const stream = streamTranslateBlocks(
          {
            entryId: entry.id,
            content,
            title: entry.title ?? undefined,
            isReadability: forReadability,
          },
          abortController.signal,
        );

        for await (const event of stream) {
          if (requestSeqRef.current !== requestSeq) {
            return false;
          }

          claim?.emit(event);
          if (applyTranslateEvent(event)) break;
        }
        // 流正常跑完（即使只收到一个 done、没有内容块）也算这次尝试成功：
        // 失败重试只针对「抛异常 / 请求已过期 / 被 abort」这些真正的失败路径。
        return true;
      } catch (err) {
        if (requestSeqRef.current !== requestSeq) {
          return false;
        }
        if (err instanceof Error && err.name === "AbortError") {
          return false;
        }
        // REQ3：整条流失败（网络 / 服务端）也要能把正文工具栏按钮标成失败态。
        setTranslationError(
          err instanceof Error && err.message
            ? err.message
            : t("entry.translate_failed"),
        );
        return false;
      } finally {
        claim?.finish();
        if (requestSeqRef.current === requestSeq) {
          setIsTranslating(false);
          isTranslatingRef.current = false;
          if (translateAbortRef.current === abortController) {
            translateAbortRef.current = null;
          }
          // 49-2：有块没译出来就明说（用户口径「失败须给可见原因」）。
          // 同一次翻译只提示一次；toast-store 现在也会把同文案合并成一条。
          if (failedBlockCountRef.current > 0) {
            setTranslationError(
              lastTranslateErrorRef.current ?? t("entry.translate_failed"),
            );
            if (!failureToastShownRef.current) {
              failureToastShownRef.current = true;
              const reason = (lastTranslateErrorRef.current ?? "").slice(0, 60);
              showToast(
                t("entry.translate_blocks_failed", {
                  count: failedBlockCountRef.current,
                  reason,
                }),
              );
            }
          }
        }
      }
    },
    // t 要进来：49-2 之后这个回调里会拼「有 N 段没译出来」的提示文案，
    // 漏了它切语言时那条提示会停在旧语言上（eslint 也照实报）
    [entry, readableContent, targetLanguage, applyTranslateEvent, t],
  );

  useEffect(() => {
    hasExistingTranslationRef.current = !!(
      translatedContent || originalBlocks.length > 0
    );
  }, [translatedContent, originalBlocks.length]);

  useEffect(() => {
    isTranslatingRef.current = isTranslating;
  }, [isTranslating]);

  const handleToggleTranslation = useCallback(async () => {
    if (!entry) return;

    if (hasTranslation && !isTranslating) {
      clearTranslationState();
      translateRequestedRef.current = false;
      manuallyDisabledRef.current = true;
      translationActions.disable(entry.id);
      setTranslationSettled(true);
      return;
    }

    if (isTranslating && translateAbortRef.current) {
      cancelInFlightTranslation();
      clearTranslationState();
      translateRequestedRef.current = false;
      manuallyDisabledRef.current = true;
      translationActions.disable(entry.id);
      setTranslationSettled(true);
      return;
    }

    const wasManuallyDisabled = manuallyDisabledRef.current;
    manuallyDisabledRef.current = false;
    // 用户手动「关 → 开」：清掉自动尝试的 key 与失败计数，让这条条目能重新自动发起
    // （否则关闭前那次 attemptKey 还留着，重开后被 `attemptKey === ...` 挡住）。
    if (wasManuallyDisabled) {
      autoTranslateAttemptedKeyRef.current = null;
      autoTranslateRetryRef.current = { key: "", count: 0 };
    }
    translationActions.enable(entry.id);

    // 手动点击翻译时也可能面对长文：把摘要的 `stripHtml`（内部虽有 LRU 缓存，
    // 首次仍要 DOMParser 全文）挪到空闲回调，避免点击瞬间同步解析阻塞主线程。
    // 解析完再判定是否需要翻译并预热批量译文，然后立即发起当前条目的翻译，
    // 翻译语义与原先一致（generateTranslation 不依赖这里的 summary）。
    if (entry.content) {
      const contentSnapshot = entry.content;
      const entryIdSnapshot = entry.id;
      scheduleIdle(() => {
        if (activeEntryIdRef.current !== entryIdSnapshot) return;
        const summary = stripHtml(contentSnapshot).slice(0, 200);
        void (async () => {
          if (
            await needsTranslation(entry.title || "", summary, targetLanguage)
          ) {
            if (activeEntryIdRef.current !== entryIdSnapshot) return;
            translateArticlesBatch(
              [{ id: entry.id, title: entry.title || "", summary }],
              targetLanguage,
            ).catch(() => {});
          }
        })();
      });
    }

    const toggledEntryId = entry.id;
    await generateTranslation(isReadableActive);
    if (activeEntryIdRef.current === toggledEntryId) {
      setTranslationSettled(true);
    }
  }, [
    entry,
    hasTranslation,
    isTranslating,
    isReadableActive,
    clearTranslationState,
    cancelInFlightTranslation,
    generateTranslation,
    targetLanguage,
  ]);

  // Auto-regenerate when readability mode changes
  useEffect(() => {
    let cancelled = false;
    if (prevTranslateReadableRef.current !== isReadableActive) {
      prevTranslateReadableRef.current = isReadableActive;
      if (
        translateRequestedRef.current &&
        (hasExistingTranslationRef.current || isTranslatingRef.current)
      ) {
        if (cachedTranslation?.content) {
          cancelInFlightTranslation();
          clearTranslationState();
          setTranslatedContent(cachedTranslation.content);
          setTranslationMode(isReadableActive);
          translateRequestedRef.current = true;
          setTranslationSettled(true);
          return;
        }

        const content = isReadableActive ? readableContent : entry?.content;

        void (async () => {
          // 长文 `stripHtml` 放到空闲回调，避免切换「正文/原文」时同步解析卡顿。
          const summary = await new Promise<string | null>((resolve) => {
            if (!content) {
              resolve(null);
              return;
            }
            scheduleIdle(() => resolve(stripHtml(content).slice(0, 200)));
          });
          const needs = await needsTranslation(
            entry?.title || "",
            summary,
            targetLanguage,
          );
          // 用户快速「原文/正文」来回切或切走条目后，旧空闲回调不能再用旧闭包
          // 发起翻译/覆盖新视图状态。
          if (cancelled || activeEntryIdRef.current !== entry?.id) return;
          if (needs) {
            await generateTranslation(isReadableActive);
            if (!cancelled && activeEntryIdRef.current === entry?.id) {
              setTranslationSettled(true);
            }
          } else {
            cancelInFlightTranslation();
            clearTranslationState();
            translateRequestedRef.current = false;
            setTranslationSettled(true);
          }
        })();
      }
    }
    return () => {
      cancelled = true;
    };
  }, [
    isReadableActive,
    cancelInFlightTranslation,
    clearTranslationState,
    generateTranslation,
    readableContent,
    entry,
    targetLanguage,
    cachedTranslation,
  ]);

  // 用户关闭「自动翻译」再打开时（autoTranslate false→true），重置自动尝试的 key 与
  // 失败计数，让已有条目能重新自动翻译一次（否则关闭前那次 attemptKey 会挡住重开后的自动翻译）。
  const prevAutoTranslateRef = useRef(autoTranslate);
  useEffect(() => {
    if (!prevAutoTranslateRef.current && autoTranslate) {
      autoTranslateAttemptedKeyRef.current = null;
      autoTranslateRetryRef.current = { key: "", count: 0 };
    }
    prevAutoTranslateRef.current = autoTranslate;
  }, [autoTranslate]);

  // 只要自动翻译生效、且条目 / 模式 / 目标语言刚切换，先标记「还没结论」；
  // 后面由缓存命中、语言判定或一次翻译尝试收尾。摘要据此等待翻译完成。
  useEffect(() => {
    if (!autoTranslate || !entry) {
      setTranslationSettled(true);
      return;
    }
    setTranslationSettled(false);
  }, [autoTranslate, entry?.id, isReadableActive, targetLanguage]);

  // Auto-translate when entry is selected
  useEffect(() => {
    if (!autoTranslate || !entry) {
      setTranslationSettled(true);
      return;
    }
    if (manuallyDisabledRef.current) {
      setTranslationSettled(true);
      return;
    }
    if (hasTranslation) {
      setTranslationSettled(true);
      return;
    }
    if (isTranslating || isTranslatingRef.current) return;
    // 同一条目同一模式只自动发起一次：避免 isTranslating true→false（翻译结束/失败）
    // 再次触发本 effect，对同一条目无限重试（失败时每轮还会弹一次 toast）。
    const attemptKey = `${entry.id}|${isReadableActive}`;
    if (autoTranslateAttemptedKeyRef.current === attemptKey) return;

    if (cachedTranslation?.content) {
      setTranslatedContent(cachedTranslation.content);
      setTranslationMode(isReadableActive);
      translateRequestedRef.current = true;
      setTranslationSettled(true);
      return;
    }

    autoTranslateAttemptedKeyRef.current = attemptKey;
    // 新的 attemptKey：把失败计数归零（同一条目切模式/切条目时重新计数）。
    if (autoTranslateRetryRef.current.key !== attemptKey) {
      autoTranslateRetryRef.current = { key: attemptKey, count: 0 };
    }
    const currentEntryId = entry.id;
    let cancelled = false;
    /**
     * 这次 attempt 是否已真正跑完 `needsTranslation`（无论结论 true/false）。
     *
     * `attemptKey` 在调度 idle **之前**就置位；若 effect 因 `entry` 对象引用变化
     * （markRead、翻译状态更新等会换新的 entry 对象）触发 cleanup，`cancelIdle`
     * 把这次 idle 取消了，但 key 还留着 —— 下一轮 effect 会直接 return，自动翻译
     * 就永远发不起来。所以 cleanup 里若「没跑完」要把 key 清掉，允许重新尝试；
     * 跑完（true→已翻译 / false→不需要）则保留，避免 isTranslating 翻转导致无限重试。
     */
    let completed = false;
    // 全量 stripHtml 也挪进空闲回调：不在正文首帧同步解析长文。
    const cancelIdle = scheduleIdle(() => {
      void (async () => {
        if (cancelled) return;
        const content = isReadableActive ? readableContent : entry.content;
        const summary = content ? stripHtml(content).slice(0, 200) : null;
        const needs = await needsTranslation(
          entry.title || "",
          summary,
          targetLanguage,
        );
        // 一旦拿到结论就算「跑完」——即使结论是 false（不需要翻）也不再重试。
        completed = true;
        if (!needs) {
          if (!cancelled && activeEntryIdRef.current === currentEntryId) {
            setTranslationSettled(true);
          }
          return;
        }

        // 条目已切走 / effect 已清理 → 旧条目的异步结果不得落到新条目上
        // （否则会在新条目上误触发翻译、误弹「已自动翻译」toast）。
        if (cancelled || activeEntryIdRef.current !== currentEntryId) return;

        // 自动翻译也是「自己动起来」的，给个提示说明正在做什么。
        // 49-3：**每条条目只弹一次** —— 这条链路会为同一条目跑两遍（预载没落库时再自发一次），
        // 列表里快速切换就会叠出一屏一模一样的胶囊（用户报的就是这个）。
        if (!autoTranslateToastShownRef.current) {
          autoTranslateToastShownRef.current = true;
          showToast(t("entry.auto_translate_on"));
        }
        const ok = await generateTranslation(isReadableActive);
        // 条目已切走就不再为旧条目记账（isTranslating 翻转导致的 cleanup 会把
        // cancelled 置 true，但那不代表条目切走，所以这里只看条目 id）。
        if (activeEntryIdRef.current !== currentEntryId) return;
        if (ok) {
          setTranslationSettled(true);
        } else {
          const prev = autoTranslateRetryRef.current;
          const count = (prev.key === attemptKey ? prev.count : 0) + 1;
          autoTranslateRetryRef.current = { key: attemptKey, count };
          if (count < MAX_AUTO_TRANSLATE_ATTEMPTS) {
            // 未到上限：清 key 并触发下一轮 effect，再自动试一次。
            autoTranslateAttemptedKeyRef.current = null;
            setTranslationSettled(false);
            setAutoRetryTick((n) => n + 1);
          } else {
            // 到上限：保留 attemptKey，停止自动重试（用户仍可手动点按钮重试）。
            // 翻译最终失败也算有结论，摘要回退用源内容，不能一直等。
            setTranslationSettled(true);
          }
        }
      })();
    });
    return () => {
      cancelled = true;
      cancelIdle();
      // 没跑完就被取消：清掉 attemptKey，让下一轮 effect 能重新发起（否则永久卡死）。
      if (!completed) autoTranslateAttemptedKeyRef.current = null;
    };
  }, [
    autoTranslate,
    entry,
    isReadableActive,
    readableContent,
    targetLanguage,
    cachedTranslation,
    isTranslating,
    hasTranslation,
    generateTranslation,
    autoRetryTick,
  ]);

  // Save translation to store when completed
  useEffect(() => {
    // REQ2：手动翻译（autoTranslate=false）同样要落库，否则「在正文里翻译完，
    // 回到列表还是原文」。这里只保留 entry 守卫，autoTranslate 不再拦截。
    if (!entry) return;

    const content = combinedTranslatedContent;
    if (content && !isTranslating && translationMode !== null) {
      translationActions.set(
        entry.id,
        targetLanguage,
        { content },
        translationMode,
      );

      // 问题③：把本次实际使用的 service/provider/model 回填到翻译状态，
      // 供正文页顶栏按钮的 Tooltip 显示（与列表徽章同口径）。
      // SSE 不返回 usage，后端的 done 状态行里已经写好了，这里只读地取回来。
      let cancelled = false;
      void (async () => {
        let usage: { service?: string; provider?: string; model?: string } = {};
        try {
          const resp = await fetchCachedTranslations(
            [entry.id],
            translationMode,
          );
          const status = resp.statuses?.[entry.id];
          if (status) {
            usage = {
              service: status.service,
              provider: status.provider,
              model: status.model,
            };
          }
        } catch {
          usage = {};
        }
        if (cancelled) return;
        translationActions.setStatus(entry.id, targetLanguage, {
          content: { state: "done", ...usage },
        });
      })();
      return () => {
        cancelled = true;
      };
    }
  }, [
    entry,
    autoTranslate,
    targetLanguage,
    translationMode,
    combinedTranslatedContent,
    isTranslating,
  ]);

  // 译文模式已经切到新内容（或根本没有译文）才算当前模式的翻译有结论；
  // 刚切换正文/全文时旧模式的 settled 不能拿来给摘要放行。
  const translationSettledForMode =
    translationSettled &&
    (translationMode === null || translationMode === isReadableActive);

  return {
    isTranslating,
    translationSettled: translationSettledForMode,
    hasTranslation,
    translationDisabled: isAlreadyTargetLanguage,
    displayTitle,
    translatedContent: translatedContentForCurrentMode,
    translatedContentBlocks,
    combinedTranslatedContent,
    translationError,
    handleToggleTranslation,
  };
}
