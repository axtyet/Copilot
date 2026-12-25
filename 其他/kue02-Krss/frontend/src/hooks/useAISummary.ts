import { useState, useCallback, useEffect, useRef } from "react";
import { fetchCachedTranslations, getCachedSummary, streamSummary } from "@/api";
import { translationActions } from "@/stores/translation-store";
import type { Entry } from "@/types/api";

interface UseAISummaryOptions {
  entry: Entry | undefined;
  isReadableActive: boolean;
  readableContent: string | null | undefined;
  autoSummary: boolean;
  /** 目标语言（与翻译共用 ai.summary_language），用于写摘要状态供顶栏 Tooltip 显示。 */
  targetLanguage?: string;
  /** 当前模式的译文 HTML（有译文时摘要直接基于译文，输出目标语言）。 */
  translatedContent?: string | null;
  /** 当前显示的标题（翻译完成后是目标语言标题）。 */
  translatedTitle?: string | null;
  /** 自动阅读模式还在等全文抓取结论（摘要不能先拿短摘要跑）。 */
  readabilityPending?: boolean;
  /** 正在抓全文（手动/自动）；抓完再摘要。 */
  isReadableLoading?: boolean;
  /** 自动翻译是否已经有结论；没有结论就等它。 */
  translationSettled?: boolean;
  /** 正在翻译（手动/自动）；翻译完再摘要。 */
  isTranslating?: boolean;
}

interface UseAISummaryReturn {
  aiSummary: string | null;
  isLoadingSummary: boolean;
  summaryError: string | null;
  handleToggleSummary: () => Promise<void>;
  /** 跳过缓存强制重新生成（右键「重新摘要」）。 */
  handleRegenerateSummary: () => Promise<void>;
}

