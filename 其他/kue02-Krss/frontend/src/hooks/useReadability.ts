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
}: UseReadabilityOptions): UseReadabilityReturn {
  const [isReadableLoading, setIsReadableLoading] = useState(false);
  const [readabilitySettled, setReadabilitySettled] = useState(false);
  const [isRescoringQuality, setIsRescoringQuality] = useState(false);
  // 自动抓全文每个条目只尝试一次：抓失败后不要把 effect 变成死循环。
  const autoReadAttemptedRef = useRef<string | null>(null);
  const [localReadableContent, setLocalReadableContent] = useState<
    string | null
  >(null);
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
    setLocalReadableContent(null);
    setShowReadable(false);
    setReadableError(null);
    setReadabilitySettled(false);
    autoReadAttemptedRef.current = null;
    clearQualityTimers();
  }, [entry?.id, clearQualityTimers]);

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
    setIsReadableLoading(true);
    setReadabilitySettled(false);
    setReadableError(null);
    try {
      // 用户主动获取全文：带 rescore=1，让后端用全文重新打分
      const content = await fetchReadableContent(entry.id, undefined, false, true);
      setLocalReadableContent(content);
      setShowReadable(true);
        showToast(t("entry.auto_readability_on"));
      refreshQualityLabel(entry.id);
    } catch (err) {
      const message =
        err instanceof Error ? err.message : "Failed to fetch readable content";
      setReadableError(message);
    } finally {
      setIsReadableLoading(false);
      setReadabilitySettled(true);
    }
  }, [entry, hasReadableContent, isReadableLoading, refreshQualityLabel]);

  const handleForceRefreshReadable = useCallback(async () => {
    if (!entry || !entry.url || isReadableLoading) return;
    setIsReadableLoading(true);
    setReadabilitySettled(false);
    setReadableError(null);
    try {
      // 用户主动强制获取全文：带 rescore=1，让后端用全文重新打分
      const content = await fetchReadableContent(entry.id, undefined, true, true);
      setLocalReadableContent(content);
      setShowReadable(true);
      showToast(t("entry.force_readable_on"));
      refreshQualityLabel(entry.id);
    } catch (err) {
      const message =
        err instanceof Error ? err.message : "Failed to fetch readable content";
      setReadableError(message);
    } finally {
      setIsReadableLoading(false);
      setReadabilitySettled(true);
    }
  }, [entry, isReadableLoading, t, refreshQualityLabel]);

  // Auto-enable readability when entry is selected
  useEffect(() => {
    if (!autoReadability || !entry) {
      setReadabilitySettled(true);
      return;
    }
    if (isReadableLoading) return;
    if (showReadable) {
      setReadabilitySettled(true);
      return;
    }

    if (entry.readableContent) {
      setShowReadable(true);
      setReadabilitySettled(true);
      // 自动展开全文是要给用户一个交代的，不然正文「自己变了」很懵
      showToast(t("entry.auto_readability_on"));
      return;
    }

    if (entry.url && autoReadAttemptedRef.current !== entry.id) {
      autoReadAttemptedRef.current = entry.id;
      setIsReadableLoading(true);
      setReadabilitySettled(false);
      setReadableError(null);
      // 打开文章自动抓全文时也带 rescore=1：若该条此前只有摘要（入库推迟打分），
      // 全文到手后立刻补打一次，避免用户看到的是摘要分。后端会自行判断是否该打。
      fetchReadableContent(entry.id, undefined, false, true)
        .then((content) => {
          setLocalReadableContent(content);
          setShowReadable(true);
        })
        .catch((err) => {
          const message =
            err instanceof Error
              ? err.message
              : "Failed to fetch readable content";
          setReadableError(message);
        })
        .finally(() => {
          setIsReadableLoading(false);
          setReadabilitySettled(true);
        });
      return;
    }

    // 没有 url，或自动抓取已经尝试过（失败也认了）：视为已有结论，让摘要继续。
    setReadabilitySettled(true);
  }, [autoReadability, entry, isReadableLoading, showReadable]);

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
