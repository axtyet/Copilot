import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  Alert,
  Button,
  ProgressBar,
  ToggleButton,
  ToggleButtonGroup,
} from "@heroui/react";
import {
  AlertCircle,
  ArrowUpCircle,
  Bug,
  CheckCircle2,
  ExternalLink,
  Info,
  Link2,
  Loader2,
  RefreshCw,
  Sparkles,
} from "lucide-react";
import {
  SectionCard,
  SettingRow,
} from "@/components/settings/settings-primitives";
import { Switch } from "@/components/ui/switch";
import {
  useUpdateCheckStore,
  type UpdateErrorKind,
} from "@/stores/update-check-store";
import {
  applyUpdate,
  getUpdateStatus,
  setUpdateChannel,
} from "@/api";
import type {
  UpdateChannel,
  UpdateResult,
  UpdateStatus,
} from "@/types/settings";
import { cn } from "@/lib/utils";

const version =
  typeof __APP_VERSION__ !== "undefined" ? __APP_VERSION__ : "dev";

const TECH_STACK = "React · TypeScript · Go · SQLite";

function formatTime(date: Date): string {
  return date.toLocaleTimeString(undefined, {
    hour: "2-digit",
    minute: "2-digit",
  });
}

function formatDateTime(iso: string): string {
  if (!iso) return "";
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return iso;
  return date.toLocaleString(undefined, {
    year: "numeric",
    month: "short",
    day: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });
}

function formatBytes(bytes: number): string {
  if (!bytes || bytes <= 0) return "0 B";
  const units = ["B", "KB", "MB", "GB"];
  let value = bytes;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  return `${value.toFixed(unit === 0 || value >= 10 ? 0 : 1)} ${units[unit]}`;
}

/** 更新器仍在推进中的阶段；进入 idle / failed 即停止轮询。 */
const ACTIVE_UPDATE_STATES = new Set([
  "downloading",
  "verifying",
  "extracting",
  "backing_up",
  "switching",
  "restarting",
]);

const PROGRESS_KEYS: Record<string, string> = {
  downloading: "update.progress_downloading",
  verifying: "update.progress_verifying",
  extracting: "update.progress_extracting",
  backing_up: "update.progress_backing_up",
  switching: "update.progress_switching",
  restarting: "update.progress_restarting",
};

const BLOCKED_KEYS: Record<string, string> = {
  not_managed: "update.blocked_not_managed",
  no_manifest: "update.blocked_no_manifest",
  no_asset: "update.blocked_no_asset",
  schema_too_new: "update.blocked_schema_too_new",
  channel_mismatch: "update.blocked_channel_mismatch",
};

const SOURCE_KEYS: Record<string, string> = {
  seed: "update.version_source_seed",
  self: "update.version_source_self",
  local: "update.version_source_local",
};

function emptyStatus(state: string, targetVersion: string): UpdateStatus {
  return {
    state,
    progress: 0,
    downloadedBytes: 0,
    totalBytes: 0,
    targetVersion,
    error: "",
    updatedAt: new Date().toISOString(),
  };
}

function GithubMark({ className }: { className?: string }) {
  return (
    <svg
      className={className}
      viewBox="0 0 24 24"
      fill="currentColor"
      aria-hidden
    >
      <path d="M12 .5C5.73.5.5 5.73.5 12c0 5.08 3.29 9.39 7.86 10.91.58.11.79-.25.79-.56 0-.28-.01-1.02-.02-2-3.2.7-3.88-1.54-3.88-1.54-.52-1.33-1.28-1.68-1.28-1.68-1.05-.72.08-.7.08-.7 1.16.08 1.77 1.19 1.77 1.19 1.03 1.77 2.7 1.26 3.36.96.1-.75.4-1.26.73-1.55-2.55-.29-5.24-1.28-5.24-5.69 0-1.26.45-2.29 1.19-3.1-.12-.29-.52-1.46.11-3.05 0 0 .97-.31 3.18 1.18a11.1 11.1 0 015.8 0c2.2-1.49 3.17-1.18 3.17-1.18.63 1.59.23 2.76.11 3.05.74.81 1.19 1.84 1.19 3.1 0 4.42-2.69 5.39-5.25 5.68.41.35.78 1.05.78 2.12 0 1.53-.01 2.76-.01 3.14 0 .31.21.68.8.56A11.5 11.5 0 0023.5 12C23.5 5.73 18.27.5 12 .5z" />
    </svg>
  );
}

