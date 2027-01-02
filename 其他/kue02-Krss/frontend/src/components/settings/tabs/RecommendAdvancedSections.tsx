import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  Button,
  Chip,
  Input,
  Pagination,
  Spinner,
  Table,
} from "@heroui/react";
import {
  BrainCircuit,
  ChevronRight,
  Database,
  Gauge,
  History,
  RefreshCw,
  Search,
} from "lucide-react";
import {
  ApiError,
  diagnoseRecommendEntry,
  getAISettings,
  getQualityHistory,
  getRecommendMemoryStatus,
  refreshRecommendMemory,
  scoreRecentQuality,
  updateAISettings,
} from "@/api";
import type {
  MemoryStatus,
  RecommendDiagnosis,
} from "@/types/api";
import type { AISettings as AISettingsType, EntryQualityItem } from "@/types/settings";
import {
  clearPluginProvider,
  fetchProviders,
  selectProvider,
  MEMORY_PROVIDER_KIND,
} from "@/plugins/api";
import type { PluginProvider } from "@/plugins/types";
import { SectionCard, SettingRow } from "@/components/settings/settings-primitives";
import { Select } from "@/components/ui/select";
import { Switch } from "@/components/ui/switch";
import { PluginLogo } from "@/plugins/plugin-icon";
import { showToast } from "@/stores/toast-store";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import {
  describeEffectiveAIScene,
  resolveEffectiveAIScene,
} from "@/lib/ai-scenes";
import { formatDateTime } from "@/lib/table-utils";
import { cn } from "@/lib/utils";

const PROVIDER_SEP = "::";

function errorText(error: unknown, fallback: string): string {
  return error instanceof Error ? error.message : fallback;
}

/**
 * 条目诊断（设置 → 高级）：输入 entryId 调 GET /api/recommend/diagnose，
 * 展示新结构：进入 / 未进入、得分拆解、命中的少看约束、外部记忆命中与跳过原因。
 */
