import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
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
import {
  createBilibiliLoginQRCode,
  createZhihuLoginQRCode,
  pollBilibiliLoginStatus,
  pollZhihuLoginStatus,
  resumeZhihuLoginQRCode,
  type BilibiliLoginQRCode,
  type ZhihuLoginQRCode,
} from "@/plugins/api";
import { ZhihuVerifyPanel } from "@/components/zhihu/ZhihuVerifyPanel";
import { buildZhihuVerifyUrl } from "@/components/zhihu/zhihu-verify";
import { getSiteCredential } from "@/api";
import { showToast } from "@/stores/toast-store";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";
import {
  FAVORITE_SOURCE_ORDER,
  favoriteSourceMeta,
} from "./favorites-meta";
import type {
  FavoritePublicAccount,
  FavoriteSource,
  FavoriteSourceStatus,
  SiteCookieAccount,
} from "@/types/favorites";

interface FavoritesSourcesDialogProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

type QrState =
  | "loading"
  | "not_scanned"
  | "scanned"
  | "expired"
  | "risk_control"
  | "error";

/**
 * 收藏来源与登录：B站 / 知乎 / X 三张卡。
 *
 * Cookie 写到统一的站点凭证（/api/site-credentials/:site），B站/知乎同时回写评论插件
 * 的旧 Cookie 键 —— 所以在这里登录一次，评论面板和视频播放器也直接是登录态。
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

  // 每个来源的 Cookie 草稿（不预填已保存的值，避免把敏感串铺在界面上）
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [publicDraft, setPublicDraft] = useState("");
  const [syncingSource, setSyncingSource] = useState<FavoriteSource | null>(null);
  // 按账号独立的刷新 loading：key = `${source}:${accountId}`，互不阻塞。
  const [refreshingAccounts, setRefreshingAccounts] = useState<
    Record<string, boolean>
  >({});
  // 记录每个公开账号加载失败的头像 URL：头像 URL 刷新变化后自动重试，不等重开弹窗。
  const [publicAvatarFailed, setPublicAvatarFailed] = useState<
    Record<string, string>
  >({});
  const [qrSource, setQrSource] = useState<"bilibili" | "zhihu" | null>(null);
  const [qrLogin, setQrLogin] = useState<
    BilibiliLoginQRCode | ZhihuLoginQRCode | null
  >(null);
  const [qrState, setQrState] = useState<QrState>("loading");
  const [qrRisk, setQrRisk] = useState<{ message: string; redirect?: string } | null>(
    null,
  );
  const [qrPolling, setQrPolling] = useState(false);
  const [qrVerifyOpen, setQrVerifyOpen] = useState(false);
  const [qrResuming, setQrResuming] = useState(false);

  useEffect(() => {
    if (!open) {
      setDrafts({});
      setPublicDraft("");
      setSyncingSource(null);
      setRefreshingAccounts({});
      setPublicAvatarFailed({});
      setQrSource(null);
      setQrPolling(false);
      setQrVerifyOpen(false);
      setQrResuming(false);
    }
  }, [open]);

  const startQrLogin = useCallback(async (source: "bilibili" | "zhihu") => {
    setQrSource(source);
    setQrLogin(null);
    setQrRisk(null);
    setQrState("loading");
    setQrVerifyOpen(false);
    setQrResuming(false);
    setQrPolling(false);
    try {
      const result =
        source === "bilibili"
          ? await createBilibiliLoginQRCode()
          : await createZhihuLoginQRCode();
      setQrLogin(result);
      setQrState("not_scanned");
      setQrPolling(true);
    } catch {
      setQrState("error");
    }
  }, []);

  useEffect(() => {
    if (!qrSource || !qrLogin || !qrPolling) return;
    let alive = true;
    let busy = false;
    let failCount = 0;
    const timer = window.setInterval(async () => {
      if (busy) return;
      busy = true;
      try {
        const result: {
          status: string;
          cookie?: string;
          message?: string;
          redirect?: string;
        } =
          qrSource === "bilibili"
            ? await pollBilibiliLoginStatus(qrLogin.qrcodeKey)
            : await pollZhihuLoginStatus(qrLogin.qrcodeKey);
        if (!alive) return;
        failCount = 0;
        if (result.status === "success" && result.cookie) {
          await saveMutation.mutateAsync({ site: qrSource, cookie: result.cookie });
          if (!alive) return;
          showToast(
            t("favorites.login_success", {
              source: favoriteSourceMeta[qrSource].label,
            }),
          );
          setQrPolling(false);
          setQrSource(null);
          setQrLogin(null);
          return;
        }
        if (result.status === "expired") {
          setQrPolling(false);
          setQrState("expired");
          return;
        }
        if (result.status === "risk_control" || result.status === "error") {
          setQrRisk({ message: result.message ?? "", redirect: result.redirect });
          setQrState(result.status === "risk_control" ? "risk_control" : "error");
          setQrPolling(false);
          if (result.status === "error") setQrVerifyOpen(false);
          return;
        }
        setQrState(result.status === "scanned" ? "scanned" : "not_scanned");
      } catch {
        failCount += 1;
        if (alive && failCount >= 5) {
          setQrPolling(false);
          setQrState("error");
        }
      } finally {
        busy = false;
      }
    }, 1500);
    return () => {
      alive = false;
      window.clearInterval(timer);
    };
  }, [qrSource, qrLogin, qrPolling, saveMutation, t]);

  const handleResumeZhihu = useCallback(async () => {
    if (qrSource !== "zhihu" || !qrLogin || qrResuming) return;
    setQrResuming(true);
    try {
      const result = await resumeZhihuLoginQRCode(qrLogin.qrcodeKey);
      setQrLogin(result);
      setQrState("not_scanned");
      setQrRisk(null);
      setQrVerifyOpen(false);
      setQrPolling(true);
    } catch {
      setQrState("error");
      setQrRisk({
        message: t("plugins.zhihu_comments.qr_resume_failed"),
      });
      setQrVerifyOpen(false);
      setQrPolling(false);
    } finally {
      setQrResuming(false);
    }
  }, [qrLogin, qrResuming, qrSource, t]);

  const handleSaveCookie = async (site: FavoriteSource) => {
    const draft = (drafts[site] ?? "").trim();
    if (!draft) return;
    try {
      await saveMutation.mutateAsync({ site, cookie: draft });
      setDrafts((prev) => ({ ...prev, [site]: "" }));
      showToast(
        t("favorites.cookie_saved", { source: favoriteSourceMeta[site].label }),
      );
    } catch (error) {
      showToast(
        error instanceof Error ? error.message : t("favorites.cookie_save_failed"),
      );
    }
  };

  const handleLogout = async (site: FavoriteSource) => {
    try {
      await saveMutation.mutateAsync({ site, cookie: "" });
      showToast(
        t("favorites.logged_out", { source: favoriteSourceMeta[site].label }),
      );
    } catch (error) {
      showToast(
        error instanceof Error ? error.message : t("favorites.cookie_save_failed"),
      );
    }
  };

  const handleSync = async (source: FavoriteSource) => {
    if (syncingSource) return;
    setSyncingSource(source);
    try {
      // 点哪个站点的「立即同步」就只同步那个站点（后端按 source 过滤）。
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

  const handleAddPublic = async () => {
    const input = publicDraft.trim();
    if (!input) return;
    try {
      const account = await addPublicMutation.mutateAsync({ input });
      setPublicDraft("");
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

  const isZhihu = qrSource === "zhihu";
  const qrPrefix = isZhihu ? "plugins.zhihu_comments" : "plugins.bili_comments";
  const qrVerifyUrl =
    isZhihu && qrLogin
      ? buildZhihuVerifyUrl(qrLogin.qrcodeKey, qrRisk?.redirect)
      : null;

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
                {(statusData?.sources ?? []).length > 0 ? (
                  <>
                    {(statusData?.sources ?? []).map((status) => (
                      <SourceCard
                        key={status.source}
                        status={status}
                        active={open}
                        draft={drafts[status.source] ?? ""}
                        onDraftChange={(value) =>
                          setDrafts((prev) => ({ ...prev, [status.source]: value }))
                        }
                        onSaveCookie={() => void handleSaveCookie(status.source)}
                        onLogout={() => void handleLogout(status.source)}
                        onQrLogin={
                          status.supportsQrLogin &&
                          (status.source === "bilibili" || status.source === "zhihu")
                            ? () => void startQrLogin(status.source as "bilibili" | "zhihu")
                            : undefined
                        }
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
                      />
                    ))}
                    <div
                      className="space-y-1.5 rounded-xl border border-border/60 p-3"
                      data-testid="favorite-public-sources"
                    >
                      <div className="flex items-center gap-1.5 text-sm font-semibold">
                        <Link2 className="size-4 text-muted-foreground" />
                        {t("favorites.public_section_label")}
                      </div>
                      <div className="text-[11px] leading-relaxed text-muted-foreground">
                        {t("favorites.public_section_hint")}
                      </div>
                      {publicAccounts.length > 0 ? (
                        <div className="space-y-1">
                          {publicAccounts.map((account) => {
                            const displayName =
                              account.name?.trim() ||
                              account.label?.trim() ||
                              account.input;
                            const showAvatar =
                              Boolean(account.avatar) &&
                              publicAvatarFailed[account.id] !== account.avatar;
                            const refreshKey = `${account.source}:${account.id}`;
                            const refreshing = Boolean(
                              refreshingAccounts[refreshKey],
                            );
                            return (
                              <div
                                key={account.id}
                                className="flex items-center gap-2 rounded-lg border border-border/50 bg-muted/25 px-2.5 py-1.5"
                                data-testid={`public-account-${account.id}`}
                              >
                                <span
                                  className={cn(
                                    "shrink-0 rounded px-1.5 py-0.5 text-[10px] font-medium",
                                    favoriteSourceMeta[account.source].badgeClass,
                                  )}
                                >
                                  {favoriteSourceMeta[account.source].label}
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
                                      onError={() => {
                                        const failedURL = account.avatar;
                                        if (!failedURL) return;
                                        setPublicAvatarFailed((prev) => {
                                          const next: Record<string, string> = {
                                            ...prev,
                                          };
                                          next[account.id] = failedURL;
                                          return next;
                                        });
                                      }}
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
                                  onPress={() =>
                                    void handleRefreshAccount(
                                      account.source,
                                      account.id,
                                      displayName,
                                    )
                                  }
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
                                  isDisabled={deletePublicMutation.isPending}
                                  onPress={() => void handleDeletePublic(account)}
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
                          value={publicDraft}
                          onChange={(event) => setPublicDraft(event.target.value)}
                          onKeyDown={(event) => {
                            if (event.key === "Enter") {
                              event.preventDefault();
                              void handleAddPublic();
                            }
                          }}
                          className="h-8 flex-1 text-xs"
                          placeholder={t("favorites.public_input_placeholder")}
                        />
                        <Button
                          size="sm"
                          variant="secondary"
                          isDisabled={
                            addPublicMutation.isPending || !publicDraft.trim()
                          }
                          onPress={() => void handleAddPublic()}
                          className="h-8 shrink-0"
                        >
                          <Plus className="size-3.5" />
                          {t("favorites.public_add")}
                        </Button>
                      </div>
                    </div>
                  </>
                ) : !isLoading ? (
                  FAVORITE_SOURCE_ORDER.map((source) => (
                    <div
                      key={source}
                      className="rounded-xl border border-border/60 p-3 text-sm text-muted-foreground"
                    >
                      {favoriteSourceMeta[source].label}
                    </div>
                  ))
                ) : null}
              </div>
            </Modal.Dialog>
          </Modal.Container>
        </Modal.Backdrop>
      </Modal>

      <Modal>
        <Modal.Backdrop
          isOpen={qrSource !== null}
          onOpenChange={(next) => {
            if (!next) {
              setQrSource(null);
              setQrLogin(null);
              setQrPolling(false);
              setQrVerifyOpen(false);
              setQrResuming(false);
            }
          }}
        >
          <Modal.Container>
            <Modal.Dialog className={qrVerifyOpen ? "max-w-lg" : "max-w-md"}>
              <Modal.CloseTrigger />
              <div className="text-sm font-medium">{t(`${qrPrefix}.qr_title`)}</div>
              <div className="mt-1 text-xs leading-relaxed text-muted-foreground">
                {qrVerifyOpen
                  ? t("plugins.zhihu_comments.qr_verify_hint")
                  : t(`${qrPrefix}.qr_hint`)}
              </div>
              <div className="mt-4 flex flex-col items-center gap-3">
                {qrVerifyOpen && qrVerifyUrl ? (
                  <ZhihuVerifyPanel
                    src={qrVerifyUrl}
                    busy={qrResuming}
                    onVerified={() => void handleResumeZhihu()}
                    onContinue={() => void handleResumeZhihu()}
                  />
                ) : (
                  <>
                    {qrLogin ? (
                      <img
                        src={qrLogin.image}
                        alt={t(`${qrPrefix}.qr_title`)}
                        className="size-56 rounded-lg bg-white p-2"
                      />
                    ) : (
                      <div className="flex size-56 items-center justify-center rounded-lg bg-muted text-xs text-muted-foreground">
                        {t("video.bili_play_loading")}
                      </div>
                    )}
                    <div className="text-xs text-muted-foreground">
                      {qrState === "loading"
                        ? t("video.bili_play_loading")
                        : qrState === "scanned"
                          ? t(`${qrPrefix}.qr_scanned`)
                          : qrState === "expired"
                            ? t(`${qrPrefix}.qr_expired`)
                            : qrState === "risk_control"
                              ? t("plugins.zhihu_comments.qr_risk_control")
                              : qrState === "error"
                                ? qrRisk?.message || t(`${qrPrefix}.qr_failed`)
                                : t(`${qrPrefix}.qr_not_scanned`)}
                    </div>
                    {qrState === "risk_control" &&
                    isZhihu &&
                    qrVerifyUrl ? (
                      <Button
                        size="sm"
                        variant="primary"
                        onPress={() => setQrVerifyOpen(true)}
                      >
                        {t("plugins.zhihu_comments.open_verify")}
                      </Button>
                    ) : null}
                    <div className="text-center text-[11px] leading-relaxed text-muted-foreground">
                      {t(`${qrPrefix}.qr_mobile_hint`)}
                    </div>
                    {(qrState === "expired" ||
                      qrState === "error" ||
                      qrState === "risk_control") && qrSource && (
                      <Button
                        size="sm"
                        variant="secondary"
                        onPress={() => void startQrLogin(qrSource)}
                      >
                        {t(`${qrPrefix}.qr_refresh`)}
                      </Button>
                    )}
                  </>
                )}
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

function SourceCard({
  status,
  active,
  draft,
  onDraftChange,
  onSaveCookie,
  onLogout,
  onQrLogin,
  onSync,
  onRefreshAccount,
  isAccountRefreshing,
  isSaving,
  isSyncing,
  syncDisabled = false,
}: {
  status: FavoriteSourceStatus;
  active: boolean;
  draft: string;
  onDraftChange: (value: string) => void;
  onSaveCookie: () => void;
  onLogout: () => void;
  onQrLogin?: () => void;
  onSync: () => void;
  onRefreshAccount: (accountId: string, displayName: string) => void;
  isAccountRefreshing: (accountId: string) => boolean;
  isSaving: boolean;
  isSyncing: boolean;
  syncDisabled?: boolean;
}) {
  const { t } = useTranslation();
  const meta = favoriteSourceMeta[status.source];
  const placeholder =
    status.source === "x"
      ? "auth_token=...; ct0=..."
      : status.source === "bilibili"
        ? "SESSDATA=...; bili_jct=..."
        : "z_c0=...; d_c0=...";
  const placeholderText =
    status.configured && status.source !== "x"
      ? t("favorites.cookie_replace_placeholder")
      : placeholder;
  const [copiedKey, setCopiedKey] = useState<string | null>(null);
  const [avatarFailed, setAvatarFailed] = useState<Record<string, boolean>>({});

  const { data: credential, isLoading: accountsLoading } = useSiteCredential(
    status.source,
    active,
  );
  const deleteAccountMutation = useDeleteSiteCredentialAccount();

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
    let value = draft.trim();
    if (!value && status.configured) {
      const primary = accounts.find((account) => account.primary) ?? accounts[0];
      value = primary?.cookie ?? "";
      if (!value) {
        try {
          const cred = await getSiteCredential(status.source);
          value = cred.cookie ?? "";
        } catch {
          value = "";
        }
      }
    }
    await copyText(value, "draft");
  };

  const handleCopyAccount = async (account: SiteCookieAccount) => {
    await copyText(account.cookie, account.id);
    if (account.cookie) showToast(t("favorites.copy_account_success"));
  };

  const handleDeleteAccount = async (account: SiteCookieAccount) => {
    try {
      await deleteAccountMutation.mutateAsync({
        site: status.source,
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

  const statusLabel =
    status.cookieCount > 0
      ? t("favorites.status_cookie_accounts", { count: status.cookieCount })
      : status.publicCount > 0
        ? t("favorites.status_public_accounts", { count: status.publicCount })
        : t("favorites.status_unconfigured");

  return (
    <div
      className="rounded-xl border border-border/60 p-3"
      data-testid={`favorite-source-${status.source}`}
    >
      <div className="flex flex-wrap items-center gap-2">
        <span className={cn("size-2 rounded-full", meta.dotClass)} />
        <span className="text-sm font-semibold">{status.name}</span>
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

      {status.source === "x" && (
        <div className="mt-2 text-[11px] leading-relaxed text-muted-foreground">
          {t("favorites.x_cookie_hint")}
        </div>
      )}
      {status.source === "bilibili" && (
        <div className="mt-2 text-[11px] leading-relaxed text-muted-foreground">
          {t("favorites.bilibili_cookie_hint")}
        </div>
      )}
      {status.source === "zhihu" && (
        <div className="mt-2 text-[11px] leading-relaxed text-muted-foreground">
          {t("favorites.zhihu_cookie_hint")}
        </div>
      )}

      {(accountsLoading || accounts.length > 0) && (
        <div className="mt-2.5 space-y-1">
          <div className="flex items-center gap-1.5 text-[11px] font-medium text-muted-foreground">
            <span>{t("favorites.cookie_accounts_label")}</span>
            {!accountsLoading && (
              <span className="tabular-nums">· {accounts.length}</span>
            )}
          </div>
          {accountsLoading ? (
            <Skeleton className="h-8 w-full rounded-lg" />
          ) : (
            accounts.map((account) => {
              const displayName =
                account.name?.trim() ||
                account.label?.trim() ||
                t("favorites.cookie_account_unnamed", {
                  source: status.name,
                  tail: cookieTail(account.cookie),
                });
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

      <div className="mt-2 flex items-start gap-1.5">
        <TextArea
          aria-label={t("favorites.cookie_input_label", { source: status.name })}
          value={draft}
          onChange={(event) => onDraftChange(event.target.value)}
          rows={2}
          className="w-full flex-1 font-mono text-xs"
          placeholder={placeholderText}
        />
        <Button
          size="sm"
          variant="secondary"
          isIconOnly
          aria-label={t("actions.copy")}
          isDisabled={busy || (!draft.trim() && !status.configured)}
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

      <div className="mt-2 flex flex-wrap items-center gap-1.5">
        <Button
          size="sm"
          variant="primary"
          isDisabled={busy || !draft.trim()}
          onPress={onSaveCookie}
          className="h-8"
        >
          {t("favorites.save_cookie")}
        </Button>
        {onQrLogin && (
          <Button
            size="sm"
            variant="secondary"
            onPress={onQrLogin}
            className="h-8"
          >
            <QrCode className="size-3.5" />
            {t("favorites.qr_login")}
          </Button>
        )}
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

      </div>
  );
}