const LINKS = [
  {
    key: "repo",
    href: "https://github.com/kue02/Krss",
    icon: GithubMark,
  },
  {
    key: "issues",
    href: "https://github.com/kue02/Krss/issues",
    icon: Bug,
  },
  {
    key: "releases",
    href: "https://github.com/kue02/Krss/releases",
    icon: Sparkles,
  },
] as const;

/**
 * 失败原因对应的提示文案。分类在 store 里做（只按 HTTP 状态码），
 * 这里只负责把分类翻成人话 —— i18n 不该进 store。
 */
const ERROR_HINT_KEYS: Record<UpdateErrorKind, string> = {
  rateLimited: "update.check_rate_limited",
  notFound: "update.check_not_found",
  generic: "update.check_failed_hint",
};

export function AboutSettings() {
  const { t } = useTranslation();

  // 状态全部来自全局 store：进主页时已经检查过，这里打开不该再打一次接口，
  // 也不该显示一份和右下角提示不一致的结果。
  const status = useUpdateCheckStore((state) => state.status);
  const result = useUpdateCheckStore((state) => state.result);
  const errorKind = useUpdateCheckStore((state) => state.errorKind);
  const errorMessage = useUpdateCheckStore((state) => state.errorMessage);
  const checkedAtMs = useUpdateCheckStore((state) => state.checkedAt);
  const check = useUpdateCheckStore((state) => state.check);
  const setDetailOpen = useUpdateCheckStore((state) => state.setDetailOpen);
  const autoCheckUpdate = useUpdateCheckStore((state) => state.autoCheckUpdate);
  const setAutoCheckUpdate = useUpdateCheckStore(
    (state) => state.setAutoCheckUpdate,
  );
  const ignoredVersion = useUpdateCheckStore((state) => state.ignoredVersion);

  // 进「关于」页补一次检查：store 里有 30 分钟节流，刚在主页查过就直接返回。
  // 关掉「自动检查更新」后不再自动补查；进来后想看状态可手动点「检查更新」。
  useEffect(() => {
    if (!autoCheckUpdate) return;
    void check();
  }, [check, autoCheckUpdate]);

  const checkedAt = checkedAtMs === null ? null : new Date(checkedAtMs);

  // 自更新（容器内）状态：通道切换 / 立即更新 / 进度轮询。
  const [updateStatus, setUpdateStatus] = useState<UpdateStatus | null>(null);
  // 通道以 /api/update/status 返回的后端持久化值为准：检查失败时 result 可能为空
  // 或停留在旧通道，不能再拿 result 回落成 stable，否则界面会把开发版显示成稳定版、
  // 而且点「稳定版」还会被当成已选中而忽略。
  const channel: UpdateChannel =
    updateStatus?.channel === "dev" ||
    updateStatus?.channel === "stable"
      ? updateStatus.channel
      : result?.channel === "dev"
        ? "dev"
        : "stable";
  const [channelBusy, setChannelBusy] = useState(false);
  const [actionBusy, setActionBusy] = useState<"apply" | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);

  const refreshStatus = useCallback(async (): Promise<UpdateStatus | null> => {
    try {
      const next = await getUpdateStatus();
      setUpdateStatus(next);
      return next;
    } catch {
      // 服务重启期间状态接口会失败（连接被拒/超时），交给轮询重试，不打扰用户。
      return null;
    }
  }, []);

  // 进关于页先读一次状态：可能刷新页面时后台还在下载/重启，也可能是启动失败自动回滚后的结果。
  useEffect(() => {
    void refreshStatus();
  }, [refreshStatus]);

  const activeState =
    !!updateStatus && ACTIVE_UPDATE_STATES.has(updateStatus.state);

  // 有进行中的阶段就轮询；restarting 期间接口会失败，失败也继续等它回来。
  // 回到 idle/failed 后停轮询，并强刷一次版本信息（新版本号 / 上次结果）。
  useEffect(() => {
    if (!activeState) return;
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout> | undefined;

    const tick = async () => {
      const next = await refreshStatus();
      if (cancelled) return;
      if (next && (next.state === "idle" || next.state === "failed")) {
        if (next.state === "failed" && next.error) {
          setActionError(next.error);
        }
        void check({ force: true });
        return;
      }
      timer = setTimeout(() => {
        void tick();
      }, 1000);
    };

    timer = setTimeout(() => {
      void tick();
    }, 600);
    return () => {
      cancelled = true;
      if (timer) clearTimeout(timer);
    };
  }, [activeState, refreshStatus, check]);

  const describeActionError = (message: string): string => {
    if (message.includes("schema_too_new")) {
      return t("update.blocked_schema_too_new");
    }
    if (message.includes("not_managed")) {
      return t("update.blocked_not_managed");
    }
    if (message.includes("no_asset")) {
      return t("update.blocked_no_asset");
    }
    return message;
  };

  const handleChannelChange = async (next: UpdateChannel) => {
    if (next === channel || channelBusy || activeState) return;
    setChannelBusy(true);
    setActionError(null);
    try {
      await setUpdateChannel(next);
      // 即使随后检查失败，后端通道已经切换成功，先同步选中态。
      setUpdateStatus((prev) =>
        prev ? { ...prev, channel: next } : prev,
      );
      await refreshStatus();
      await check({ force: true });
    } catch (error) {
      setActionError(
        `${t("update.channel_switch_failed")}: ${error instanceof Error ? error.message : String(error)}`,
      );
    } finally {
      setChannelBusy(false);
    }
  };

  const handleApply = async () => {
    if (!result || actionBusy || activeState) return;
    const targetVersion = result.targetVersion ?? "";
    setActionBusy("apply");
    setActionError(null);
    try {
      await applyUpdate();
      // 后端在返回 202 前已同步写下 downloading 状态；读取失败时先乐观进入下载态。
      const next = await refreshStatus();
      if (!next) setUpdateStatus(emptyStatus("downloading", targetVersion));
    } catch (error) {
      setActionError(
        `${t("update.install_start_failed")}: ${error instanceof Error ? error.message : String(error)}`,
      );
    } finally {
      setActionBusy(null);
    }
  };

  // 只看结果、不看 status：手动重新检查时如果也依赖 status，
  // 横幅会先消失再出现（闪烁），而这段时间里「有更新」这个事实并没有变。
  const hasUpdate = !!result?.hasUpdate;
  const checking = status === "checking";
  // 用户已经点过「忽略本次更新」的这一版，不再用顶部横幅催他。
  const ignored = !!result && result.latestVersion === ignoredVersion;
  // 顶部横幅什么时候出现：它同时是「有更新 + 可自更新」时的默认安装入口。
  // 关掉自动检查、忽略这一版或不能自更新时横幅不在，安装入口要落到下面的设置行里，
  // 否则用户手动检查出更新后找不到按钮。
  const bannerVisible = hasUpdate && !!result && !ignored && autoCheckUpdate;

  // 版本号统一取后端上报的当前版本：前端构建期注入的 __APP_VERSION__ 和后端
  // 编译进二进制的 config.AppVersion 可能不同（自建镜像尤其常见），
  // 同页显示两个不同版本会让人以为哪儿出错了。
  const currentVersion = result?.currentVersion ?? version;

  const canSelfUpdate = !!result?.canSelfUpdate;
  // 不提供降级：只有当前通道存在比当前更新的版本时才出现安装入口；
  // 切回稳定版而稳定版更旧时只显示「已是最新」，等下一个稳定版发布。
  const showInstall = !!result && result.hasUpdate;
  const blockedReason = result?.blockedReason ?? "";
  const blockedText = blockedReason
    ? t(BLOCKED_KEYS[blockedReason] ?? "update.blocked_generic")
    : null;
  const lastResult: UpdateResult | null =
    updateStatus?.lastResult ?? result?.lastResult ?? null;
  const progressPercent = Math.max(
    0,
    Math.min(100, updateStatus?.progress ?? 0),
  );
  const busy = actionBusy !== null || channelBusy || activeState;
  const actionButtonClass =
    "shrink-0 border border-foreground bg-foreground text-background shadow-none hover:bg-foreground/90";
  const installLabel =
    actionBusy === "apply"
      ? t("update.starting_update")
      : t("update.install_now");

  return (
    <div className="space-y-5">
      {/* 有更新时的提示：用 HeroUI Alert，warning 状态在明暗两套主题下都清晰
          （主题的 --accent 默认是 #000000，primary 在暗色下会变成黑底黑字） */}
      {bannerVisible && result && (
        <Alert
          status="warning"
          className="items-center border border-warning/40 bg-warning-soft"
        >
          <Alert.Indicator>
            <ArrowUpCircle className="size-5" strokeWidth={2} />
          </Alert.Indicator>
          {/* role/aria-live 只挂在文字区：挂在整块 Alert 上会把按钮文案一起念出来 */}
          <Alert.Content role="status" aria-live="polite">
            {/* text-foreground 是必须的：Alert 的 warning 变体默认给标题 text-warning-soft-foreground，
                在 stone/leaf 这类亮色主题上算出来只有 3.45:1 / 3.67:1，14px 正文达不到 AA 4.5:1 */}
            <Alert.Title className="flex flex-wrap items-center gap-2 text-foreground">
              {t("update.available")}
            </Alert.Title>
            {/* 版本号只在下方「最新版本」行出现一次，横幅不再重复 */}
            <Alert.Description className="text-xs leading-relaxed">
              {t("update.available_desc")}
            </Alert.Description>
          </Alert.Content>
          {/* 强调按钮刻意不用 variant="primary"：这套主题的 --accent 默认是 #000000，
              暗色下会变成黑底黑字、和「有更新」的语义也对不上；
              用 foreground 反色，两套主题都翻得过来（同 MCPServersSection 的主按钮） */}
          <div className="flex shrink-0 flex-wrap items-center justify-end gap-2">
            {canSelfUpdate && !activeState && (
              <Button
                size="sm"
                className={actionButtonClass}
                isDisabled={busy}
                onPress={() => void handleApply()}
              >
                {installLabel}
              </Button>
            )}
            <Button
              size="sm"
              variant="outline"
              className="shrink-0"
              onPress={() => setDetailOpen(true)}
            >
              {t("update.view_details")}
            </Button>
          </div>
        </Alert>
      )}

      {/* 品牌区：保留应用身份，换成与设置页一致的卡片质感 */}
      <section className="overflow-hidden rounded-2xl border border-border/60 bg-card/30 p-5 shadow-nf-sm sm:p-6">
        <div className="flex flex-col items-start gap-4 sm:flex-row sm:items-center">
          <img
            src="/logo.svg"
            alt="Krss"
            className="size-16 shrink-0 rounded-2xl shadow-nf sm:size-20"
          />
          <div className="min-w-0">
            <h2 className="text-2xl font-bold tracking-tight text-foreground">
              Krss
            </h2>
            <p className="mt-1.5 max-w-lg text-sm leading-relaxed text-muted-foreground">
              {t("about.tagline")}
            </p>
          </div>
        </div>
      </section>

      {/* 版本更新 */}
      <SectionCard
        icon={
          <RefreshCw
            className={cn("size-4", checking && "animate-spin")}
            strokeWidth={1.75}
          />
        }
        title={t("update.check_title")}
        description={t("update.check_desc")}
        action={
          <Button
            size="sm"
            variant="outline"
            isDisabled={checking}
            onPress={() => void check({ force: true })}
          >
            {checking ? (
              <span className="flex items-center gap-1.5">
                <Loader2 className="size-3.5 animate-spin" />
                {t("update.checking")}
              </span>
            ) : result ? (
              t("update.recheck")
            ) : (
              t("update.check_now")
            )}
          </Button>
        }
      >
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("update.channel")}
            hint={t("update.channel_desc")}
          >
            <div className="flex items-center gap-2">
              {channelBusy && (
                <Loader2 className="size-3.5 animate-spin text-muted-foreground" />
              )}
              <ToggleButtonGroup
                selectionMode="single"
                size="sm"
                selectedKeys={new Set([channel])}
                isDisabled={channelBusy || actionBusy !== null || activeState}
                onSelectionChange={(keys) => {
                  const first = [...keys].map(String)[0];
                  if (first === "stable" || first === "dev") {
                    void handleChannelChange(first);
                  }
                }}
              >
                <ToggleButton id="stable">
                  {t("update.channel_stable")}
                </ToggleButton>
                <ToggleButton id="dev">{t("update.channel_dev")}</ToggleButton>
              </ToggleButtonGroup>
            </div>
          </SettingRow>
          <SettingRow
            label={t("update.auto_check")}
            hint={t("update.auto_check_desc")}
          >
            <Switch
              checked={autoCheckUpdate}
              onCheckedChange={setAutoCheckUpdate}
              aria-label={t("update.auto_check")}
            />
          </SettingRow>
          <SettingRow label={t("update.current_version")}>
            <div className="flex flex-wrap items-center justify-end gap-x-2 gap-y-1 text-sm text-muted-foreground">
              <span className="font-mono text-[13px] text-foreground">
                v{currentVersion}
              </span>
              {result?.currentCommit && (
                <>
                  <span aria-hidden className="text-border">
                    ·
                  </span>
                  <span
                    className="font-mono text-[13px]"
                    title={result.currentCommit}
                  >
                    {result.currentCommit.slice(0, 7)}
                  </span>
                </>
              )}
              {result?.currentBuiltAt && (
                <>
                  <span aria-hidden className="text-border">
                    ·
                  </span>
                  <span>{formatDateTime(result.currentBuiltAt)}</span>
                </>
              )}
              {result?.versionSource && (
                <>
                  <span aria-hidden className="text-border">
                    ·
                  </span>
                  <span>
                    {t(
                      SOURCE_KEYS[result.versionSource] ??
                        "update.version_source_local",
                    )}
                  </span>
                </>
              )}
            </div>
          </SettingRow>
          <SettingRow
            label={t("update.latest_version")}
            hint={
              status === "success" &&
              result &&
              !result.hasUpdate &&
              result.channel === "stable" &&
              result.currentAheadOfChannel
                ? t("update.ahead_of_stable_hint")
                : undefined
            }
            hintMode="inline"
          >
            {checking && (
              <span className="flex items-center gap-2 text-sm text-muted-foreground">
                <Loader2 className="size-3.5 animate-spin" />
                {t("update.checking")}
              </span>
            )}
            {status === "error" && (
              <span
                className="flex items-center gap-1.5 text-sm text-destructive"
                title={errorMessage ?? undefined}
              >
                <AlertCircle className="size-4" />
                {t("update.check_failed")}
              </span>
            )}
            {status === "success" && result && (
              <span
                className={cn(
                  "flex items-center gap-1.5 text-sm",
                  result.hasUpdate
                    ? "font-medium text-warning-soft-foreground"
                    : "font-medium text-success-soft-foreground",
                )}
              >
                {result.hasUpdate ? (
                  <>
                    <ArrowUpCircle className="size-4" />
                    <span className="font-mono text-[13px]">
                      {result.latestVersion}
                    </span>
                    <span className="text-muted-foreground">
                      {t("update.has_update_short")}
                    </span>
                  </>
                ) : (
                  <>
                    <CheckCircle2 className="size-4" />
                    <span className="text-muted-foreground">
                      {t("update.up_to_date_short")}
                    </span>
                  </>
                )}
              </span>
            )}
          </SettingRow>
          {status === "success" && result?.hasUpdate && result.releaseUrl && (
            <SettingRow label={t("update.release_page")}>
              <a
                href={result.releaseUrl}
                target="_blank"
                rel="noopener noreferrer"
                className="inline-flex items-center gap-1 text-sm text-foreground underline decoration-foreground/30 underline-offset-2 transition-colors hover:decoration-foreground"
              >
                {t("update.open_on_github")}
                <ExternalLink className="size-3.5" strokeWidth={1.75} />
              </a>
            </SettingRow>
          )}
          {/* 已是最新也能看这版改了什么：文案进详情弹窗，弹窗里会展示当前版本自身的说明。
              有更新时顶部横幅已经给了「查看更新内容」，这里不再重复一个入口。 */}
          {status === "success" && result && !result.hasUpdate && (
            <SettingRow label={t("update.release_notes")}>
              <Button
                size="sm"
                variant="ghost"
                onPress={() => setDetailOpen(true)}
                className="h-auto min-w-0 px-0 text-sm font-normal text-foreground underline decoration-foreground/30 underline-offset-2 hover:bg-transparent hover:decoration-foreground"
              >
                {t("update.view_details")}
              </Button>
            </SettingRow>
          )}
          {/* 可自更新且横幅在时横幅里已经有主按钮；这里补上横幅不在时的入口
              （自动检查关闭 / 忽略本次更新 / 切回稳定版），以及不能自更新时的原因说明 */}
          {status === "success" &&
            result &&
            showInstall &&
            (!hasUpdate || !bannerVisible || !canSelfUpdate) && (
              <SettingRow label={t("update.install_action")}>
                {canSelfUpdate ? (
                  <Button
                    size="sm"
                    className={actionButtonClass}
                    isDisabled={busy}
                    onPress={() => void handleApply()}
                  >
                    {actionBusy === "apply" ? (
                      <span className="flex items-center gap-1.5">
                        <Loader2 className="size-3.5 animate-spin" />
                        {installLabel}
                      </span>
                    ) : (
                      installLabel
                    )}
                  </Button>
                ) : blockedText ? (
                  <span className="max-w-md text-end text-xs leading-relaxed text-muted-foreground">
                    {blockedText}
                  </span>
                ) : null}
              </SettingRow>
            )}
        </div>
        {updateStatus && activeState && (
          <div className="space-y-2 px-1 py-3">
            <div className="flex items-center justify-between gap-3 text-sm">
              <span className="flex min-w-0 flex-wrap items-center gap-1.5 text-foreground">
                <Loader2 className="size-3.5 shrink-0 animate-spin" />
                {t(PROGRESS_KEYS[updateStatus.state] ?? "update.progress_label")}
                {updateStatus.targetVersion && (
                  <span className="font-mono text-xs text-muted-foreground">
                    {updateStatus.targetVersion}
                  </span>
                )}
              </span>
              <span className="shrink-0 text-xs text-muted-foreground">
                {t("update.progress_percent", { percent: progressPercent })}
              </span>
            </div>
            <ProgressBar
              value={progressPercent}
              aria-label={t("update.progress_label")}
              className="block w-full"
            >
              <ProgressBar.Track className="h-1.5 bg-content2">
                <ProgressBar.Fill />
              </ProgressBar.Track>
            </ProgressBar>
            {updateStatus.state === "downloading" &&
              updateStatus.totalBytes > 0 && (
                <p className="text-[11px] text-muted-foreground">
                  {t("update.progress_bytes", {
                    downloaded: formatBytes(updateStatus.downloadedBytes),
                    total: formatBytes(updateStatus.totalBytes),
                  })}
                </p>
              )}
          </div>
        )}
        {lastResult && !activeState && (
          <Alert
            status={
              lastResult.result === "ok"
                ? "success"
                : lastResult.result === "rolled_back"
                  ? "warning"
                  : "danger"
            }
            className={cn(
              "mb-2 items-start",
              lastResult.result === "rolled_back" &&
                "border border-warning/40 bg-warning-soft",
            )}
          >
            <Alert.Indicator>
              {lastResult.result === "ok" ? (
                <CheckCircle2 className="size-4" />
              ) : (
                <AlertCircle className="size-4" />
              )}
            </Alert.Indicator>
            <Alert.Content>
              <Alert.Title className="text-sm text-foreground">
                {lastResult.result === "ok"
                  ? t("update.result_ok", { to: lastResult.to })
                  : lastResult.result === "rolled_back"
                    ? t("update.result_rolled_back", {
                        from: lastResult.from,
                        to: lastResult.to,
                      })
                    : t("update.result_failed")}
              </Alert.Title>
              {(lastResult.reason || lastResult.backup) && (
                <Alert.Description className="text-xs leading-relaxed">
                  {lastResult.reason && (
                    <span className="block break-words">
                      {lastResult.reason}
                    </span>
                  )}
                  {lastResult.backup && (
                    <span className="block break-all">
                      {t("update.result_backup", { path: lastResult.backup })}
                    </span>
                  )}
                </Alert.Description>
              )}
            </Alert.Content>
          </Alert>
        )}
        {actionError && (
          <p className="px-1 pb-2 pt-1 text-xs break-words text-destructive">
            {describeActionError(actionError)}
          </p>
        )}
        {status === "error" && (
          <p className="px-1 pb-2 pt-1 text-xs text-muted-foreground">
            {t(
              errorKind === "notFound" && channel === "dev"
                ? "update.check_not_found_dev"
                : ERROR_HINT_KEYS[errorKind],
            )}
          </p>
        )}
        {status === "success" && checkedAt && (
          <p className="px-1 pb-2 pt-1 text-xs text-muted-foreground/80">
            {t("update.checked_at", { time: formatTime(checkedAt) })}
          </p>
        )}
      </SectionCard>

      {/* 应用信息 */}
      <SectionCard
        icon={<Info className="size-4" strokeWidth={1.75} />}
        title={t("about.info")}
      >
        <div className="divide-y divide-border/50">
          <SettingRow label={t("about.license")}>
            <span className="text-sm text-muted-foreground">GPL v2</span>
          </SettingRow>
          <SettingRow label={t("about.tech_stack")}>
            <span className="text-sm text-muted-foreground">{TECH_STACK}</span>
          </SettingRow>
        </div>
      </SectionCard>

      {/* 链接区 */}
      <SectionCard
        icon={<Link2 className="size-4" strokeWidth={1.75} />}
        title={t("about.links")}
        description={t("about.description")}
      >
        <div className="divide-y divide-border/50">
          {LINKS.map(({ key, href, icon: Icon }) => (
            <a
              key={key}
              href={href}
              target="_blank"
              rel="noopener noreferrer"
              className="group flex items-center gap-3 px-1 py-2.5 text-sm text-foreground transition-colors hover:bg-item-hover"
            >
              <span className="flex size-8 shrink-0 items-center justify-center rounded-[var(--radius)] bg-secondary/40 text-muted-foreground transition-colors group-hover:text-foreground">
                <Icon className="size-4" />
              </span>
              <span className="min-w-0 flex-1 truncate">{t(`about.${key}`)}</span>
              <ExternalLink
                className="size-3.5 shrink-0 text-muted-foreground/70 transition-colors group-hover:text-foreground"
                strokeWidth={1.75}
              />
            </a>
          ))}
        </div>
      </SectionCard>

      {/* 页脚 */}
      <p className="pb-1 text-center text-xs text-muted-foreground">
        {t("about.made_with")}
      </p>
    </div>
  );
}