export function useAISummary({
  entry,
  isReadableActive,
  readableContent,
  autoSummary,
  targetLanguage = "zh-CN",
  translatedContent = null,
  translatedTitle = null,
  readabilityPending = false,
  isReadableLoading = false,
  translationSettled = true,
  isTranslating = false,
}: UseAISummaryOptions): UseAISummaryReturn {
  const [aiSummary, setAiSummary] = useState<string | null>(null);
  const [isLoadingSummary, setIsLoadingSummary] = useState(false);
  const [summaryError, setSummaryError] = useState<string | null>(null);
  // 是否已经为当前 (entry, 可读模式) 查过后端缓存：自动生成要等它出结果，
  // 否则「有缓存」时会在预取返回之前先打一次模型（问题④要避免）。
  const [cacheChecked, setCacheChecked] = useState(false);

  const summaryAbortRef = useRef<AbortController | null>(null);
  const summaryRequestedRef = useRef(false);
  const prevReadableActiveRef = useRef(false);
  const summaryManuallyDisabledRef = useRef(false);
  // 同步标记缓存检查是否完成（effect 里靠它判断能否动手，避免用旧 state 抢跑）。
  const cacheReadyRef = useRef(false);
  // 当前模式是否命中缓存（命中就不必为切换可读模式再生成）。
  const cacheHitRef = useRef(false);
  // 用户在处理链还没跑完时点了摘要：等全文/翻译收敛后再补跑，不抢跑源内容。
  const pendingManualRef = useRef(false);
  // 同上，但收敛后强制重新生成（右键「重新摘要」）。
  const pendingRegenerateRef = useRef(false);

  const entryId = entry?.id;

  // Reset state when entry changes
  useEffect(() => {
    setAiSummary(null);
    setSummaryError(null);
    setIsLoadingSummary(false);
    if (summaryAbortRef.current) {
      summaryAbortRef.current.abort();
      summaryAbortRef.current = null;
    }
    summaryRequestedRef.current = false;
    prevReadableActiveRef.current = false;
    summaryManuallyDisabledRef.current = false;
    cacheReadyRef.current = false;
    cacheHitRef.current = false;
    pendingManualRef.current = false;
    pendingRegenerateRef.current = false;
    setCacheChecked(false);
  }, [entryId]);

  // 先读后端缓存：命中则恢复摘要态（按钮显示已选中），未命中保持原逻辑。
  // 只读，绝不触发生成；有缓存时「退出再进」不会重新生成。
  useEffect(() => {
    if (!entryId) {
      cacheReadyRef.current = true;
      setCacheChecked(true);
      return;
    }
    let cancelled = false;
    cacheReadyRef.current = false;
    cacheHitRef.current = false;
    setCacheChecked(false);
    void (async () => {
      const cached = await getCachedSummary(entryId, isReadableActive).catch(
        () => null,
      );
      if (cancelled) return;
      if (cached) {
        cacheHitRef.current = true;
        setAiSummary(cached);
        setSummaryError(null);
        summaryRequestedRef.current = true;
        summaryManuallyDisabledRef.current = false;
        // 问题③：缓存命中时也要回填摘要状态（含 provider/model），
        // 否则「退出再进」后顶栏摘要按钮的 Tooltip 只能退回到动作文案。
        void (async () => {
          let usage: { provider?: string; model?: string } = {};
          try {
            const resp = await fetchCachedTranslations(
              [entryId],
              isReadableActive,
            );
            const status = resp.summaryStatuses?.[entryId];
            if (status) {
              usage = { provider: status.provider, model: status.model };
            }
          } catch {
            usage = {};
          }
          if (cancelled) return;
          translationActions.setSummaryStatus(entryId, targetLanguage, {
            state: "done",
            ...usage,
          });
        })();
      }
      cacheReadyRef.current = true;
      setCacheChecked(true);
    })();
    return () => {
      cancelled = true;
    };
  }, [entryId, isReadableActive, targetLanguage]);

  const generateSummary = useCallback(
    async (forReadability: boolean, force = false) => {
      if (!entry) return;

      if (summaryAbortRef.current) {
        summaryAbortRef.current.abort();
      }

      const baseContent = forReadability ? readableContent : entry.content;
      // 有当前模式的译文就基于译文摘要（目标语言直接出）；没有则回退当前模式正文。
      const content =
        translatedContent && translatedContent.trim()
          ? translatedContent
          : baseContent;
      if (!content) {
        setSummaryError("No content to summarize");
        return;
      }
      const summaryTitle =
        translatedTitle && translatedTitle.trim()
          ? translatedTitle
          : entry.title ?? undefined;

      setIsLoadingSummary(true);
      setSummaryError(null);
      setAiSummary(null);
      summaryRequestedRef.current = true;

      const abortController = new AbortController();
      summaryAbortRef.current = abortController;

      try {
        const stream = streamSummary(
          {
            entryId: entry.id,
            content,
            title: summaryTitle,
            isReadability: forReadability,
            ...(force ? { force: true } : {}),
          },
          abortController.signal,
        );

        for await (const chunk of stream) {
          if (typeof chunk === "object" && "cached" in chunk) {
            setAiSummary(chunk.summary);
          } else {
            setAiSummary((prev) => (prev ?? "") + chunk);
          }
        }
      } catch (err) {
        if (err instanceof Error && err.name === "AbortError") {
          return;
        }
        const message =
          err instanceof Error ? err.message : "Failed to generate summary";
        setSummaryError(message);
        setIsLoadingSummary(false);
        summaryAbortRef.current = null;
        return;
      }

      setIsLoadingSummary(false);
      summaryAbortRef.current = null;

      // 问题③：回填摘要状态（含 provider/model），供正文顶栏按钮 Tooltip 显示。
      void (async () => {
        let usage: { provider?: string; model?: string } = {};
        try {
          const resp = await fetchCachedTranslations([entry.id], forReadability);
          const status = resp.summaryStatuses?.[entry.id];
          if (status) {
            usage = { provider: status.provider, model: status.model };
          }
        } catch {
          usage = {};
        }
        translationActions.setSummaryStatus(entry.id, targetLanguage, {
          state: "done",
          ...usage,
        });
      })();
    },
    [entry, readableContent, targetLanguage, translatedContent, translatedTitle],
  );

  const gateReady =
    !readabilityPending &&
    !isReadableLoading &&
    translationSettled &&
    !isTranslating;

  const handleToggleSummary = useCallback(async () => {
    if (!entry) return;

    if (!gateReady) {
      // 全文 / 翻译还在跑：记下来，等链条收敛后自动用最终内容生成。
      summaryManuallyDisabledRef.current = false;
      pendingManualRef.current = true;
      pendingRegenerateRef.current = false;
      return;
    }

    if (aiSummary && !isLoadingSummary) {
      setAiSummary(null);
      summaryRequestedRef.current = false;
      summaryManuallyDisabledRef.current = true;
      return;
    }

    if (isLoadingSummary && summaryAbortRef.current) {
      summaryAbortRef.current.abort();
      summaryAbortRef.current = null;
      setIsLoadingSummary(false);
      summaryRequestedRef.current = false;
      summaryManuallyDisabledRef.current = true;
      return;
    }

    summaryManuallyDisabledRef.current = false;
    pendingManualRef.current = false;
    pendingRegenerateRef.current = false;
    await generateSummary(isReadableActive);
  }, [
    entry,
    gateReady,
    aiSummary,
    isLoadingSummary,
    isReadableActive,
    generateSummary,
  ]);

  const handleRegenerateSummary = useCallback(async () => {
    if (!entry) return;
    if (!gateReady) {
      // 全文 / 翻译没收敛：等链条完成后再强制重新生成，避免拿源内容抢跑。
      summaryManuallyDisabledRef.current = false;
      pendingManualRef.current = true;
      pendingRegenerateRef.current = true;
      return;
    }
    summaryManuallyDisabledRef.current = false;
    pendingManualRef.current = false;
    pendingRegenerateRef.current = false;
    await generateSummary(isReadableActive, true);
  }, [entry, gateReady, isReadableActive, generateSummary]);

  // Auto-regenerate when readability mode changes
  useEffect(() => {
    // 缓存检查未完成（含刚切换模式）时先不动手，等它出结果。
    if (!cacheReadyRef.current) return;
    // 全文 / 翻译还没收敛先别切换摘要：等 gateReady 后再按最终内容生成。
    if (!gateReady) return;
    if (prevReadableActiveRef.current === isReadableActive) return;
    prevReadableActiveRef.current = isReadableActive;
    // 新模式有缓存：直接显示缓存，不重新生成。
    if (cacheHitRef.current) return;
    if (summaryRequestedRef.current && (aiSummary || isLoadingSummary)) {
      generateSummary(isReadableActive);
    }
  }, [
    cacheChecked,
    isReadableActive,
    aiSummary,
    isLoadingSummary,
    generateSummary,
    gateReady,
  ]);

  // Auto-generate when entry is selected
  useEffect(() => {
    // 缓存检查未完成：先别自动生成（有缓存时要等预取把它恢复出来）。
    if (!cacheReadyRef.current) return;
    // 处理顺序：全文抓取 → 翻译 → 摘要。两个前置步骤没收敛前不抢跑。
    if (!gateReady) return;
    if (!autoSummary || !entry || isLoadingSummary) return;
    if (summaryManuallyDisabledRef.current) return;
    if (pendingManualRef.current) return;
    if (aiSummary || summaryRequestedRef.current) return;

    generateSummary(isReadableActive);
  }, [
    cacheChecked,
    gateReady,
    autoSummary,
    entry,
    isReadableActive,
    isLoadingSummary,
    aiSummary,
    generateSummary,
  ]);

  // 用户提前点了摘要：等全文/翻译收敛后补跑一次（右键重新摘要则强制跳过缓存）。
  useEffect(() => {
    if (!pendingManualRef.current) return;
    if (!cacheReadyRef.current || !gateReady) return;
    const force = pendingRegenerateRef.current;
    if (!entry || isLoadingSummary) return;
    if (aiSummary && !force) return;
    pendingManualRef.current = false;
    pendingRegenerateRef.current = false;
    summaryManuallyDisabledRef.current = false;
    generateSummary(isReadableActive, force);
  }, [
    cacheChecked,
    gateReady,
    entry,
    isLoadingSummary,
    aiSummary,
    isReadableActive,
    generateSummary,
  ]);

  return {
    aiSummary,
    isLoadingSummary,
    summaryError,
    handleToggleSummary,
    handleRegenerateSummary,
  };
}
