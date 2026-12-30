import { useCallback, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Chip } from "@heroui/react";
import { showToast } from "@/stores/toast-store";
import { fetchSyncSourceStatus, triggerSyncSourceSync } from "./api";
import type { SyncSourceStatus } from "./api";
import { PluginLogo } from "./plugin-icon";

/** 同步中状态的轮询间隔（与后台任务面板同口径，秒级即可）。 */
const POLL_INTERVAL_MS = 1500;

/** RFC3339 / 空串 → 短日期时间；解析不出就回落「从未同步」。 */
function formatTime(value: string, fallback: string): string {
  if (!value) return fallback;
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return fallback;
  return date.toLocaleString(undefined, {
    month: "short",
    day: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });
}

/**
 * 同步源状态区（总计划 §2.7）。
 *
 * 挂在声明了 `sync.source` 权限的插件卡片内：展示当前生效同步源的上次同步 / 尝试 /
 * 错误 / 警告 / 待推送变更数与同步中指示；「立即同步」手动触发一轮，随后轮询状态直到同步结束。
 * 未配置 / 未启用 / 未授权时给出原因与去插件页授权的引导。
 *
 * `icon` / `name` 可选：传入后在标题行前置插件图标与显示名；缺省保持旧行为。
 */
export function SyncSourceStatusPanel({
  icon,
  name,
  active = false,
  pluginEnabled = true,
  managedCount,
  refreshKey,
}: {
  /** 当前同步源插件图标名（可选） */
  icon?: string;
  /** 当前同步源插件显示名（可选） */
  name?: string;
  /** 是否为当前生效的同步源（卡片内展示「当前同步源」标记） */
  active?: boolean;
  /** 所属插件是否启用；停用时由插件卡片展示暂停说明，不再显示「去启用授权」的通用引导 */
  pluginEnabled?: boolean;
  /** 当前托管的订阅数量（宿主统计；批量转换后归零） */
  managedCount?: number;
  /** 外部触发刷新（例如批量转换完成后让状态/统计立即重读） */
  refreshKey?: number;
} = {}) {
  const { t } = useTranslation();
  const [status, setStatus] = useState<SyncSourceStatus | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const [triggering, setTriggering] = useState(false);
  const timerRef = useRef<number | null>(null);
  const prevSyncingRef = useRef(false);

  const clearTimer = useCallback(() => {
    if (timerRef.current !== null) {
      window.clearInterval(timerRef.current);
      timerRef.current = null;
    }
  }, []);

  const refresh = useCallback(async () => {
    try {
      const next = await fetchSyncSourceStatus();
      const wasSyncing = prevSyncingRef.current;
      prevSyncingRef.current = next.syncing;
      // 上一轮还在同步、这一轮已结束：按最后一次错误给成功 / 失败 toast。
      if (wasSyncing && !next.syncing) {
        if (next.lastError) {
          showToast(
            `${t("plugins.sync_finished_with_error")}：${next.lastError}`,
          );
        } else {
          showToast(t("plugins.sync_finished_ok"));
        }
      }
      setStatus(next);
      setFailed(false);
    } catch {
      setFailed(true);
    } finally {
      setLoaded(true);
    }
  }, [t]);

  useEffect(() => {
    void refresh();
    return clearTimer;
  }, [refresh, clearTimer, refreshKey]);

  // 同步中才挂轮询；结束 / 失败 / 卸载时清掉，不无限请求。
  useEffect(() => {
    if (!loaded || failed || !status?.syncing) {
      clearTimer();
      return;
    }
    timerRef.current = window.setInterval(() => {
      void refresh();
    }, POLL_INTERVAL_MS);
    return clearTimer;
  }, [loaded, failed, status?.syncing, refresh, clearTimer]);

  const trigger = async () => {
    if (triggering) return;
    setTriggering(true);
    try {
      const res = await triggerSyncSourceSync();
      if (!res.started) {
        showToast(t("plugins.sync_already_running"));
      } else {
        showToast(t("plugins.sync_started"));
      }
      await refresh();
    } catch (error) {
      showToast(
        `${t("plugins.sync_trigger_failed")}：${
          error instanceof Error ? error.message : ""
        }`,
      );
    } finally {
      setTriggering(false);
    }
  };

  if (!loaded) {
    return (
      <p
        data-slot="sync-status-loading"
        className="px-1.5 py-2 text-xs text-muted-foreground"
      >
        {t("plugins.sync_loading")}
      </p>
    );
  }

  if (failed || !status) {
    return (
      <div
        data-slot="sync-status-failed"
        className="flex items-center gap-2 px-1.5 py-2"
      >
        <p className="min-w-0 flex-1 text-xs text-destructive">
          {t("plugins.sync_status_failed")}
        </p>
        <Button size="sm" variant="outline" onPress={() => void refresh()}>
          {t("plugins.sync_retry")}
        </Button>
      </div>
    );
  }

  const blocked = !status.configured || !status.enabled;
  const reason =
    status.reason ||
    (!status.configured
      ? t("plugins.sync_not_configured")
      : !status.enabled
        ? t("plugins.sync_not_enabled")
        : "");

  return (
    <section
      data-slot="sync-status"
      data-syncing={status.syncing}
      className="space-y-2 rounded-lg border border-border/60 bg-card px-3 py-2.5"
    >
      <div className="flex items-center gap-2">
        {icon && <PluginLogo icon={icon} className="size-3.5 shrink-0 object-contain" />}
        {name && (
          <span className="truncate text-xs font-medium text-foreground">
            {name}
          </span>
        )}
        <span className="text-xs font-medium text-foreground">
          {t("plugins.sync_title")}
        </span>
        {active && (
          <Chip size="sm" variant="tertiary" className="border border-border text-muted-foreground">
            {t("plugins.sync_source_active")}
          </Chip>
        )}
        {status.syncing && (
          <Chip size="sm" color="accent">
            {t("plugins.syncing")}
          </Chip>
        )}
        {status.label && (
          <span className="truncate text-[11px] text-muted-foreground">
            {status.label}
          </span>
        )}
      </div>

      {typeof managedCount === "number" && (
        <div className="flex justify-between gap-3 text-xs">
          <span className="text-muted-foreground">
            {t("plugins.sync_managed_feeds")}
          </span>
          <span className="tabular-nums text-foreground">
            {t("plugins.sync_managed_feeds_count", { count: managedCount })}
          </span>
        </div>
      )}

      {blocked ? (
        <div className="space-y-1.5">
          {reason && (
            <p className="text-xs leading-relaxed text-muted-foreground">
              {reason}
            </p>
          )}
          {pluginEnabled && (
            <p className="text-xs leading-relaxed text-muted-foreground">
              {t("plugins.sync_manage_hint")}
            </p>
          )}
        </div>
      ) : (
        <div className="space-y-1.5 text-xs">
          <div className="flex justify-between gap-3">
            <span className="text-muted-foreground">
              {t("plugins.sync_last_sync")}
            </span>
            <span className="tabular-nums text-foreground">
              {formatTime(status.lastSyncAt, t("plugins.sync_never"))}
            </span>
          </div>
          <div className="flex justify-between gap-3">
            <span className="text-muted-foreground">
              {t("plugins.sync_last_attempt")}
            </span>
            <span className="tabular-nums text-foreground">
              {formatTime(status.lastAttemptAt, t("plugins.sync_never"))}
            </span>
          </div>
          <div className="flex justify-between gap-3">
            <span className="text-muted-foreground">
              {t("plugins.sync_pending")}
            </span>
            <span className="tabular-nums text-foreground">
              {t("plugins.sync_pending_count", {
                count: status.pendingChanges,
              })}
            </span>
          </div>
          {status.lastWarning && (
            <p className="rounded-md bg-warning/10 px-2 py-1 text-[11px] leading-relaxed text-foreground">
              {status.lastWarning}
            </p>
          )}
          {status.lastError && (
            <p className="rounded-md bg-destructive/10 px-2 py-1 text-[11px] leading-relaxed text-destructive">
              {status.lastError}
            </p>
          )}
          <div className="flex justify-end pt-1">
            <Button
              size="sm"
              variant="outline"
              isDisabled={triggering || status.syncing}
              onPress={() => void trigger()}
            >
              {t("plugins.sync_trigger")}
            </Button>
          </div>
        </div>
      )}
    </section>
  );
}
