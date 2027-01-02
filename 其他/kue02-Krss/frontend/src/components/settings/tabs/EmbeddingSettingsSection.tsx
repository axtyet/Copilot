import { useState } from "react";
import { useTranslation } from "react-i18next";
import {
  AlertTriangle,
  ChevronRight,
  CircleAlert,
  Database,
  RefreshCw,
  RotateCcw,
  Sparkles,
} from "lucide-react";
import { AlertDialog, Button, Spinner } from "@heroui/react";
import { cn } from "@/lib/utils";
import {
  ApiError,
  backfillEmbeddingIndex,
  rebuildEmbeddingIndex,
} from "@/api";
import { useEmbeddingStatus } from "@/hooks/useEmbeddingStatus";
import { showToast } from "@/stores/toast-store";
import { SettingRow } from "@/components/settings/settings-primitives";
import type { AISettings as AISettingsType } from "@/types/settings";

interface EmbeddingSettingsSectionProps {
  settings: AISettingsType;
  onChange: (field: keyof AISettingsType, value: number | string) => void;
}

const inputClass =
  "h-9 w-full min-w-0 rounded-lg border border-border bg-background px-3 text-sm tabular-nums focus:border-primary focus:outline-none";

function clampInt(raw: string, minValue: number, maxValue: number): number {
  const parsed = Number.parseInt(raw, 10);
  if (!Number.isFinite(parsed)) return minValue;
  return Math.min(maxValue, Math.max(minValue, parsed));
}

function clampFloat(raw: string, minValue: number, maxValue: number): number {
  const parsed = Number.parseFloat(raw);
  if (!Number.isFinite(parsed)) return minValue;
  return Math.min(maxValue, Math.max(minValue, parsed));
}

/**
 * 「语义检索」折叠区（issue #23）：
 * 状态卡（模型 / 维度 / 已向量化 / 待处理 / 失败 / 最近错误）+ 重建索引 / 补全最近 N 天，
 * 下面挂范围、上限、批量、最低相似度与高级项（文本字数、查询/文档前缀）。
 */
