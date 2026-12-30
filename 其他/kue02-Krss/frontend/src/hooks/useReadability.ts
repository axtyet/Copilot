import { useState, useCallback, useEffect, useRef } from "react";
import { useTranslation } from "react-i18next";
import {
  fetchReadableContent,
  getQualityLabels,
  rescoreEntryQuality,
} from "@/api";
import { useQualityStore } from "@/stores/quality-store";
import { showToast } from "@/stores/toast-store";
import type { Entry } from "@/types/api";

interface UseReadabilityOptions {
  entry: Entry | undefined;
  autoReadability: boolean;
  /** 当前订阅生效的正文打开方式（rss/reader/site）；变化时撤回旧模式的手动/自动显示状态 */
  modeKey?: string;
}

interface UseReadabilityReturn {
  isReadableLoading: boolean;
  /** 自动阅读模式是否已经「有结论」：命中缓存/抓取成功/抓取失败/不需要抓。摘要要等它。 */
  readabilitySettled: boolean;
  readableContent: string | null | undefined;
  showReadable: boolean;
  readableError: string | null;
  isReadableActive: boolean;
  baseContent: string | null | undefined;
  handleToggleReadable: () => Promise<void>;
  /** 强制获取：忽略已缓存正文，重新抓取并覆盖（右键菜单用）。 */
  handleForceRefreshReadable: () => Promise<void>;
  /** 手动重新打分（工具栏按钮，issue #12）：后端异步，完成后补拉质量标签。 */
  handleRescoreQuality: () => Promise<void>;
  isRescoringQuality: boolean;
}