export function EntryDiagnosisSection() {
  const { t } = useTranslation();
  const [entryId, setEntryId] = useState("");
  const [diagnosis, setDiagnosis] = useState<RecommendDiagnosis | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const run = useCallback(async () => {
    const id = entryId.trim();
    if (!id || loading) return;
    setLoading(true);
    setError(null);
    setDiagnosis(null);
    try {
      const result = await diagnoseRecommendEntry(id);
      setDiagnosis(result);
    } catch (e) {
      setError(errorText(e, t("recommend_settings.diagnosis_failed")));
    } finally {
      setLoading(false);
    }
  }, [entryId, loading, t]);

  return (
    <SectionCard
      icon={<Search className="size-4" aria-hidden="true" />}
      title={t("recommend_settings.diagnosis_title")}
      description={t("recommend_settings.diagnosis_desc")}
    >
      <div className="space-y-3 px-1 py-2.5">
        <div className="flex flex-wrap items-center gap-2">
          <Input
            type="text"
            value={entryId}
            onChange={(event) => setEntryId(event.target.value)}
            placeholder={t("recommend_settings.diagnosis_placeholder")}
            aria-label={t("recommend_settings.diagnosis_placeholder")}
            className="h-9 min-w-[180px] flex-1 text-sm"
          />
          <Button
            size="sm"
            variant="primary"
            isDisabled={loading || !entryId.trim()}
            onPress={() => void run()}
          >
            {loading ? <Spinner size="sm" /> : null}
            {t("recommend_settings.diagnosis_run")}
          </Button>
        </div>

        {error ? (
          <p className="rounded-md bg-destructive/10 px-3 py-2 text-xs text-destructive">
            {error}
          </p>
        ) : null}

        {diagnosis ? (
          <div className="space-y-3 text-sm">
            <div className="min-w-0">
              <div className="text-sm font-medium text-foreground">
                {diagnosis.entryTitle || t("recommend_settings.diagnosis_untitled")}
              </div>
              {diagnosis.entryAuthor ? (
                <div className="mt-0.5 text-xs text-muted-foreground">
                  {t("recommend_settings.diagnosis_author", {
                    author: diagnosis.entryAuthor,
                  })}
                </div>
              ) : null}
              <div className="mt-0.5 text-xs text-muted-foreground">
                {diagnosis.recommended
                  ? t("recommend_settings.diagnosis_in", {
                      position: diagnosis.position ?? "—",
                    })
                  : t("recommend_settings.diagnosis_out")}
              </div>
              {diagnosis.entryTags && diagnosis.entryTags.length > 0 ? (
                <div className="mt-1 flex flex-wrap gap-1.5">
                  {diagnosis.entryTags.map((tag) => (
                    <span
                      key={tag}
                      className="rounded-full bg-secondary/60 px-2 py-0.5 text-[11px] text-foreground/85"
                    >
                      {tag}
                    </span>
                  ))}
                </div>
              ) : null}
            </div>

            <div className="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
              {typeof diagnosis.score === "number" && (
                <span>{t("recommend_settings.diagnosis_score", { score: diagnosis.score.toFixed(2) })}</span>
              )}
              {typeof diagnosis.source === "number" && (
                <span>{t("recommend_settings.diagnosis_source", { source: diagnosis.source })}</span>
              )}
              {diagnosis.interestBucket ? (
                <span>{t("recommend_settings.diagnosis_bucket", { bucket: diagnosis.interestBucket })}</span>
              ) : null}
              {diagnosis.slot ? (
                <span>{t("recommend_settings.diagnosis_slot", { slot: diagnosis.slot })}</span>
              ) : null}
            </div>

            {diagnosis.reasons && diagnosis.reasons.length > 0 ? (
              <div className="space-y-1.5">
                <div className="text-xs font-medium text-foreground">
                  {t("recommend_settings.diagnosis_reasons")}
                </div>
                <ul className="flex flex-wrap gap-1.5">
                  {diagnosis.reasons.map((reason) => (
                    <li
                      key={reason.label}
                      className="rounded-full bg-secondary/60 px-2 py-0.5 text-xs text-foreground/85"
                    >
                      {reason.label}
                      {reason.impact ? ` · ${reason.impact}` : ""}
                    </li>
                  ))}
                </ul>
              </div>
            ) : null}

            {diagnosis.constraintHits && diagnosis.constraintHits.length > 0 ? (
              <div className="space-y-1.5">
                <div className="text-xs font-medium text-foreground">
                  {t("recommend_settings.diagnosis_constraints")}
                </div>
                <ul className="space-y-1">
                  {diagnosis.constraintHits.map((constraint) => (
                    <li
                      key={`${constraint.dimension}:${constraint.value}`}
                      className="flex flex-wrap gap-x-2 text-xs text-muted-foreground"
                    >
                      <span>
                        {t(`recommend_settings.constraint_dimension_${constraint.dimension}`)}
                      </span>
                      <span className="text-foreground/85">{constraint.label || constraint.value}</span>
                      {typeof diagnosis.constraintMultiplier === "number" && (
                        <span>×{diagnosis.constraintMultiplier.toFixed(2)}</span>
                      )}
                    </li>
                  ))}
                </ul>
              </div>
            ) : null}

            {diagnosis.externalMemory && diagnosis.externalMemory.length > 0 ? (
              <div className="space-y-1.5">
                <div className="text-xs font-medium text-foreground">
                  {t("recommend_settings.diagnosis_memory_hit")}
                  {typeof diagnosis.memoryBonus === "number" && (
                    <span className="ml-1.5 text-foreground/85">
                      +{diagnosis.memoryBonus.toFixed(2)}
                    </span>
                  )}
                </div>
                <ul className="space-y-1">
                  {diagnosis.externalMemory.map((hit) => (
                    <li
                      key={hit.id}
                      className="flex flex-wrap gap-x-2 text-xs text-muted-foreground"
                    >
                      <span className="text-foreground/85">{hit.title}</span>
                      {hit.source ? <span className="text-muted-foreground/70">{hit.source}</span> : null}
                      <span className="tabular-nums">+{hit.bonus.toFixed(2)}</span>
                    </li>
                  ))}
                </ul>
              </div>
            ) : null}

            {diagnosis.skipReasons && diagnosis.skipReasons.length > 0 ? (
              <div className="space-y-1.5">
                <div className="text-xs font-medium text-foreground">
                  {t("recommend_settings.diagnosis_skip_reasons")}
                </div>
                <ul className="space-y-1">
                  {diagnosis.skipReasons.map((reason) => (
                    <li key={reason} className="text-xs text-muted-foreground">
                      {reason}
                    </li>
                  ))}
                </ul>
              </div>
            ) : null}

            {(() => {
              const trace = diagnosis.trace ?? diagnosis.breakdown;
              if (!trace || trace.length === 0) return null;
              return (
                <div className="space-y-1.5">
                  <div className="text-xs font-medium text-foreground">
                    {t("recommend_settings.diagnosis_breakdown")}
                  </div>
                  <ul className="space-y-1">
                    {trace.map((item) => (
                      <li
                        key={item.key}
                        className="flex flex-wrap gap-x-2 text-xs text-muted-foreground"
                      >
                        <span className="text-foreground/85">{item.label}</span>
                        {typeof item.delta === "number" && (
                          <span className="tabular-nums">
                            {item.delta >= 0 ? "+" : ""}
                            {item.delta.toFixed(2)}
                          </span>
                        )}
                        {typeof item.multiplier === "number" && (
                          <span className="tabular-nums">×{item.multiplier.toFixed(2)}</span>
                        )}
                      </li>
                    ))}
                  </ul>
                </div>
              );
            })()}
          </div>
        ) : null}
      </div>
    </SectionCard>
  );
}