export function EmbeddingSettingsSection({
  settings,
  onChange,
}: EmbeddingSettingsSectionProps) {
  const { t } = useTranslation();
  const [expanded, setExpanded] = useState(false);
  const [advancedOpen, setAdvancedOpen] = useState(false);
  const statusQuery = useEmbeddingStatus({
    refetchInterval: expanded ? 3500 : false,
  });
  const status = statusQuery.data;
  const [rebuildOpen, setRebuildOpen] = useState(false);
  const [rebuilding, setRebuilding] = useState(false);
  const [backfilling, setBackfilling] = useState(false);
  const [retrying, setRetrying] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);

  const toMessage = (err: unknown) =>
    err instanceof ApiError
      ? err.message
      : err instanceof Error
        ? err.message
        : t("ai_settings.embedding_action_failed");

  const handleRebuild = async () => {
    setRebuilding(true);
    setActionError(null);
    try {
      const res = await rebuildEmbeddingIndex();
      setRebuildOpen(false);
      showToast(
        t("ai_settings.embedding_rebuild_started", {
          model: res.model,
          dim: res.dim,
          queued: res.queued,
        }),
      );
      await statusQuery.refetch();
    } catch (err) {
      setActionError(toMessage(err));
      setRebuildOpen(false);
    } finally {
      setRebuilding(false);
    }
  };

  const handleBackfill = async (retryFailed: boolean) => {
    const days = settings.embeddingScopeDays ?? status?.scopeDays ?? 90;
    if (retryFailed) setRetrying(true);
    else setBackfilling(true);
    setActionError(null);
    try {
      const res = await backfillEmbeddingIndex({ days, retryFailed });
      showToast(
        res.queued > 0
          ? t("ai_settings.embedding_backfill_queued", { count: res.queued })
          : t("ai_settings.embedding_backfill_none"),
      );
      await statusQuery.refetch();
    } catch (err) {
      setActionError(toMessage(err));
    } finally {
      setBackfilling(false);
      setRetrying(false);
    }
  };

  const summary = (() => {
    if (!status) return t("ai_settings.embedding_status_loading");
    if (!status.configured) return t("ai_settings.embedding_summary_unconfigured");
    if (status.needsRebuild) return t("ai_settings.embedding_summary_needs_rebuild");
    if (!status.ready) {
      return status.message || t("ai_settings.embedding_summary_unavailable");
    }
    const parts = [
      status.model || "-",
      t("ai_settings.embedding_summary_embedded", { count: status.embedded }),
    ];
    if (status.pending > 0) {
      parts.push(t("ai_settings.embedding_summary_pending", { count: status.pending }));
    }
    if (status.failed > 0) {
      parts.push(t("ai_settings.embedding_summary_failed", { count: status.failed }));
    }
    return parts.join(" · ");
  })();

  const scopeDays = settings.embeddingScopeDays ?? 90;
  const busy = rebuilding || backfilling || retrying;
  const canBackfill = Boolean(status?.configured && status.ready && !status.needsRebuild);

  return (
    <section
      className="mt-3 overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm"
      data-testid="embedding-settings-section"
    >
      <button
        type="button"
        aria-expanded={expanded}
        aria-controls="embedding-settings-body"
        onClick={() => setExpanded((value) => !value)}
        className="flex w-full items-center gap-2 px-4 py-3.5 text-left transition-colors hover:bg-secondary/30 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
      >
        <ChevronRight
          className={cn(
            "size-4 shrink-0 text-muted-foreground transition-transform duration-150",
            expanded && "rotate-90",
          )}
          aria-hidden="true"
        />
        <span className="flex min-w-0 flex-1 flex-col">
          <span className="text-sm font-semibold text-foreground">
            {t("ai_settings.embedding_section")}
          </span>
          <span className="truncate text-xs text-muted-foreground">{summary}</span>
        </span>
        {status?.running ? (
          <Spinner size="sm" aria-label={t("ai_settings.embedding_running")} />
        ) : null}
        {status?.configured ? (
          <span className="shrink-0 rounded-md bg-secondary/60 px-2 py-0.5 text-xs tabular-nums text-muted-foreground">
            {t("ai_settings.embedding_count_badge", { count: status.embedded })}
          </span>
        ) : null}
      </button>

      {expanded ? (
        <div
          id="embedding-settings-body"
          className="space-y-3 border-t border-border/50 px-4 py-4"
        >
          {/* 状态卡 */}
          <div
            className="rounded-xl border border-border/60 bg-background/50 p-3.5"
            data-testid="embedding-status-card"
          >
            {statusQuery.isLoading ? (
              <div className="flex items-center gap-2 text-xs text-muted-foreground">
                <Spinner size="sm" />
                {t("ai_settings.embedding_status_loading")}
              </div>
            ) : statusQuery.isError ? (
              <div className="flex items-start justify-between gap-3 text-xs text-destructive">
                <span>{t("ai_settings.embedding_status_failed")}</span>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => void statusQuery.refetch()}
                >
                  {t("ai_settings.embedding_refresh")}
                </Button>
              </div>
            ) : status ? (
              <div className="space-y-3">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <div className="flex min-w-0 items-center gap-2">
                    <span className="flex size-7 shrink-0 items-center justify-center rounded-full bg-secondary/70 text-muted-foreground">
                      <Database className="size-3.5" aria-hidden="true" />
                    </span>
                    <div className="min-w-0">
                      <div className="truncate text-sm font-semibold text-foreground">
                        {status.configured
                          ? `${status.providerName || status.source || "-"} · ${status.model || "-"}`
                          : t("ai_settings.embedding_not_configured_title")}
                      </div>
                      <div className="text-xs text-muted-foreground">
                        {status.configured
                          ? t("ai_settings.embedding_status_line", {
                              dim: status.dim,
                              embedded: status.embedded,
                              pending: status.pending,
                              failed: status.failed,
                            })
                          : t("ai_settings.embedding_not_configured_hint")}
                      </div>
                    </div>
                  </div>
                  {status.running ? (
                    <span className="inline-flex items-center gap-1.5 rounded-full bg-secondary/70 px-2 py-0.5 text-[11px] text-muted-foreground">
                      <span className="size-1.5 animate-pulse rounded-full bg-emerald-500" />
                      {t("ai_settings.embedding_running")}
                    </span>
                  ) : null}
                </div>

                {status.needsRebuild ? (
                  <div className="flex items-start gap-2 rounded-lg bg-amber-500/10 px-3 py-2 text-xs leading-relaxed text-amber-700 dark:text-amber-300">
                    <AlertTriangle className="mt-0.5 size-3.5 shrink-0" aria-hidden="true" />
                    <span>{t("ai_settings.embedding_needs_rebuild_hint")}</span>
                  </div>
                ) : null}
                {status.limitReached ? (
                  <div className="flex items-start gap-2 rounded-lg bg-secondary/50 px-3 py-2 text-xs leading-relaxed text-muted-foreground">
                    <CircleAlert className="mt-0.5 size-3.5 shrink-0" aria-hidden="true" />
                    <span>
                      {t("ai_settings.embedding_limit_reached", {
                        max: status.maxEntries,
                      })}
                    </span>
                  </div>
                ) : null}
                {!status.ready && status.configured ? (
                  <div className="flex items-start gap-2 rounded-lg bg-amber-500/10 px-3 py-2 text-xs leading-relaxed text-amber-700 dark:text-amber-300">
                    <AlertTriangle className="mt-0.5 size-3.5 shrink-0" aria-hidden="true" />
                    <span>
                      {status.message || t("ai_settings.embedding_summary_unavailable")}
                    </span>
                  </div>
                ) : null}
                {status.lastError ? (
                  <div className="flex items-start gap-2 rounded-lg bg-destructive/10 px-3 py-2 text-xs leading-relaxed text-destructive">
                    <AlertTriangle className="mt-0.5 size-3.5 shrink-0" aria-hidden="true" />
                    <span className="min-w-0 break-words">
                      {t("ai_settings.embedding_last_error", {
                        error: status.lastError,
                      })}
                    </span>
                  </div>
                ) : null}

                <div className="flex flex-wrap items-center gap-2">
                  <Button
                    size="sm"
                    variant="outline"
                    isDisabled={!status.configured || busy}
                    onPress={() => setRebuildOpen(true)}
                  >
                    <RotateCcw className="size-3.5" aria-hidden="true" />
                    {t("ai_settings.embedding_rebuild")}
                  </Button>
                  <Button
                    size="sm"
                    variant="outline"
                    isDisabled={!canBackfill || busy}
                    onPress={() => void handleBackfill(false)}
                  >
                    {backfilling ? (
                      <Spinner size="sm" />
                    ) : (
                      <Sparkles className="size-3.5" aria-hidden="true" />
                    )}
                    {t("ai_settings.embedding_backfill_days", { days: scopeDays })}
                  </Button>
                  {status.failed > 0 ? (
                    <Button
                      size="sm"
                      variant="ghost"
                      isDisabled={!canBackfill || busy}
                      onPress={() => void handleBackfill(true)}
                    >
                      {retrying ? (
                        <Spinner size="sm" />
                      ) : (
                        <RefreshCw className="size-3.5" aria-hidden="true" />
                      )}
                      {t("ai_settings.embedding_retry_failed", {
                        count: status.failed,
                      })}
                    </Button>
                  ) : null}
                </div>
                {actionError ? (
                  <div className="text-xs leading-relaxed text-destructive">
                    {actionError}
                  </div>
                ) : null}
              </div>
            ) : null}
          </div>

          <p className="text-xs leading-relaxed text-muted-foreground">
            {t("ai_settings.embedding_privacy_note")}
          </p>

          <div className="divide-y divide-border/50">
            <SettingRow
              label={t("ai_settings.embedding_scope_days")}
              hint={t("ai_settings.embedding_scope_days_hint")}
            >
              <input
                type="number"
                aria-label={t("ai_settings.embedding_scope_days")}
                value={settings.embeddingScopeDays ?? 90}
                min={0}
                max={36500}
                onChange={(e) =>
                  onChange(
                    "embeddingScopeDays",
                    clampInt(e.target.value, 0, 36500),
                  )
                }
                className={cn(inputClass, "w-24 shrink-0")}
              />
            </SettingRow>
            <SettingRow
              label={t("ai_settings.embedding_max_entries")}
              hint={t("ai_settings.embedding_max_entries_hint")}
            >
              <input
                type="number"
                aria-label={t("ai_settings.embedding_max_entries")}
                value={settings.embeddingMaxEntries ?? 20000}
                min={100}
                max={200000}
                step={100}
                onChange={(e) =>
                  onChange(
                    "embeddingMaxEntries",
                    clampInt(e.target.value, 100, 200000),
                  )
                }
                className={cn(inputClass, "w-28 shrink-0")}
              />
            </SettingRow>
            <SettingRow
              label={t("ai_settings.embedding_batch_size")}
              hint={t("ai_settings.embedding_batch_size_hint")}
            >
              <input
                type="number"
                aria-label={t("ai_settings.embedding_batch_size")}
                value={settings.embeddingBatchSize ?? 10}
                min={1}
                max={64}
                onChange={(e) =>
                  onChange(
                    "embeddingBatchSize",
                    clampInt(e.target.value, 1, 64),
                  )
                }
                className={cn(inputClass, "w-24 shrink-0")}
              />
            </SettingRow>
            <SettingRow
              label={t("ai_settings.embedding_min_similarity")}
              hint={t("ai_settings.embedding_min_similarity_hint")}
            >
              <input
                type="number"
                aria-label={t("ai_settings.embedding_min_similarity")}
                value={settings.embeddingMinSimilarity ?? 0.3}
                min={0}
                max={1}
                step={0.05}
                onChange={(e) =>
                  onChange(
                    "embeddingMinSimilarity",
                    clampFloat(e.target.value, 0, 1),
                  )
                }
                className={cn(inputClass, "w-24 shrink-0")}
              />
            </SettingRow>
          </div>

          <div>
            <button
              type="button"
              aria-expanded={advancedOpen}
              onClick={() => setAdvancedOpen((value) => !value)}
              className="flex items-center gap-1.5 text-xs font-medium text-muted-foreground transition-colors hover:text-foreground"
            >
              <ChevronRight
                className={cn(
                  "size-3.5 transition-transform duration-150",
                  advancedOpen && "rotate-90",
                )}
                aria-hidden="true"
              />
              {t("ai_settings.embedding_advanced")}
            </button>
            {advancedOpen ? (
              <div className="mt-1 divide-y divide-border/50">
                <SettingRow
                  label={t("ai_settings.embedding_text_chars")}
                  hint={t("ai_settings.embedding_text_chars_hint")}
                >
                  <input
                    type="number"
                    aria-label={t("ai_settings.embedding_text_chars")}
                    value={settings.embeddingTextChars ?? 3000}
                    min={200}
                    max={8000}
                    step={100}
                    onChange={(e) =>
                      onChange(
                        "embeddingTextChars",
                        clampInt(e.target.value, 200, 8000),
                      )
                    }
                    className={cn(inputClass, "w-24 shrink-0")}
                  />
                </SettingRow>
                <SettingRow
                  label={t("ai_settings.embedding_query_prefix")}
                  hint={t("ai_settings.embedding_prefix_hint")}
                >
                  <input
                    type="text"
                    aria-label={t("ai_settings.embedding_query_prefix")}
                    value={settings.embeddingQueryPrefix ?? ""}
                    maxLength={200}
                    placeholder={t("ai_settings.embedding_prefix_placeholder")}
                    onChange={(e) =>
                      onChange("embeddingQueryPrefix", e.target.value)
                    }
                    className={cn(inputClass, "w-56 shrink-0")}
                  />
                </SettingRow>
                <SettingRow
                  label={t("ai_settings.embedding_doc_prefix")}
                  hint={t("ai_settings.embedding_prefix_hint")}
                >
                  <input
                    type="text"
                    aria-label={t("ai_settings.embedding_doc_prefix")}
                    value={settings.embeddingDocPrefix ?? ""}
                    maxLength={200}
                    placeholder={t("ai_settings.embedding_prefix_placeholder")}
                    onChange={(e) =>
                      onChange("embeddingDocPrefix", e.target.value)
                    }
                    className={cn(inputClass, "w-56 shrink-0")}
                  />
                </SettingRow>
              </div>
            ) : null}
          </div>
        </div>
      ) : null}

      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={rebuildOpen}
          onOpenChange={(open) => {
            if (!open && !rebuilding) setRebuildOpen(false);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("ai_settings.embedding_rebuild")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm leading-relaxed text-muted-foreground">
                  {t("ai_settings.embedding_rebuild_confirm")}
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  isDisabled={rebuilding}
                  onPress={() => setRebuildOpen(false)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  isDisabled={rebuilding}
                  onPress={() => void handleRebuild()}
                >
                  {rebuilding ? (
                    <>
                      <Spinner size="sm" />
                      {t("ai_settings.embedding_rebuilding")}
                    </>
                  ) : (
                    t("ai_settings.embedding_rebuild_confirm_action")
                  )}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </section>
  );
}
