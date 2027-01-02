import { useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { useQueryClient } from "@tanstack/react-query";
import { Button, Input, Modal, Skeleton, TextArea } from "@heroui/react";
import {
  Check,
  CheckCircle2,
  CircleAlert,
  Copy,
  Link2,
  LogOut,
  Plus,
  QrCode,
  RefreshCw,
  Trash2,
  UserRound,
} from "lucide-react";
import { cn } from "@/lib/utils";
import {
  useAddFavoritePublicAccount,
  useDeleteFavoritePublicAccount,
  useDeleteSiteCredentialAccount,
  useFavoritePublicAccounts,
  useFavoriteStatus,
  useSaveSiteCredential,
  useSiteCredential,
  useSyncFavoriteAccount,
  useSyncFavorites,
} from "@/hooks/useFavorites";
import { getSiteCredential } from "@/api";
import { showToast } from "@/stores/toast-store";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";
import { invokePluginAction } from "@/plugins/api";
import { parseActionResult } from "@/plugins/action-result";
import { QrLoginModal } from "@/plugins/QrLoginModal";
import { dispatchPluginResultNavigate } from "@/plugins/plugin-navigate-host";
import { usePluginLoginActions } from "@/plugins/useLoginActions";
import type { ActionResponse, PluginLoginAction } from "@/plugins/types";
import {
  getFavoriteSourceMeta,
  isPluginFavoriteSource,
  pluginFavoriteSourceId,
} from "./favorites-meta";
import type {
  FavoriteCredentialInput,
  FavoritePublicAccount,
  FavoriteSource,
  FavoriteSourceStatus,
  SiteCookieAccount,
  SiteCredential,
} from "@/types/favorites";

interface FavoritesSourcesDialogProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

/**
 * 收藏来源与登录：内置来源与声明了 credentialSite 的插件来源共用同一套账号区块
 * （凭证库账号 / Cookie 或 Token 输入 / 扫码登录 / 退出）；未声明凭证站点的插件来源
 * 只显示简化卡片，登录态由插件自己管理。公开主页区块按来源挂在对应卡片内。
 */
export function FavoritesSourcesDialog({
  open,
  onOpenChange,
}: FavoritesSourcesDialogProps) {
  const { t } = useTranslation();
  const { data: statusData, isLoading } = useFavoriteStatus(open);
  const saveMutation = useSaveSiteCredential();
  const syncMutation = useSyncFavorites();
  const refreshAccountMutation = useSyncFavoriteAccount();
  const { data: publicData } = useFavoritePublicAccounts(open);
  const addPublicMutation = useAddFavoritePublicAccount();
  const deletePublicMutation = useDeleteFavoritePublicAccount();
  const publicAccounts = publicData?.accounts ?? [];

  // 插件提供的扫码登录动作按站点归类（宿主零站点特判，只做 site 相等匹配）；
  // 没有可用动作时各来源卡片保持现有 Cookie 粘贴回退。
  const loginActions = usePluginLoginActions();
  const loginActionBySite = useMemo(() => {
    const map = new Map<string, PluginLoginAction>();
    for (const action of loginActions) {
      if (!map.has(action.site)) map.set(action.site, action);
    }
    return map;
  }, [loginActions]);

  // 每个来源的凭证草稿（不预填已保存的值，避免把敏感串铺在界面上）；
  // 草稿按 `站点:字段` 存，多字段来源互不串值。
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [publicDrafts, setPublicDrafts] = useState<Record<string, string>>({});
  const [syncingSource, setSyncingSource] = useState<FavoriteSource | null>(null);
  // 按账号独立的刷新 loading：key = `${source}:${accountId}`，互不阻塞。
  const [refreshingAccounts, setRefreshingAccounts] = useState<
    Record<string, boolean>
  >({});
  // 记录每个公开账号加载失败的头像 URL：头像 URL 刷新变化后自动重试，不等重开弹窗。
  const [publicAvatarFailed, setPublicAvatarFailed] = useState<
    Record<string, string>
  >({});
  useEffect(() => {
    if (!open) {
      setDrafts({});
      setPublicDrafts({});
      setSyncingSource(null);
      setRefreshingAccounts({});
      setPublicAvatarFailed({});
    }
  }, [open]);

  const draftKey = (site: string, field: string) => `${site}:${field}`;

  const handleSave = async (status: FavoriteSourceStatus) => {
    const site = status.credentialSite ?? status.source;
    const inputs = status.credentialInputs ?? [];
    const isLegacyCookie = inputs.length === 0;

    if (isLegacyCookie) {
      const cookie = (drafts[draftKey(site, "cookie")] ?? "").trim();
      if (!cookie) return;
      try {
        await saveMutation.mutateAsync({ site, cookie });
        setDrafts((prev) => ({ ...prev, [draftKey(site, "cookie")]: "" }));
        showToast(
          t("favorites.cookie_saved", { source: getFavoriteSourceMeta(site).label }),
        );
      } catch (error) {
        showToast(
          error instanceof Error ? error.message : t("favorites.cookie_save_failed"),
        );
      }
      return;
    }

    const fields: Record<string, string> = {};
    for (const input of inputs) {
      const value = (drafts[draftKey(site, input.field)] ?? "").trim();
      if (value) fields[input.field] = value;
    }
    if (Object.keys(fields).length === 0) return;
    try {
      await saveMutation.mutateAsync({ site, fields });
      setDrafts((prev) => {
        const next = { ...prev };
        for (const input of inputs) next[draftKey(site, input.field)] = "";
        return next;
      });
      const first = inputs[0];
      showToast(
        t("favorites.credential_saved", {
          label: first?.label?.trim() || first?.field || "",
        }),
      );
    } catch (error) {
      showToast(
        error instanceof Error
          ? error.message
          : t("favorites.credential_save_failed"),
      );
    }
  };

  const handleLogout = async (status: FavoriteSourceStatus) => {
    const site = status.credentialSite ?? status.source;
    const isLegacyCookie = (status.credentialInputs ?? []).length === 0;
    try {
      await saveMutation.mutateAsync({ site, cookie: "" });
      showToast(
        t("favorites.logged_out", { source: getFavoriteSourceMeta(site).label }),
      );
    } catch (error) {
      showToast(
        error instanceof Error
          ? error.message
          : isLegacyCookie
            ? t("favorites.cookie_save_failed")
            : t("favorites.credential_save_failed"),
      );
    }
  };

  const handleSync = async (source: FavoriteSource) => {
    if (syncingSource) return;
    setSyncingSource(source);
    try {
      // 点哪个来源的「立即同步」就只同步那个来源（后端按 source 过滤）。
      await syncMutation.mutateAsync(source);
    } catch (error) {
      showToast(
        error instanceof Error ? error.message : t("favorites.sync_failed"),
      );
    } finally {
      setSyncingSource(null);
    }
  };

  const handleRefreshAccount = async (
    source: FavoriteSource,
    accountId: string,
    displayName: string,
  ) => {
    const key = `${source}:${accountId}`;
    if (refreshingAccounts[key]) return;
    setRefreshingAccounts((prev) => ({ ...prev, [key]: true }));
    try {
      const result = await refreshAccountMutation.mutateAsync({
        source,
        accountId,
      });
      if (result.error) {
        showToast(
          t("favorites.account_refresh_failed", {
            name: displayName,
            error: result.error,
          }),
        );
        return;
      }
      const removed = result.removed > 0
        ? t("favorites.account_refreshed_removed", { count: result.removed })
        : "";
      const remaining = (result.remaining ?? 0) > 0
        ? t("favorites.account_refreshed_remaining", {
            count: result.remaining,
          })
        : "";
      showToast(
        t("favorites.account_refreshed", {
          name: displayName,
          added: result.added,
          removed,
          remaining,
        }),
      );
      const warning = result.warnings?.[0];
      if (warning) showToast(warning);
    } catch (error) {
      showToast(
        t("favorites.account_refresh_failed", {
          name: displayName,
          error:
            error instanceof Error ? error.message : t("favorites.sync_failed"),
        }),
      );
    } finally {
      setRefreshingAccounts((prev) => {
        const next = { ...prev };
        delete next[key];
        return next;
      });
    }
  };

  const handleAddPublic = async (source: FavoriteSource, input: string) => {
    const trimmed = input.trim();
    if (!trimmed) return;
    try {
      const account = await addPublicMutation.mutateAsync({
        source,
        input: trimmed,
      });
      setPublicDrafts((prev) => ({ ...prev, [source]: "" }));
      showToast(t("favorites.public_added", { label: account.label }));
      // 新添加的公开来源立刻拉一次，避免加完还要手动再点刷新/同步才看到内容。
      await handleRefreshAccount(
        account.source,
        account.id,
        account.name?.trim() || account.label?.trim() || account.input,
      );
    } catch (error) {
      showToast(
        error instanceof Error ? error.message : t("favorites.public_add_failed"),
      );
    }
  };

  const handleDeletePublic = async (account: FavoritePublicAccount) => {
    try {
      await deletePublicMutation.mutateAsync(account.id);
      const filters = useFavoriteFilterStore.getState();
      if (filters.account === account.id) {
        filters.setAccount(null);
      } else if (filters.folder?.source === account.source) {
        filters.setFolder(null);
      }
      showToast(t("favorites.public_deleted"));
    } catch (error) {
      showToast(
        error instanceof Error ? error.message : t("favorites.public_delete_failed"),
      );
    }
  };

  return (
    <>
      <Modal>
        <Modal.Backdrop
          isOpen={open}
          onOpenChange={(next) => !next && onOpenChange(false)}
        >
          <Modal.Container>
            <Modal.Dialog className="max-w-2xl">
              <Modal.CloseTrigger />
              <div className="text-base font-semibold">{t("favorites.sources_title")}</div>
              <div className="mt-1 text-xs leading-relaxed text-muted-foreground">
                {t("favorites.sources_description")}
              </div>

              <div className="mt-4 max-h-[65vh] space-y-3 overflow-y-auto pr-1">
                {isLoading && (
                  <div className="py-8 text-center text-sm text-muted-foreground">
                    {t("favorites.syncing")}
                  </div>
                )}
                {(statusData?.sources ?? []).map((status) => {
                  const loginSite =
                    status.loginSite ?? status.credentialSite ?? status.source;
                  const site = status.credentialSite ?? status.source;
                  const inputs = status.credentialInputs ?? [];
                  const isLegacyCookie = inputs.length === 0;
                  return (
                    <SourceCard
                      key={status.source}
                      status={status}
                      active={open}
                      site={site}
                      inputs={inputs}
                      isLegacyCookie={isLegacyCookie}
                      loginAction={loginActionBySite.get(loginSite)}
                      draftFor={(field) => drafts[draftKey(site, field)] ?? ""}
                      onDraftField={(field, value) =>
                        setDrafts((prev) => ({
                          ...prev,
                          [draftKey(site, field)]: value,
                        }))
                      }
                      onSave={() => void handleSave(status)}
                      onLogout={() => void handleLogout(status)}
                      onSync={() => void handleSync(status.source)}
                      onRefreshAccount={(accountId, displayName) =>
                        void handleRefreshAccount(
                          status.source,
                          accountId,
                          displayName,
                        )
                      }
                      isAccountRefreshing={(accountId) =>
                        Boolean(
                          refreshingAccounts[`${status.source}:${accountId}`],
                        )
                      }
                      isSaving={saveMutation.isPending}
                      isSyncing={syncingSource === status.source}
                      syncDisabled={
                        syncingSource !== null && syncingSource !== status.source
                      }
                      publicAccounts={publicAccounts.filter(
                        (account) => account.source === status.source,
                      )}
                      publicDraft={publicDrafts[status.source] ?? ""}
                      onPublicDraftChange={(value) =>
                        setPublicDrafts((prev) => ({
                          ...prev,
                          [status.source]: value,
                        }))
                      }
                      onAddPublic={(input) =>
                        void handleAddPublic(status.source, input)
                      }
                      onDeletePublic={(account) => void handleDeletePublic(account)}
                      isPublicPending={addPublicMutation.isPending}
                      publicAvatarFailed={publicAvatarFailed}
                      onPublicAvatarFailed={(accountId, avatar) => {
                        if (!avatar) return;
                        setPublicAvatarFailed((prev) => ({
                          ...prev,
                          [accountId]: avatar,
                        }));
                      }}
                    />
                  );
                })}
              </div>
            </Modal.Dialog>
          </Modal.Container>
        </Modal.Backdrop>
      </Modal>
    </>
  );
}

function cookieTail(cookie: string): string {
  const trimmed = cookie.trim();
  if (trimmed.length <= 6) return "••••••";
  return trimmed.slice(-6);
}

/**
 * 读取站点凭证里的 Cookie：优先新字段表 `fields.cookie`，回退兼容旧顶层 `cookie` 字段。
 * 同站点其它字段（如额外凭证键）不由这里读取，保存时也只更新 cookie，后端原样保留。
 */
function siteCredentialCookie(cred: SiteCredential | undefined): string {
  return cred?.fields?.cookie ?? cred?.cookie ?? "";
}

interface SourceCardProps {
  status: FavoriteSourceStatus;
  active: boolean;
  /** 凭证库站点（credentialSite，缺省回退来源 source）。 */
  site: string;
  /** 凭证输入声明；空数组表示走旧 Cookie 多行输入兼容。 */
  inputs: FavoriteCredentialInput[];
  isLegacyCookie: boolean;
  loginAction?: PluginLoginAction;
  draftFor: (field: string) => string;
  onDraftField: (field: string, value: string) => void;
  onSave: () => void;
  onLogout: () => void;
  onSync: () => void;
  onRefreshAccount: (accountId: string, displayName: string) => void;
  isAccountRefreshing: (accountId: string) => boolean;
  isSaving: boolean;
  isSyncing: boolean;
  syncDisabled?: boolean;
  publicAccounts: FavoritePublicAccount[];
  publicDraft: string;
  onPublicDraftChange: (value: string) => void;
  onAddPublic: (input: string) => void;
  onDeletePublic: (account: FavoritePublicAccount) => void;
  isPublicPending: boolean;
  publicAvatarFailed: Record<string, string>;
  onPublicAvatarFailed: (accountId: string, avatar: string) => void;
}

function SourceCard({
  status,
  active,
  site,
  inputs,
  isLegacyCookie,
  loginAction,
  draftFor,
  onDraftField,
  onSave,
  onLogout,
  onSync,
  onRefreshAccount,
  isAccountRefreshing,
  isSaving,
  isSyncing,
  syncDisabled = false,
  publicAccounts,
  publicDraft,
  onPublicDraftChange,
  onAddPublic,
  onDeletePublic,
  isPublicPending,
  publicAvatarFailed,
  onPublicAvatarFailed,
}: SourceCardProps) {
  const { t } = useTranslation();
  const meta = getFavoriteSourceMeta(status.source, status.name);
  const pluginSource = isPluginFavoriteSource(status.source, status.pluginId);
  const simplifiedPlugin = pluginSource && !status.credentialSite;
  const [copiedKey, setCopiedKey] = useState<string | null>(null);
  const [avatarFailed, setAvatarFailed] = useState<Record<string, boolean>>({});

  const { data: credential, isLoading: accountsLoading } = useSiteCredential(
    site,
    active && Boolean(status.credentialSite),
  );
  const deleteAccountMutation = useDeleteSiteCredentialAccount();
  const queryClient = useQueryClient();

  // 未声明输入时回退旧 Cookie 多行输入；声明后的首字段用于账号行 / 徽章兜底文案。
  const renderInputs: FavoriteCredentialInput[] = isLegacyCookie
    ? [
        {
          field: "cookie",
          label: t("favorites.cookie_input_label", { source: status.name }),
          multiline: true,
        },
      ]
    : inputs;
  const firstInput = renderInputs[0];
  const credentialLabel = firstInput?.label?.trim() || firstInput?.field || "";

  // 插件扫码登录：首动作拉起二维码 → 通用弹窗轮询 → 成功落站点凭证后刷新本来源相关缓存。
  const [qrModal, setQrModal] = useState<{
    response: Extract<ActionResponse, { kind: "qr" }>;
    action: PluginLoginAction;
  } | null>(null);
  const [qrStarting, setQrStarting] = useState(false);

  if (simplifiedPlugin) {
    const pluginId = pluginFavoriteSourceId(status.source, status.pluginId);
    const enabled = status.configured;
    return (
      <div
        className="rounded-xl border border-border/60 p-3"
        data-testid={`favorite-source-${status.source}`}
      >
        <div className="flex flex-wrap items-center gap-2">
          <span className={cn("size-2 rounded-full", meta.dotClass)} />
          <span className="text-sm font-semibold">{status.name}</span>
          <span className="rounded bg-neutral-500/12 px-1.5 py-0.5 text-[10px] font-medium text-muted-foreground">
            {t("favorites.plugin_source_badge", { id: pluginId })}
          </span>
          <span
            className={cn(
              "inline-flex items-center gap-1 rounded-full px-2 py-0.5 text-[11px] font-medium",
              enabled
                ? "bg-emerald-500/12 text-emerald-600 dark:text-emerald-300"
                : "bg-secondary text-muted-foreground",
            )}
          >
            {enabled ? (
              <CheckCircle2 className="size-3" />
            ) : (
              <CircleAlert className="size-3" />
            )}
            {enabled ? t("favorites.plugin_source_connected") : t("favorites.status_unconfigured")}
          </span>
          <span className="text-xs text-muted-foreground">
            {t("favorites.count_items", { count: status.count })}
          </span>
          <span className="ml-auto text-[11px] text-muted-foreground">
            {status.lastSyncAt
              ? t("favorites.last_sync", {
                  time: new Date(status.lastSyncAt).toLocaleString("zh-CN", {
                    month: "short",
                    day: "numeric",
                    hour: "2-digit",
                    minute: "2-digit",
                  }),
                })
              : t("favorites.never_synced")}
          </span>
        </div>
        <div className="mt-2 text-[11px] leading-relaxed text-muted-foreground">
          {t("favorites.plugin_source_hint", { id: pluginId })}
        </div>
        {status.lastError && (
          <div className="mt-2 rounded-lg bg-red-500/10 px-2.5 py-1.5 text-xs text-red-600 dark:text-red-300">
            {status.lastError}
          </div>
        )}
        <div className="mt-2 flex flex-wrap items-center gap-1.5">
          <Button
            size="sm"
            variant="secondary"
            isDisabled={isSyncing || syncDisabled || !status.configured}
            onPress={onSync}
            className="h-8"
          >
            <RefreshCw className={cn("size-3.5", isSyncing && "animate-spin")} />
            {isSyncing ? t("favorites.syncing") : t("favorites.sync_now")}
          </Button>
        </div>
      </div>
    );
  }

  const startQr = async (action: PluginLoginAction) => {
    setQrStarting(true);
    try {
      const result = await invokePluginAction(action.pluginId, action.action, {
        surface: "settings.section",
        selection: {},
        params: {},
      });
      dispatchPluginResultNavigate(result, action.pluginId);
      const parsed = parseActionResult(result);
      if (parsed.kind !== "qr" || !parsed.image) {
        showToast(
          t("plugins.schema_action_failed", {
            reason: t("plugins.schema_qr_error"),
          }),
        );
        return;
      }
      setQrModal({ response: parsed, action });
    } catch (error) {
      showToast(
        error instanceof Error
          ? error.message
          : t("plugins.schema_action_failed", { reason: "" }),
      );
    } finally {
      setQrStarting(false);
    }
  };

  const handleQrRetry = () => {
    const action = qrModal?.action;
    setQrModal(null);
    if (action) void startQr(action);
  };

  const handleQrSuccess = () => {
    setQrModal(null);
    // 与保存凭证同一套缓存口径：站点凭证、收藏状态、插件设置（评论/播放器共用凭证）。
    void queryClient.invalidateQueries({ queryKey: ["site-credentials", site] });
    void queryClient.invalidateQueries({ queryKey: ["favorites", "status"] });
    void queryClient.invalidateQueries({ queryKey: ["pluginSettings"] });
    showToast(t("favorites.login_success", { source: status.name }));
  };

  const accounts = credential?.accounts ?? [];
  const busy = isSaving || deleteAccountMutation.isPending;

  const flashCopied = (key: string) => {
    setCopiedKey(key);
    window.setTimeout(() => {
      setCopiedKey((current) => (current === key ? null : current));
    }, 1500);
  };

  const copyText = async (value: string, key: string) => {
    if (!value) {
      showToast(t("actions.copy_failed"));
      return;
    }
    try {
      await navigator.clipboard.writeText(value);
      flashCopied(key);
    } catch {
      showToast(t("actions.copy_failed"));
    }
  };

  const handleCopyDraft = async () => {
    // 通用字段（Token / API Key）不展示复制草稿按钮，避免把敏感串铺到剪贴板。
    if (!isLegacyCookie) return;
    let value = draftFor("cookie").trim();
    if (!value && status.configured) {
      const primary = accounts.find((account) => account.primary) ?? accounts[0];
      value = primary?.cookie ?? "";
      if (!value) {
        try {
          const cred = await getSiteCredential(site);
          value = siteCredentialCookie(cred);
        } catch {
          value = "";
        }
      }
    }
    await copyText(value, "draft");
  };

  const handleCopyAccount = async (account: SiteCookieAccount) => {
    if (!account.cookie) return;
    await copyText(account.cookie, account.id);
    showToast(t("favorites.copy_account_success"));
  };

  const handleDeleteAccount = async (account: SiteCookieAccount) => {
    try {
      await deleteAccountMutation.mutateAsync({
        site,
        accountId: account.id,
      });
      const filters = useFavoriteFilterStore.getState();
      if (filters.account === account.id) {
        filters.setAccount(null);
      } else if (filters.folder?.source === status.source) {
        filters.setFolder(null);
      }
      showToast(t("favorites.account_deleted"));
    } catch (error) {
      showToast(
        error instanceof Error ? error.message : t("favorites.account_delete_failed"),
      );
    }
  };

  const statusLabel = isLegacyCookie
    ? status.cookieCount > 0
      ? t("favorites.status_cookie_accounts", { count: status.cookieCount })
      : status.publicCount > 0
        ? t("favorites.status_public_accounts", { count: status.publicCount })
        : t("favorites.status_unconfigured")
    : status.configured
      ? t("favorites.credential_configured", { label: credentialLabel })
      : status.publicCount > 0
        ? t("favorites.status_public_accounts", { count: status.publicCount })
        : t("favorites.status_unconfigured");

  const inputPlaceholder = (input: FavoriteCredentialInput): string => {
    if (status.configured) {
      return isLegacyCookie
        ? t("favorites.cookie_replace_placeholder")
        : t("favorites.credential_replace_placeholder");
    }
    if (isLegacyCookie) {
      return status.cookieHint ?? t("favorites.cookie_input_generic_placeholder");
    }
    return input.placeholder ?? t("favorites.credential_input_generic_placeholder");
  };

  const draftsFilled = renderInputs.some(
    (input) => draftFor(input.field).trim().length > 0,
  );
  const requiredMissing = renderInputs.some(
    (input) => input.required && !draftFor(input.field).trim(),
  );
  const canSave = draftsFilled && !requiredMissing;

  return (
    <div
      className="rounded-xl border border-border/60 p-3"
      data-testid={`favorite-source-${status.source}`}
    >
      <div className="flex flex-wrap items-center gap-2">
        <span className={cn("size-2 rounded-full", meta.dotClass)} />
        <span className="text-sm font-semibold">{status.name}</span>
        {pluginSource && (
          <span className="rounded bg-neutral-500/12 px-1.5 py-0.5 text-[10px] font-medium text-muted-foreground">
            {t("favorites.plugin_source_badge", {
              id: pluginFavoriteSourceId(status.source, status.pluginId),
            })}
          </span>
        )}
        <span
          className={cn(
            "inline-flex items-center gap-1 rounded-full px-2 py-0.5 text-[11px] font-medium",
            status.configured
              ? "bg-emerald-500/12 text-emerald-600 dark:text-emerald-300"
              : "bg-secondary text-muted-foreground",
          )}
        >
          {status.configured ? (
            <CheckCircle2 className="size-3" />
          ) : (
            <CircleAlert className="size-3" />
          )}
          {statusLabel}
        </span>
        <span className="text-xs text-muted-foreground">
          {t("favorites.count_items", { count: status.count })}
        </span>
        <span className="ml-auto text-[11px] text-muted-foreground">
          {status.lastSyncAt
            ? t("favorites.last_sync", {
                time: new Date(status.lastSyncAt).toLocaleString("zh-CN", {
                  month: "short",
                  day: "numeric",
                  hour: "2-digit",
                  minute: "2-digit",
                }),
              })
            : t("favorites.never_synced")}
        </span>
      </div>

      {status.lastError && (
        <div className="mt-2 rounded-lg bg-red-500/10 px-2.5 py-1.5 text-xs text-red-600 dark:text-red-300">
          {status.lastError}
        </div>
      )}

      {status.cookieHint && !status.configured && (
        <div className="mt-2 text-[11px] leading-relaxed text-muted-foreground">
          {status.cookieHint}
        </div>
      )}

      {(accountsLoading || accounts.length > 0) && (
        <div className="mt-2.5 space-y-1">
          <div className="flex items-center gap-1.5 text-[11px] font-medium text-muted-foreground">
            <span>
              {isLegacyCookie
                ? t("favorites.cookie_accounts_label")
                : t("favorites.credential_accounts_label")}
            </span>
            {!accountsLoading && (
              <span className="tabular-nums">· {accounts.length}</span>
            )}
          </div>
          {accountsLoading ? (
            <Skeleton className="h-8 w-full rounded-lg" />
          ) : (
            accounts.map((account) => {
              const hasCookie = Boolean(account.cookie?.trim());
              const displayName =
                account.name?.trim() ||
                account.label?.trim() ||
                (hasCookie
                  ? t("favorites.cookie_account_unnamed", {
                      source: status.name,
                      tail: cookieTail(account.cookie ?? ""),
                    })
                  : t("favorites.credential_saved_label", {
                      label: credentialLabel,
                    }));
              const showAvatar =
                Boolean(account.avatar) && !avatarFailed[account.id];
              return (
                <div
                  key={account.id}
                  className="flex items-center gap-2 rounded-lg border border-border/50 bg-muted/25 px-2.5 py-1.5"
                  data-testid={`cookie-account-${account.id}`}
                >
                  <div
                    className="relative flex size-7 shrink-0 items-center justify-center overflow-hidden rounded-full bg-secondary text-[11px] font-semibold text-muted-foreground"
                    aria-hidden="true"
                  >
                    {account.name?.trim() ? (
                      account.name.trim().slice(0, 1).toUpperCase()
                    ) : (
                      <UserRound className="size-3.5" />
                    )}
                    {showAvatar && (
                      <img
                        src={account.avatar}
                        alt=""
                        referrerPolicy="no-referrer"
                        loading="lazy"
                        className="absolute inset-0 size-full object-cover"
                        onError={() =>
                          setAvatarFailed((prev) => ({ ...prev, [account.id]: true }))
                        }
                      />
                    )}
                  </div>
                  <div className="flex min-w-0 flex-1 items-center gap-1.5">
                    <span
                      className="truncate text-xs font-medium"
                      title={displayName}
                    >
                      {displayName}
                    </span>
                    {account.primary && (
                      <span className="shrink-0 rounded bg-emerald-500/12 px-1.5 py-0.5 text-[10px] font-medium text-emerald-600 dark:text-emerald-300">
                        {t("favorites.cookie_primary_badge")}
                      </span>
                    )}
                    {account.source === "plugin" && (
                      <span className="shrink-0 rounded bg-sky-500/12 px-1.5 py-0.5 text-[10px] font-medium text-sky-600 dark:text-sky-300">
                        {t("favorites.cookie_plugin_badge")}
                      </span>
                    )}
                  </div>
                  {hasCookie && (
                    <Button
                      size="sm"
                      variant="ghost"
                      isIconOnly
                      aria-label={t("favorites.copy_account")}
                      isDisabled={busy}
                      onPress={() => void handleCopyAccount(account)}
                      className="size-7 min-w-7 text-muted-foreground hover:text-foreground"
                    >
                      {copiedKey === account.id ? (
                        <Check className="size-3.5" />
                      ) : (
                        <Copy className="size-3.5" />
                      )}
                    </Button>
                  )}
                  <Button
                    size="sm"
                    variant="ghost"
                    isIconOnly
                    aria-label={t("favorites.refresh_account")}
                    data-testid={`refresh-cookie-account-${account.id}`}
                    isDisabled={isAccountRefreshing(account.id)}
                    onPress={() => onRefreshAccount(account.id, displayName)}
                    className="size-7 min-w-7 text-muted-foreground hover:text-foreground"
                  >
                    <RefreshCw
                      className={cn(
                        "size-3.5",
                        isAccountRefreshing(account.id) && "animate-spin",
                      )}
                    />
                  </Button>
                  <Button
                    size="sm"
                    variant="ghost"
                    isIconOnly
                    aria-label={t("favorites.delete_account")}
                    isDisabled={busy}
                    onPress={() => void handleDeleteAccount(account)}
                    className="size-7 min-w-7 text-muted-foreground hover:text-red-500"
                  >
                    <Trash2 className="size-3.5" />
                  </Button>
                </div>
              );
            })
          )}
        </div>
      )}

      <div className="mt-2 space-y-2">
        {renderInputs.map((input) => {
          const value = draftFor(input.field);
          const control = input.multiline ? (
            <TextArea
              aria-label={input.label}
              value={value}
              onChange={(event) => onDraftField(input.field, event.target.value)}
              rows={2}
              className="w-full flex-1 font-mono text-xs"
              placeholder={inputPlaceholder(input)}
            />
          ) : (
            <Input
              aria-label={input.label}
              type={input.secret ? "password" : "text"}
              value={value}
              onChange={(event) => onDraftField(input.field, event.target.value)}
              className="h-8 w-full text-xs"
              placeholder={inputPlaceholder(input)}
            />
          );
          return (
            <div key={input.field}>
              {!isLegacyCookie && Boolean(input.label) && (
                <div className="mb-1 text-[11px] font-medium text-muted-foreground">
                  {input.label}
                </div>
              )}
              {isLegacyCookie ? (
                <div className="flex items-start gap-1.5">
                  {control}
                  <Button
                    size="sm"
                    variant="secondary"
                    isIconOnly
                    aria-label={t("actions.copy")}
                    isDisabled={busy || (!value.trim() && !status.configured)}
                    onPress={() => void handleCopyDraft()}
                    className="mt-0.5 shrink-0"
                  >
                    {copiedKey === "draft" ? (
                      <Check className="size-3.5" />
                    ) : (
                      <Copy className="size-3.5" />
                    )}
                  </Button>
                </div>
              ) : (
                control
              )}
              {input.help && (
                <div className="mt-1 text-[11px] leading-relaxed text-muted-foreground">
                  {input.help}
                </div>
              )}
            </div>
          );
        })}
      </div>

      <div className="mt-2 flex flex-wrap items-center gap-1.5">
        {loginAction && (
          <Button
            size="sm"
            variant="secondary"
            isDisabled={busy || qrStarting}
            onPress={() => void startQr(loginAction)}
            className="h-8"
            data-testid={`qr-login-${status.source}`}
          >
            <QrCode className="size-3.5" />
            {loginAction.label || t("favorites.qr_login")}
          </Button>
        )}
        <Button
          size="sm"
          variant="primary"
          isDisabled={busy || !canSave}
          onPress={onSave}
          className="h-8"
        >
          {isLegacyCookie
            ? t("favorites.save_cookie")
            : t("favorites.save_credential")}
        </Button>
        <Button
          size="sm"
          variant="secondary"
          isDisabled={busy || isSyncing || syncDisabled || !status.configured}
          onPress={onSync}
          className="h-8"
        >
          <RefreshCw className={cn("size-3.5", isSyncing && "animate-spin")} />
          {isSyncing ? t("favorites.syncing") : t("favorites.sync_now")}
        </Button>
        {status.configured && (
          <Button
            size="sm"
            variant="ghost"
            isDisabled={busy}
            onPress={onLogout}
            className="ml-auto h-8 text-muted-foreground"
          >
            <LogOut className="size-3.5" />
            {t("favorites.logout_all")}
          </Button>
        )}
      </div>

      {status.supportsPublic && (
        <PublicAccountsBlock
          accounts={publicAccounts}
          draft={publicDraft}
          onDraftChange={onPublicDraftChange}
          onAdd={onAddPublic}
          onDelete={onDeletePublic}
          isPending={isPublicPending}
          isAccountRefreshing={isAccountRefreshing}
          onRefreshAccount={(accountId, displayName) =>
            onRefreshAccount(accountId, displayName)
          }
          publicAvatarFailed={publicAvatarFailed}
          onPublicAvatarFailed={onPublicAvatarFailed}
        />
      )}

      {qrModal && (
        <QrLoginModal
          pluginId={qrModal.action.pluginId}
          image={qrModal.response.image}
          poll={qrModal.response.poll}
          statusMap={qrModal.response.statusMap}
          expiresAt={qrModal.response.expiresAt}
          onClose={() => setQrModal(null)}
          onSuccess={handleQrSuccess}
          onRetry={handleQrRetry}
        />
      )}
    </div>
  );
}

interface PublicAccountsBlockProps {
  accounts: FavoritePublicAccount[];
  draft: string;
  onDraftChange: (value: string) => void;
  onAdd: (input: string) => void;
  onDelete: (account: FavoritePublicAccount) => void;
  isPending: boolean;
  isAccountRefreshing: (accountId: string) => boolean;
  onRefreshAccount: (accountId: string, displayName: string) => void;
  publicAvatarFailed: Record<string, string>;
  onPublicAvatarFailed: (accountId: string, avatar: string) => void;
}

function PublicAccountsBlock({
  accounts,
  draft,
  onDraftChange,
  onAdd,
  onDelete,
  isPending,
  isAccountRefreshing,
  onRefreshAccount,
  publicAvatarFailed,
  onPublicAvatarFailed,
}: PublicAccountsBlockProps) {
  const { t } = useTranslation();
  return (
    <div
      className="mt-3 space-y-1.5 rounded-xl border border-border/60 p-3"
      data-testid={`public-accounts-${accounts[0]?.source ?? "empty"}`}
    >
      <div className="flex items-center gap-1.5 text-sm font-semibold">
        <Link2 className="size-4 text-muted-foreground" />
        {t("favorites.public_section_label")}
      </div>
      {accounts.length > 0 ? (
        <div className="space-y-1">
          {accounts.map((account) => {
            const displayName =
              account.name?.trim() ||
              account.label?.trim() ||
              account.input;
            const showAvatar =
              Boolean(account.avatar) &&
              publicAvatarFailed[account.id] !== account.avatar;
            const refreshing = isAccountRefreshing(account.id);
            return (
              <div
                key={account.id}
                className="flex items-center gap-2 rounded-lg border border-border/50 bg-muted/25 px-2.5 py-1.5"
                data-testid={`public-account-${account.id}`}
              >
                <span
                  className={cn(
                    "shrink-0 rounded px-1.5 py-0.5 text-[10px] font-medium",
                    getFavoriteSourceMeta(account.source).badgeClass,
                  )}
                >
                  {getFavoriteSourceMeta(account.source).label}
                </span>
                <div
                  className="relative flex size-7 shrink-0 items-center justify-center overflow-hidden rounded-full bg-secondary text-[11px] font-semibold text-muted-foreground"
                  aria-hidden="true"
                >
                  {account.name?.trim() ? (
                    account.name.trim().slice(0, 1).toUpperCase()
                  ) : (
                    <UserRound className="size-3.5" />
                  )}
                  {showAvatar && (
                    <img
                      src={account.avatar}
                      alt=""
                      referrerPolicy="no-referrer"
                      loading="lazy"
                      className="absolute inset-0 size-full object-cover"
                      onError={() =>
                        onPublicAvatarFailed(account.id, account.avatar ?? "")
                      }
                    />
                  )}
                </div>
                <div className="min-w-0 flex-1">
                  <div className="truncate text-xs font-medium">
                    {displayName}
                  </div>
                  <div className="truncate text-[11px] text-muted-foreground">
                    {account.input}
                  </div>
                </div>
                <Button
                  size="sm"
                  variant="ghost"
                  isIconOnly
                  aria-label={t("favorites.refresh_account")}
                  data-testid={`refresh-public-account-${account.id}`}
                  isDisabled={refreshing}
                  onPress={() => onRefreshAccount(account.id, displayName)}
                  className="size-7 min-w-7 text-muted-foreground hover:text-foreground"
                >
                  <RefreshCw
                    className={cn(
                      "size-3.5",
                      refreshing && "animate-spin",
                    )}
                  />
                </Button>
                <Button
                  size="sm"
                  variant="ghost"
                  isIconOnly
                  aria-label={t("favorites.public_delete_aria")}
                  isDisabled={isPending}
                  onPress={() => onDelete(account)}
                  className="size-7 min-w-7 text-muted-foreground hover:text-red-500"
                >
                  <Trash2 className="size-3.5" />
                </Button>
              </div>
            );
          })}
        </div>
      ) : (
        <div
          className="rounded-lg border border-dashed border-border/60 px-2.5 py-1.5 text-[11px] text-muted-foreground"
          data-testid="public-account-empty"
        >
          {t("favorites.public_empty")}
        </div>
      )}
      <div className="flex items-center gap-1.5 pt-1">
        <Input
          aria-label={t("favorites.public_input_label")}
          value={draft}
          onChange={(event) => onDraftChange(event.target.value)}
          onKeyDown={(event) => {
            if (event.key === "Enter") {
              event.preventDefault();
              onAdd(draft);
            }
          }}
          className="h-8 flex-1 text-xs"
          placeholder={t("favorites.public_input_placeholder")}
        />
        <Button
          size="sm"
          variant="secondary"
          isDisabled={isPending || !draft.trim()}
          onPress={() => onAdd(draft)}
          className="h-8 shrink-0"
        >
          <Plus className="size-3.5" />
          {t("favorites.public_add")}
        </Button>
      </div>
    </div>
  );
}