export function useReadability({
  entry,
  autoReadability,
  modeKey,
}: UseReadabilityOptions): UseReadabilityReturn {
  const [isReadableLoading, setIsReadableLoading] = useState(false);
  const [readabilitySettled, setReadabilitySettled] = useState(false);
  const [isRescoringQuality, setIsRescoringQuality] = useState(false);
  // 自动抓全文每个条目只尝试一次：抓失败后不要把 effect 变成死循环。
  const autoReadAttemptedRef = useRef<string | null>(null);
  // 当前条目 + 自动模式这份组合是否已执行过：用于在「阅读模式 / 原文」切换时
  // 立即把当前条目切到新模式，同时不覆盖用户在同一条目里的手动切换。
  const autoAppliedKeyRef = useRef<string | null>(null);
  // 自动抓取回来时如果条目已切走或订阅已切回原文，不要把正文强行拉回阅读模式。
  const activeEntryIdRef = useRef<string | undefined>(entry?.id);
  activeEntryIdRef.current = entry?.id;
  const autoReadabilityRef = useRef(autoReadability);
  autoReadabilityRef.current = autoReadability;
  const effectiveModeKey = modeKey ?? (autoReadability ? "reader" : "rss");
  const modeKeyRef = useRef(effectiveModeKey);
  modeKeyRef.current = effectiveModeKey;
  // 本地抓到的全文带上 entryId，切条目瞬间不会把上一条的全文当成新条目的缓存。
  const [localReadable, setLocalReadable] = useState<{
    entryId: string;
    content: string;
  } | null>(null);
  const [showReadable, setShowReadable] = useState(false);
  const [readableError, setReadableError] = useState<string | null>(null);
  const { t } = useTranslation();

  // 用户主动抓取全文后触发重打分（后端异步），需要补拉质量标签刷新徽章。
  const qualityTimersRef = useRef<number[]>([]);
  const clearQualityTimers = useCallback(() => {
    for (const timer of qualityTimersRef.current) {
      window.clearTimeout(timer);
    }
    qualityTimersRef.current = [];
  }, []);
  useEffect(() => {
    return () => clearQualityTimers();
  }, [clearQualityTimers]);

  const refreshQualityLabel = useCallback((entryId: string) => {
    const pull = () => {
      getQualityLabels([entryId])
        .then((response) => {
          const items = response?.items;
          if (items && Object.keys(items).length > 0) {
            useQualityStore.getState().setLabels(items);
          }
        })
        .catch(() => {
          // 读失败静默：徽章维持现状，不打扰用户
        });
    };
    pull();
    // 重打分是异步的，稍后再补两次以捕捉重算完成
    for (const delay of [1500, 4000]) {
      qualityTimersRef.current.push(window.setTimeout(pull, delay));
    }
  }, []);

  // Reset state when entry changes
  useEffect(() => {
    setLocalReadable(null);
    setShowReadable(false);
    setReadableError(null);
    setIsReadableLoading(false);
    setReadabilitySettled(false);
    autoReadAttemptedRef.current = null;
    autoAppliedKeyRef.current = null;
    clearQualityTimers();
  }, [entry?.id, clearQualityTimers]);

  const localReadableContent =
    entry && localReadable?.entryId === entry.id
      ? localReadable.content
      : null;
  const readableContent = localReadableContent || entry?.readableContent;
  const hasReadableContent = !!readableContent;
  const isReadableActive = hasReadableContent && showReadable;
  const baseContent = isReadableActive ? readableContent : entry?.content;

  const handleToggleReadable = useCallback(async () => {
    if (!entry) return;

    if (hasReadableContent) {
      setShowReadable((prev) => !prev);
      return;
    }

    if (!entry.url || isReadableLoading) return;
    const entryIdAtStart = entry.id;
    const modeAtStart = modeKeyRef.current;
    const isCurrentContext = () =>
      activeEntryIdRef.current === entryIdAtStart &&
      modeKeyRef.current === modeAtStart;
    setIsReadableLoading(true);
    setReadabilitySettled(false);
    setReadableError(null);
    try {
      // 用户主动获取全文：带 rescore=1，让后端用全文重新打分
      const content = await fetchReadableContent(entry.id, undefined, false, true);
      // 全文按条目缓存总是安全的；但切走条目 / 切了订阅打开方式后不能改写当前显示状态
      setLocalReadable({ entryId: entryIdAtStart, content });
      if (!isCurrentContext()) return;
      setShowReadable(true);
      showToast(t("entry.auto_readability_on"));
      refreshQualityLabel(entryIdAtStart);
    } catch (err) {
      if (!isCurrentContext()) return;
      const message =
        err instanceof Error ? err.message : "Failed to fetch readable content";
      setReadableError(message);
    } finally {
      // 条目已切走时 reset effect 已清理，不覆盖新条目的 loading/settled 状态
      if (activeEntryIdRef.current === entryIdAtStart) {
        setIsReadableLoading(false);
        setReadabilitySettled(true);
      }
    }
  }, [entry, hasReadableContent, isReadableLoading, refreshQualityLabel]);

  const handleForceRefreshReadable = useCallback(async () => {
    if (!entry || !entry.url || isReadableLoading) return;
    const entryIdAtStart = entry.id;
    const modeAtStart = modeKeyRef.current;
    const isCurrentContext = () =>
      activeEntryIdRef.current === entryIdAtStart &&
      modeKeyRef.current === modeAtStart;
    setIsReadableLoading(true);
    setReadabilitySettled(false);
    setReadableError(null);
    try {
      // 用户主动强制获取全文：带 rescore=1，让后端用全文重新打分
      const content = await fetchReadableContent(entry.id, undefined, true, true);
      setLocalReadable({ entryId: entryIdAtStart, content });
      if (!isCurrentContext()) return;
      setShowReadable(true);
      showToast(t("entry.force_readable_on"));
      refreshQualityLabel(entryIdAtStart);
    } catch (err) {
      if (!isCurrentContext()) return;
      const message =
        err instanceof Error ? err.message : "Failed to fetch readable content";
      setReadableError(message);
    } finally {
      if (activeEntryIdRef.current === entryIdAtStart) {
        setIsReadableLoading(false);
        setReadabilitySettled(true);
      }
    }
  }, [entry, isReadableLoading, t, refreshQualityLabel]);

  // 自动模式（阅读模式）随条目 / 订阅或全局设置变化而生效：
  // - 变 false / 切到「原文网站」：当前条目的正文立即切回 RSS 原文；
  // - 变 true：优先用已有 readableContent（缓存或本会话抓过的），否则自动抓取；
  // - 同一条目同一种模式（含 site）下，用户手动切到原文 / 阅读模式后不再被 effect 强行拉回。
  useEffect(() => {
    if (!entry) {
      setReadabilitySettled(true);
      return;
    }
    const entryIdAtStart = entry.id;
    const autoKey = `${entry.id}:${effectiveModeKey}:${autoReadability ? "1" : "0"}`;
    if (!autoReadability) {
      if (autoAppliedKeyRef.current !== autoKey) {
        autoAppliedKeyRef.current = autoKey;
        autoReadAttemptedRef.current = null;
        setShowReadable(false);
      }
      setReadabilitySettled(true);
      return;
    }
    // 这个条目在当前自动模式下已经执行过（抓取中由 isReadableLoading 继续等待）：
    // 不因为 entry 对象刷新或用户手动切换而反复拉回阅读模式。
    if (autoAppliedKeyRef.current === autoKey) {
      if (!isReadableLoading) setReadabilitySettled(true);
      return;
    }
    if (isReadableLoading) return;

    const cached = localReadableContent || entry.readableContent;
    if (cached) {
      autoAppliedKeyRef.current = autoKey;
      setShowReadable(true);
      setReadabilitySettled(true);
      // 自动展开全文是要给用户一个交代的，不然正文「自己变了」很懵
      showToast(t("entry.auto_readability_on"));
      return;
    }

    if (entry.url && autoReadAttemptedRef.current !== entry.id) {
      autoAppliedKeyRef.current = autoKey;
      autoReadAttemptedRef.current = entry.id;
      setIsReadableLoading(true);
      setReadabilitySettled(false);
      setReadableError(null);
      // 打开文章自动抓全文时也带 rescore=1：若该条此前只有摘要（入库推迟打分），
      // 全文到手后立刻补打一次，避免用户看到的是摘要分。后端会自行判断是否该打。
      fetchReadableContent(entry.id, undefined, false, true)
        .then((content) => {
          setLocalReadable({ entryId: entry.id, content });
          // 抓取期间订阅可能切回原文：只缓存全文，不强行改当前显示模式。
          if (
            autoReadabilityRef.current &&
            activeEntryIdRef.current === entry.id
          ) {
            setShowReadable(true);
          }
        })
        .catch((err) => {
          const message =
            err instanceof Error
              ? err.message
              : "Failed to fetch readable content";
          if (
            activeEntryIdRef.current === entryIdAtStart &&
            autoReadabilityRef.current
          ) {
            setReadableError(message);
          }
        })
        .finally(() => {
          if (activeEntryIdRef.current === entryIdAtStart) {
            setIsReadableLoading(false);
            setReadabilitySettled(true);
          }
        });
      return;
    }

    // 没有 url，或自动抓取已经尝试过（失败也认了）：视为已有结论，让摘要继续。
    setReadabilitySettled(true);
  }, [autoReadability, effectiveModeKey, entry, isReadableLoading, localReadableContent, t]);

  // 手动重新打分（工具栏按钮）：后端异步打分，前端补拉标签刷新徽章。
  const handleRescoreQuality = useCallback(async () => {
    if (!entry || isRescoringQuality) return;
    setIsRescoringQuality(true);
    try {
      await rescoreEntryQuality(entry.id);
      refreshQualityLabel(entry.id);
      showToast(t("entry.rescore_quality_started"));
    } catch (err) {
      const message =
        err instanceof Error ? err.message : t("entry.rescore_quality_failed");
      showToast(message);
    } finally {
      setIsRescoringQuality(false);
    }
  }, [entry, isRescoringQuality, refreshQualityLabel, t]);

  return {
    isReadableLoading,
    readabilitySettled,
    readableContent,
    showReadable,
    readableError,
    isReadableActive,
    baseContent,
    handleToggleReadable,
    handleForceRefreshReadable,
    handleRescoreQuality,
    isRescoringQuality,
  };
}