/**
 * 外部记忆（推荐页）：选择 / 清除已安装的 memory Provider，
 * 展示未配置 / 已连接 / 上次召回 / 缓存 / 错误，可手动刷新。
 */
export function MemoryProviderSection() {
  const { t } = useTranslation();
  const [providers, setProviders] = useState<PluginProvider[]>([]);
  const [status, setStatus] = useState<MemoryStatus | null>(null);
  const [busy, setBusy] = useState(false);
  const [loading, setLoading] = useState(true);

  const refresh = useCallback(async () => {
    setLoading(true);
    try {
      const [list, memory] = await Promise.all([
        fetchProviders(MEMORY_PROVIDER_KIND).catch(() => []),
        getRecommendMemoryStatus().catch(() => null),
      ]);
      setProviders(list);
      setStatus(memory);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void refresh();
  }, [refresh]);

  const handleRefresh = useCallback(async () => {
    if (busy) return;
    setBusy(true);
    try {
      await refreshRecommendMemory().catch(() => undefined);
      await refresh();
    } catch (error) {
      showToast(errorText(error, t("recommend_settings.memory_refresh_failed")));
    } finally {
      setBusy(false);
    }
  }, [busy, refresh, t]);

  const current = status?.provider
    ? providers.find(
        (p) => p.pluginId === status.provider!.pluginId && p.id === status.provider!.id,
      )
    : undefined;

  const selectValue = current
    ? `${current.pluginId}${PROVIDER_SEP}${current.id}`
    : "";

  const handleSelect = async (next: string) => {
    if (busy) return;
    if (!next) {
      await handleClear();
      return;
    }
    const sep = next.indexOf(PROVIDER_SEP);
    if (sep < 0) return;
    const pluginId = next.slice(0, sep);
    const id = next.slice(sep + PROVIDER_SEP.length);
    setBusy(true);
    try {
      await selectProvider(MEMORY_PROVIDER_KIND, pluginId, id);
      await refresh();
    } catch (error) {
      showToast(errorText(error, t("recommend_settings.memory_save_failed")));
    } finally {
      setBusy(false);
    }
  };

  const handleClear = async () => {
    if (busy) return;
    setBusy(true);
    try {
      await clearPluginProvider(MEMORY_PROVIDER_KIND);
      await refresh();
    } catch (error) {
      showToast(errorText(error, t("recommend_settings.memory_clear_failed")));
    } finally {
      setBusy(false);
    }
  };

  const connected = status?.configured && status.connected;

  return (
    <SectionCard
      dataTestId="recommend-card-memory"
      icon={<Database className="size-4" aria-hidden="true" />}
      title={t("recommend_settings.memory_title")}
      description={t("recommend_settings.memory_desc")}
      action={
        <Button
          size="sm"
          variant="outline"
          isDisabled={busy || loading}
          onPress={() => void handleRefresh()}
          aria-label={t("recommend_settings.memory_refresh")}
        >
          <RefreshCw className="size-3.5" aria-hidden="true" />
        </Button>
      }
    >
      <div className="space-y-3 px-1 py-2.5">
        <SettingRow label={t("recommend_settings.memory_provider")}>
          <div className="flex w-full flex-wrap items-center justify-end gap-2 sm:w-auto sm:flex-nowrap">
            <Select
              ariaLabel={t("recommend_settings.memory_provider")}
              className="min-w-0 flex-1 sm:w-44 sm:flex-none"
              value={selectValue}
              onChange={(next) => void handleSelect(next)}
              disabled={busy || loading}
              options={[
                { value: "", label: t("recommend_settings.memory_none") },
                ...providers.map((p) => ({
                  value: `${p.pluginId}${PROVIDER_SEP}${p.id}`,
                  label: p.label || p.id,
                  icon: <PluginLogo icon={p.icon} className="size-4 object-contain" />,
                })),
              ]}
            />
            {status?.configured ? (
              <Button
                size="sm"
                variant="ghost"
                className="shrink-0"
                isDisabled={busy}
                onPress={() => void handleClear()}
              >
                {t("recommend_settings.memory_clear")}
              </Button>
            ) : null}
          </div>
        </SettingRow>

        {loading ? (
          <div className="flex items-center gap-2 text-xs text-muted-foreground">
            <Spinner size="sm" />
            {t("recommend_settings.loading")}
          </div>
        ) : (
          <div className="space-y-1.5 rounded-field bg-secondary/20 px-3 py-2.5 text-xs text-muted-foreground">
            <div className="flex flex-wrap items-center gap-x-2 gap-y-1">
              <BrainCircuit className="size-3.5 text-muted-foreground" aria-hidden="true" />
              <span
                className={cn(
                  "font-medium",
                  connected ? "text-foreground" : "text-muted-foreground",
                )}
              >
                {status?.configured
                  ? connected
                    ? t("recommend_settings.memory_connected")
                    : t("recommend_settings.memory_not_connected")
                  : t("recommend_settings.memory_not_configured")}
              </span>
              {status?.provider?.label ? <span>· {status.provider.label}</span> : null}
            </div>
            <div className="flex flex-wrap gap-x-4 gap-y-1">
              <span>
                {t("recommend_settings.memory_last_used", {
                  time: status?.lastRecallAt ? formatDateTime(status.lastRecallAt) : "—",
                })}
              </span>
              <span>
                {t("recommend_settings.memory_cached", {
                  count: status?.itemCount ?? 0,
                })}
              </span>
              {status?.cacheExpiresAt ? (
                <span>
                  {t("recommend_settings.memory_cache_expires", {
                    time: formatDateTime(status.cacheExpiresAt),
                  })}
                </span>
              ) : null}
            </div>
            {status?.lastError ? (
              <p className="text-destructive">{status.lastError}</p>
            ) : null}
            {!status?.configured && providers.length === 0 ? (
              <p>{t("recommend_settings.memory_no_plugin")}</p>
            ) : null}
          </div>
        )}
      </div>
    </SectionCard>
  );
}

/**
 * 阅读画像 · 生效场景（推荐页画像卡内的无外壳内容组件）：只展示画像生成 / 阅读判定
 * 当前实际生效的提供商 · 模型与未配置提示；不含画像正文（正文由画像卡主体渲染）。
 * 点「去设置场景」切到 AI 设置页的模型子标签配置分场景模型。
 */
export function ProfileEffectiveInfo() {
  const { t } = useTranslation();
  const [settings, setSettings] = useState<AISettingsType | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    void (async () => {
      setLoading(true);
      setError(null);
      try {
        const data = await getAISettings();
        if (!cancelled) setSettings(data);
      } catch (e) {
        if (!cancelled) setError(t("recommend_settings.profile_effective_load_failed"));
      } finally {
        if (!cancelled) setLoading(false);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [t]);

  const effectiveText = (
    scene: "recommendProfile" | "recommendJudge",
    unsetKey: string,
  ): string => {
    const effective = resolveEffectiveAIScene(settings, scene);
    if (effective.ready || effective.reason !== "unconfigured") {
      return describeEffectiveAIScene(effective, t);
    }
    return t(unsetKey);
  };

  const goScenes = () => {
    useSettingsModalStore.getState().openWithTab("ai");
  };

  if (loading) {
    return (
      <div className="flex items-center gap-2 text-xs text-muted-foreground">
        <Spinner size="sm" />
        {t("recommend_settings.loading")}
      </div>
    );
  }

  if (error) {
    return (
      <p className="rounded-field bg-destructive/10 px-3 py-2 text-xs text-destructive">
        {error}
      </p>
    );
  }

  return (
    <div
      data-testid="reading-profile-scenes"
      className="rounded-field bg-secondary/25 px-3 py-2.5 text-xs leading-relaxed"
    >
      <div className="grid gap-x-4 gap-y-1 sm:grid-cols-2">
        <div className="flex flex-wrap items-baseline gap-x-1.5">
          <span className="text-muted-foreground">
            {t("recommend_settings.profile_effective_generate")}
          </span>
          <span
            data-testid="reading-profile-generate-provider"
            className="font-medium text-foreground"
          >
            {effectiveText(
              "recommendProfile",
              "recommend_settings.profile_effective_generate_unset",
            )}
          </span>
        </div>
        <div className="flex flex-wrap items-baseline gap-x-1.5">
          <span className="text-muted-foreground">
            {t("recommend_settings.profile_effective_judge")}
          </span>
          <span
            data-testid="reading-profile-judge-provider"
            className="font-medium text-foreground"
          >
            {effectiveText(
              "recommendJudge",
              "recommend_settings.profile_effective_judge_unset",
            )}
          </span>
        </div>
      </div>
      <p className="mt-1.5 text-muted-foreground">
        {t("recommend_settings.profile_effective_hint")}
      </p>
      <div className="mt-1.5 flex flex-wrap items-center gap-x-2 gap-y-1 text-muted-foreground">
        <button
          type="button"
          data-testid="reading-profile-go-scenes"
          className="cursor-pointer text-primary underline-offset-2 hover:underline"
          onClick={goScenes}
        >
          {t("recommend_settings.profile_effective_go_scenes")}
        </button>
      </div>
    </div>
  );
}

/** 质量预览历史记录每页条数（历史会越积越多，分页避免设置弹窗被撑高） */
const QUALITY_PAGE_SIZE = 10;
/** 质量历史首次请求条数 / 每次「显示更多」的增量 / 与服务端口径一致的上限 */
const QUALITY_HISTORY_STEP = 20;
const QUALITY_HISTORY_MAX = 50;

interface EntryQualityRow extends EntryQualityItem {
  entryId: string;
  feed?: string;
  scoredAt?: string;
}

/**
 * 获取全文后重新打分（内容质量卡内的无外壳设置行）：
 * 用户主动抓取全文后是否用新正文重算质量分。开关局部合并保存，失败回滚。
 */
export function RescoreSettingRow() {
  const { t } = useTranslation();
  const [settings, setSettings] = useState<AISettingsType | null>(null);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    void (async () => {
      setLoading(true);
      try {
        const data = await getAISettings();
        if (!cancelled) setSettings(data);
      } catch (e) {
        if (!cancelled) {
          setError(t("recommend_settings.rescore_load_failed"));
        }
      } finally {
        if (!cancelled) setLoading(false);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [t]);

  const checked = settings?.qualityRescoreOnFullText !== false;

  const onChange = async (next: boolean) => {
    if (!settings || saving) return;
    const previous = checked;
    setSaving(true);
    setError(null);
    setSettings({ ...settings, qualityRescoreOnFullText: next });
    try {
      const saved = await updateAISettings({
        ...settings,
        qualityRescoreOnFullText: next,
      });
      setSettings(saved);
    } catch (e) {
      setSettings({ ...settings, qualityRescoreOnFullText: previous });
      setError(
        e instanceof ApiError ? e.message : t("recommend_settings.rescore_save_failed"),
      );
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className="px-1 py-1">
      <SettingRow
        label={t("recommend_settings.quality_rescore_on_full_text")}
        hint={t("recommend_settings.quality_rescore_on_full_text_hint")}
      >
        {loading ? (
          <Spinner size="sm" />
        ) : (
          <Switch
            aria-label={t("recommend_settings.quality_rescore_on_full_text")}
            className="shrink-0"
            checked={checked}
            disabled={loading || saving}
            onCheckedChange={(next) => void onChange(next)}
          />
        )}
      </SettingRow>
      {error ? (
        <p className="mx-1 mb-1.5 rounded-field bg-destructive/10 px-3 py-2 text-xs text-destructive">
          {error}
        </p>
      ) : null}
    </div>
  );
}

/**
 * 内容质量卡：合并「获取全文后重新打分」开关与质量打分历史预览。
 * 历史默认折叠成一行 disclosure，展开才挂载表格；每页 10 条分页，「显示更多」+20、上限 50。
 */
export function QualitySection() {
  const { t } = useTranslation();
  const [qualityRows, setQualityRows] = useState<EntryQualityRow[]>([]);
  const [qualityLoading, setQualityLoading] = useState(false);
  const [qualityError, setQualityError] = useState<string | null>(null);
  const [qualityHistoryLoading, setQualityHistoryLoading] = useState(true);
  const [qualityHistoryLimit, setQualityHistoryLimit] = useState(20);
  const [qualityHistoryHasMore, setQualityHistoryHasMore] = useState(false);
  const [qualityPage, setQualityPage] = useState(1);
  const [historyOpen, setHistoryOpen] = useState(false);

  const qualityPageCount = Math.max(
    1,
    Math.ceil(qualityRows.length / QUALITY_PAGE_SIZE),
  );
  const qualityCurrentPage = Math.min(qualityPage, qualityPageCount);
  const qualityPageStart = (qualityCurrentPage - 1) * QUALITY_PAGE_SIZE;
  const qualityPageRows = qualityRows.slice(
    qualityPageStart,
    qualityPageStart + QUALITY_PAGE_SIZE,
  );
  const canShowMoreHistory = qualityHistoryHasMore;

  const loadQualityHistory = useCallback(
    async (limit = 20, isStale?: () => boolean) => {
      setQualityHistoryLoading(true);
      try {
        const data = await getQualityHistory(limit);
        if (isStale?.()) return;
        const rows: EntryQualityRow[] = (data.scored ?? []).map((item) => ({
          ...item.entry,
          entryId: item.entryId,
          feed: item.feed,
          scoredAt: item.scoredAt,
        }));
        setQualityRows(rows);
        setQualityHistoryHasMore(rows.length >= limit && limit < QUALITY_HISTORY_MAX);
        setQualityError(null);
      } catch (err) {
        if (isStale?.()) return;
        setQualityError(
          err instanceof ApiError
            ? err.message
            : t("recommend_settings.quality_failed"),
        );
      } finally {
        if (!isStale?.()) setQualityHistoryLoading(false);
      }
    },
    [t],
  );

  useEffect(() => {
    let cancelled = false;
    void loadQualityHistory(20, () => cancelled);
    return () => {
      cancelled = true;
    };
  }, [loadQualityHistory]);

  const showMoreQualityHistory = () => {
    const next = Math.min(
      qualityHistoryLimit + QUALITY_HISTORY_STEP,
      QUALITY_HISTORY_MAX,
    );
    setQualityHistoryLimit(next);
    void loadQualityHistory(next);
  };

  const runQualityPreview = async () => {
    setQualityLoading(true);
    setQualityError(null);
    try {
      const data = await scoreRecentQuality(5);
      const failed = Object.entries(data.items ?? {}).filter(
        ([, item]) => item.error,
      );
      await loadQualityHistory();
      setQualityPage(1);
      setHistoryOpen(true);
      if (failed.length > 0) {
        setQualityError(
          failed[0]?.[1].error ||
            t("recommend_settings.quality_failed_count", { count: failed.length }),
        );
      }
    } catch (err) {
      setQualityError(
        err instanceof ApiError
          ? err.message
          : t("recommend_settings.quality_failed"),
      );
    } finally {
      setQualityLoading(false);
    }
  };

  return (
    <SectionCard
      dataTestId="recommend-card-quality"
      icon={<Gauge className="size-4" aria-hidden="true" />}
      title={t("recommend_settings.group_quality_title")}
      description={t("recommend_settings.group_quality_desc")}
      action={
        <Button
          size="sm"
          variant="outline"
          isDisabled={qualityLoading}
          onPress={() => void runQualityPreview()}
        >
          {qualityLoading ? <Spinner size="sm" /> : <Gauge className="size-3.5" />}
          {t("recommend_settings.quality_score_recent")}
        </Button>
      }
    >
      <div className="space-y-3 px-1 py-2.5">
        <RescoreSettingRow />

        <div className="border-t border-border/50" />

        {qualityError && (
          <p className="rounded-field bg-destructive/10 px-3 py-2 text-xs text-destructive">
            {qualityError}
          </p>
        )}

        {qualityHistoryLoading && qualityRows.length === 0 ? (
          <div className="flex items-center gap-2 rounded-field bg-secondary/15 px-3 py-2 text-xs text-muted-foreground">
            <Spinner size="sm" />
            {t("recommend_settings.quality_history_loading")}
          </div>
        ) : qualityRows.length === 0 ? (
          <p className="rounded-field bg-secondary/15 px-3 py-2 text-xs text-muted-foreground">
            {t("recommend_settings.quality_empty")}
          </p>
        ) : (
          <div>
            <button
              type="button"
              data-testid="quality-history-toggle"
              aria-expanded={historyOpen}
              aria-controls="quality-history-body"
              onClick={() => setHistoryOpen((open) => !open)}
              className="flex w-full items-center gap-1.5 rounded-field px-1 py-1.5 text-xs text-muted-foreground transition-colors hover:bg-secondary/20 hover:text-foreground"
            >
              <ChevronRight
                className={cn(
                  "size-3.5 shrink-0 transition-transform duration-150",
                  historyOpen && "rotate-90",
                )}
                aria-hidden="true"
              />
              <History className="size-3.5 shrink-0" aria-hidden="true" />
              <span className="font-medium text-foreground">
                {t("recommend_settings.quality_history_title")}
              </span>
              <span>
                {t("recommend_settings.quality_history_count", {
                  count: qualityRows.length,
                })}
              </span>
            </button>

            {historyOpen && (
              <div id="quality-history-body" className="overflow-x-auto">
                <Table.Root variant="secondary" className="mt-1 w-full">
                  <Table.Content
                    aria-label={t("recommend_settings.quality_preview_title")}
                    className="w-full table-fixed"
                  >
                    <Table.Header>
                      <Table.Column
                        isRowHeader
                        className="min-w-[220px] py-1.5 text-[11px] text-muted-foreground"
                      >
                        {t("recommend_settings.quality_col_title")}
                      </Table.Column>
                      <Table.Column className="w-[88px] py-1.5 text-[11px] text-muted-foreground">
                        {t("recommend_settings.quality_col_quality")}
                      </Table.Column>
                      <Table.Column className="w-[96px] py-1.5 text-[11px] text-muted-foreground">
                        {t("recommend_settings.quality_col_category")}
                      </Table.Column>
                      <Table.Column className="w-[64px] py-1.5 text-[11px] text-muted-foreground">
                        {t("recommend_settings.quality_col_ad")}
                      </Table.Column>
                      <Table.Column className="w-[72px] py-1.5 text-[11px] text-muted-foreground">
                        {t("recommend_settings.quality_col_clickbait")}
                      </Table.Column>
                      <Table.Column className="w-[88px] py-1.5 text-[11px] text-muted-foreground">
                        {t("recommend_settings.quality_col_confidence")}
                      </Table.Column>
                    </Table.Header>
                    <Table.Body>
                      {qualityPageRows.map((row) => (
                        <Table.Row key={row.entryId}>
                          <Table.Cell>
                            <div className="truncate text-[13px] leading-normal">
                              {row.title || row.entryId}
                            </div>
                            <div className="mt-0.5 truncate text-[11px] text-muted-foreground">
                              {row.model || row.providerName || "—"}
                            </div>
                            {(row.feed || row.scoredAt) && (
                              <div className="mt-0.5 flex min-w-0 items-center gap-1.5 text-[11px] text-muted-foreground">
                                <span className="truncate">
                                  {row.feed || t("recommend_settings.quality_deleted_feed")}
                                </span>
                                {row.scoredAt && <span aria-hidden="true">·</span>}
                                {row.scoredAt && (
                                  <span className="shrink-0 tabular-nums">
                                    {formatDateTime(row.scoredAt)}
                                  </span>
                                )}
                              </div>
                            )}
                          </Table.Cell>
                          <Table.Cell>
                            <span className="text-sm font-medium tabular-nums">
                              {row.error ? "—" : row.quality}
                            </span>
                          </Table.Cell>
                          <Table.Cell>
                            <Chip variant="tertiary" className="text-[11px] whitespace-nowrap">
                              {row.error
                                ? t("recommend_settings.quality_failed")
                                : row.category || "—"}
                            </Chip>
                          </Table.Cell>
                          <Table.Cell>
                            <Chip variant="tertiary" className="text-[11px]">
                              {row.isAd
                                ? t("recommend_settings.quality_bool_yes")
                                : t("recommend_settings.quality_bool_no")}
                            </Chip>
                          </Table.Cell>
                          <Table.Cell>
                            <Chip variant="tertiary" className="text-[11px]">
                              {row.isClickbait
                                ? t("recommend_settings.quality_bool_yes")
                                : t("recommend_settings.quality_bool_no")}
                            </Chip>
                          </Table.Cell>
                          <Table.Cell>
                            <span className="text-[12px] tabular-nums text-muted-foreground">
                              {row.error
                                ? "—"
                                : `${Math.round(row.confidence * 100)}%`}
                            </span>
                          </Table.Cell>
                        </Table.Row>
                      ))}
                    </Table.Body>
                  </Table.Content>
                </Table.Root>
                {(qualityPageCount > 1 || canShowMoreHistory) && (
                  <div className="mt-2 flex flex-wrap items-center justify-between gap-2">
                    {qualityPageCount > 1 && (
                      <Pagination
                        size="sm"
                        aria-label={t("recommend_settings.quality_history_pagination")}
                      >
                        <Pagination.Summary className="text-muted-foreground tabular-nums">
                          {t("recommend_settings.quality_history_summary", {
                            from: qualityPageStart + 1,
                            to: Math.min(
                              qualityPageStart + QUALITY_PAGE_SIZE,
                              qualityRows.length,
                            ),
                            total: qualityRows.length,
                          })}
                        </Pagination.Summary>
                        <Pagination.Content className="flex items-center gap-1">
                          <Pagination.Item>
                            <Pagination.Previous
                              isDisabled={qualityCurrentPage <= 1}
                              onPress={() =>
                                setQualityPage((p) => Math.max(1, p - 1))
                              }
                            >
                              <Pagination.PreviousIcon />
                            </Pagination.Previous>
                          </Pagination.Item>
                          {Array.from(
                            { length: qualityPageCount },
                            (_, i) => i + 1,
                          ).map((n) => (
                            <Pagination.Item key={n}>
                              <Pagination.Link
                                isActive={n === qualityCurrentPage}
                                aria-label={t("recommend_settings.quality_history_page", {
                                  page: n,
                                })}
                                onPress={() => setQualityPage(n)}
                              >
                                {n}
                              </Pagination.Link>
                            </Pagination.Item>
                          ))}
                          <Pagination.Item>
                            <Pagination.Next
                              isDisabled={qualityCurrentPage >= qualityPageCount}
                              onPress={() =>
                                setQualityPage((p) =>
                                  Math.min(qualityPageCount, p + 1),
                                )
                              }
                            >
                              <Pagination.NextIcon />
                            </Pagination.Next>
                          </Pagination.Item>
                        </Pagination.Content>
                      </Pagination>
                    )}
                    {canShowMoreHistory && (
                      <Button
                        size="sm"
                        variant="ghost"
                        className="ml-auto"
                        isDisabled={qualityHistoryLoading}
                        onPress={showMoreQualityHistory}
                      >
                        {t("recommend_settings.quality_history_more")}
                      </Button>
                    )}
                  </div>
                )}
              </div>
            )}
          </div>
        )}
      </div>
    </SectionCard>
  );
}
