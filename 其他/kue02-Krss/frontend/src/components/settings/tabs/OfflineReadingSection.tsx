import { useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button } from "@heroui/react";
import { CloudDownload, Trash2 } from "lucide-react";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { Select } from "@/components/ui/select";
import { SectionCard } from "@/components/settings/settings-primitives";
import {
  MAX_ENTRIES_OPTIONS,
  MAX_MB_OPTIONS,
  RETENTION_DAY_OPTIONS,
  readOfflineCacheSettings,
  saveOfflineCacheSettings,
  type OfflineCacheSettings,
} from "@/lib/offline-cache-settings";
import { clearOfflineCache, pruneOfflineCache } from "@/lib/offline-cache";
import { useOfflineCacheStore } from "@/stores/offline-cache-store";

/**
 * 设置 → 数据控制 → 离线阅读（issue #25）。
 *
 * 设备本地设置：启用开关、保留天数 / 篇数 / 空间上限、立即缓存、一键清空。
 * 统计与待同步条数走离线缓存 store；配额改动即落盘并触发容量清理。
 */

function formatMB(bytes: number): string {
  return (bytes / 1024 / 1024).toFixed(1);
}

export function OfflineReadingSection() {
  const { t } = useTranslation();
  const { stats, isPrefetching, progress, refreshStats, runPrefetch, clearCache, flushPending } =
    useOfflineCacheStore();

  const [settings, setSettings] = useState<OfflineCacheSettings>(() =>
    readOfflineCacheSettings(),
  );
  const [confirmClear, setConfirmClear] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);

  useEffect(() => {
    // 打开设置页：先回放待同步队列，再刷新统计。
    void flushPending();
    void refreshStats();
  }, [refreshStats, flushPending]);

  const persist = (patch: Partial<OfflineCacheSettings>): void => {
    const next = saveOfflineCacheSettings(patch);
    setSettings(next);
  };

  const handleToggle = async (checked: boolean): Promise<void> => {
    setActionError(null);
    persist({ enabled: checked });
    // 关闭后旧缓存不再受配额保护，立即清掉；开启时先按当前配额清理一轮。
    if (checked) {
      await pruneOfflineCache().catch(() => undefined);
    } else {
      await clearOfflineCache().catch(() => undefined);
    }
    await refreshStats();
  };

  const handleRetention = (value: string): void => {
    persist({ retentionDays: Number(value) });
    void pruneOfflineCache().catch(() => undefined);
  };

  const handleMaxEntries = (value: string): void => {
    persist({ maxEntries: Number(value) });
    void pruneOfflineCache().catch(() => undefined);
  };

  const handleMaxMB = (value: string): void => {
    persist({ maxMB: Number(value) });
    void pruneOfflineCache().catch(() => undefined);
  };

  const handlePrefetch = async (): Promise<void> => {
    setActionError(null);
    try {
      await runPrefetch();
    } catch (err) {
      setActionError(
        err instanceof Error ? err.message : t("data_control.offline_prefetch_failed"),
      );
    }
  };

  const handleClear = async (): Promise<void> => {
    setActionError(null);
    try {
      await clearCache();
      setConfirmClear(false);
    } catch (err) {
      setActionError(
        err instanceof Error ? err.message : t("data_control.offline_clear_failed"),
      );
    }
  };

  const dayOptions = RETENTION_DAY_OPTIONS.map((value) => ({
    value: String(value),
    label: t("data_control.offline_days_label", { count: value }),
  }));
  const entryOptions = MAX_ENTRIES_OPTIONS.map((value) => ({
    value: String(value),
    label: t("data_control.offline_entries_label", { count: value }),
  }));
  const mbOptions = MAX_MB_OPTIONS.map((value) => ({
    value: String(value),
    label: t("data_control.offline_mb_label", { count: value }),
  }));

  return (
    <SectionCard
      icon={<CloudDownload className="size-4" strokeWidth={1.75} />}
      title={t("data_control.offline_title")}
      description={t("data_control.offline_desc")}
    >
      <div className="space-y-3">
        {/* 启用开关 + 占用统计 */}
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="min-w-0">
            <div className="text-sm font-medium">
              {t("data_control.offline_enable")}
            </div>
            <div
              className="mt-0.5 text-xs tabular-nums text-muted-foreground"
              aria-live="polite"
            >
              {t("data_control.offline_stats", {
                entries: stats.entries,
                used: formatMB(stats.bytes),
                max: settings.maxMB,
              })}
            </div>
          </div>
          <HeroSwitch
            aria-label={t("data_control.offline_enable")}
            isSelected={settings.enabled}
            onChange={handleToggle}
          />
        </div>

        {stats.pending > 0 && (
          <div className="text-xs tabular-nums text-muted-foreground" aria-live="polite">
            {t("data_control.offline_pending", { count: stats.pending })}
          </div>
        )}

        {/* 配额选择：桌面一行三列，移动端堆叠；label 在上 */}
        {settings.enabled && (
          <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <label className="flex flex-col gap-1.5">
              <span className="text-xs text-muted-foreground">
                {t("data_control.offline_retention")}
              </span>
              <Select
                ariaLabel={t("data_control.offline_retention")}
                value={String(settings.retentionDays)}
                onChange={handleRetention}
                options={dayOptions}
              />
            </label>
            <label className="flex flex-col gap-1.5">
              <span className="text-xs text-muted-foreground">
                {t("data_control.offline_max_entries")}
              </span>
              <Select
                ariaLabel={t("data_control.offline_max_entries")}
                value={String(settings.maxEntries)}
                onChange={handleMaxEntries}
                options={entryOptions}
              />
            </label>
            <label className="flex flex-col gap-1.5">
              <span className="text-xs text-muted-foreground">
                {t("data_control.offline_max_mb")}
              </span>
              <Select
                ariaLabel={t("data_control.offline_max_mb")}
                value={String(settings.maxMB)}
                onChange={handleMaxMB}
                options={mbOptions}
              />
            </label>
          </div>
        )}

        {/* 操作行 */}
        <div className="flex flex-wrap items-center justify-between gap-2 pt-1">
          <div className="text-xs tabular-nums text-muted-foreground">
            {isPrefetching &&
              t("data_control.offline_prefetching", {
                checked: progress.checked,
                total: progress.total,
              })}
          </div>
          <div className="flex items-center gap-2">
            <Button
              size="sm"
              variant="outline"
              isDisabled={!settings.enabled || isPrefetching}
              onPress={() => void handlePrefetch()}
            >
              {isPrefetching ? (
                <span className="size-3.5 animate-spin rounded-full border-2 border-current border-t-transparent" />
              ) : (
                <CloudDownload className="size-3.5" />
              )}
              {t("data_control.offline_prefetch")}
            </Button>
            <Button
              size="sm"
              variant="danger"
              isDisabled={isPrefetching}
              onPress={() => setConfirmClear(true)}
            >
              <Trash2 className="size-3.5" />
              {t("data_control.offline_clear")}
            </Button>
          </div>
        </div>

        {actionError && (
          <div className="break-all rounded-md bg-destructive/10 px-3 py-2 text-xs text-destructive">
            {actionError}
          </div>
        )}
      </div>

      {/* 清空确认：待同步操作保留，只清内容缓存 */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={confirmClear}
          onOpenChange={(open) => !open && setConfirmClear(false)}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("data_control.offline_clear_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm text-muted-foreground">
                  {t("data_control.offline_clear_confirm_body")}
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setConfirmClear(false)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  onPress={() => void handleClear()}
                >
                  {t("data_control.offline_clear_confirm")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </SectionCard>
  );
}
