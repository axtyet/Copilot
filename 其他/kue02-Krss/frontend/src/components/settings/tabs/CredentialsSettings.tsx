import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button, Input } from "@heroui/react";
import { KeyRound, Plus } from "lucide-react";
import {
  deleteCredentialAccount,
  getCredentialLibrary,
  setCredentialAccountPrimary,
  updateCredentialAccountFields,
} from "@/api";
import type {
  CredentialLibraryAccount,
  CredentialLibraryView,
} from "@/api";
import { showToast } from "@/stores/toast-store";
import { cn } from "@/lib/utils";
import {
  credentialAccountMeta,
  credentialAccountName,
  credentialFieldLabel,
  credentialSiteName,
} from "@/plugins/credential-display";
import { CredentialAccountAvatar } from "@/plugins/CredentialAccountAvatar";

const SITE_MARKS: Record<string, string> = {
  bilibili: "B",
  zhihu: "知",
  x: "𝕏",
};

function siteMark(site: string): string {
  if (SITE_MARKS[site]) return SITE_MARKS[site];
  return Array.from(site.trim()).slice(0, 1).join("").toUpperCase() || "?";
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

/**
 * 设置 → 凭证库：按站点一对多展示已保存的登录账号。
 *
 * 收藏来源登录、评论插件扫码/粘贴、插件调用凭证都读写这同一份站点凭证库；这里只做管理与状态展示，
 * 不展示任何凭证明文。切默认账号会同步共享 cookie，删除默认账号自动顺延同站点下一个。
 */
export function CredentialsSettings() {
  const { t } = useTranslation();
  const [view, setView] = useState<CredentialLibraryView | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [busyKey, setBusyKey] = useState<string | null>(null);
  const [pendingDelete, setPendingDelete] = useState<{
    site: string;
    account: CredentialLibraryAccount;
  } | null>(null);
  const [pendingClear, setPendingClear] = useState<{
    site: string;
    account: CredentialLibraryAccount;
    field: string;
  } | null>(null);
  const [editingField, setEditingField] = useState<{
    site: string;
    account: CredentialLibraryAccount;
    field: string;
  } | null>(null);
  const [editValue, setEditValue] = useState("");
  const [savingField, setSavingField] = useState(false);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const data = await getCredentialLibrary();
      setView(data);
      setError("");
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const handleSetPrimary = useCallback(
    async (site: string, account: CredentialLibraryAccount) => {
      const key = `${site}:${account.id}`;
      setBusyKey(key);
      try {
        await setCredentialAccountPrimary(site, account.id);
        showToast(t("credentials.set_default_success"));
        await load();
      } catch (err) {
        showToast(t("credentials.action_failed", { reason: errorMessage(err) }));
      } finally {
        setBusyKey(null);
      }
    },
    [load, t],
  );

  const replaceField = useCallback(async () => {
    if (!editingField) return;
    const value = editValue.trim();
    if (!value) {
      showToast(t("credentials.action_failed", { reason: t("credentials.replace_placeholder", { field: credentialFieldLabel(editingField.field, t) }) }));
      return;
    }
    setSavingField(true);
    try {
      const next = await updateCredentialAccountFields(
        editingField.site,
        editingField.account.id,
        { [editingField.field]: value },
      );
      setView(next);
      setEditingField(null);
      setEditValue("");
      showToast(t("credentials.replace_success"));
    } catch (err) {
      showToast(t("credentials.action_failed", { reason: errorMessage(err) }));
    } finally {
      setSavingField(false);
    }
  }, [editValue, editingField, t]);

  const confirmClearField = useCallback(async () => {
    if (!pendingClear) return;
    const target = pendingClear;
    setPendingClear(null);
    setSavingField(true);
    try {
      const next = await updateCredentialAccountFields(
        target.site,
        target.account.id,
        { [target.field]: "" },
      );
      setView(next);
      showToast(t("credentials.clear_field_success"));
    } catch (err) {
      showToast(t("credentials.action_failed", { reason: errorMessage(err) }));
    } finally {
      setSavingField(false);
    }
  }, [pendingClear, t]);

  const confirmDelete = useCallback(async () => {
    if (!pendingDelete) return;
    const { site, account } = pendingDelete;
    const key = `${site}:${account.id}`;
    setPendingDelete(null);
    setBusyKey(key);
    try {
      await deleteCredentialAccount(site, account.id);
      showToast(t("credentials.delete_success"));
      await load();
    } catch (err) {
      showToast(t("credentials.action_failed", { reason: errorMessage(err) }));
    } finally {
      setBusyKey(null);
    }
  }, [load, pendingDelete, t]);

  const sites = view?.sites ?? [];

  return (
    <div className="mx-auto w-full max-w-[760px]">
      <div className="mb-5">
        <h2 className="text-[15px] font-semibold tracking-[-0.01em] text-foreground">
          {t("credentials.page_title")}
        </h2>
        <p className="mt-1 max-w-[62ch] text-xs leading-relaxed text-muted-foreground">
          {t("credentials.page_desc")}
        </p>
      </div>

      {loading && !view && (
        <div className="space-y-3" aria-busy="true">
          {[0, 1, 2].map((index) => (
            <div
              key={index}
              className="h-[92px] animate-pulse rounded-2xl border border-border/60 bg-card/30"
            />
          ))}
        </div>
      )}

      {!loading && error && (
        <div
          role="alert"
          className="flex flex-wrap items-center gap-3 rounded-2xl border border-destructive/30 bg-destructive/10 px-4 py-3 text-xs text-destructive"
        >
          <span className="min-w-0 flex-1">
            {t("credentials.load_failed", { reason: error })}
          </span>
          <Button size="sm" variant="secondary" onPress={() => void load()}>
            {t("credentials.retry")}
          </Button>
        </div>
      )}

      {!error && (view !== null || !loading) && (
        <div className="space-y-5">
          {sites.map((site) => {
            const siteName = credentialSiteName(site.site, t);
            return (
              <section key={site.site} className="space-y-2">
                <div className="flex items-center gap-2.5 px-1">
                  <span
                    aria-hidden="true"
                    className="flex size-7 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-xs font-semibold text-primary"
                  >
                    {siteMark(site.site)}
                  </span>
                  <h3 className="text-sm font-semibold text-foreground">{siteName}</h3>
                  <span className="text-[11px] tabular-nums text-muted-foreground">
                    {t("credentials.count", { count: site.accounts.length })}
                  </span>
                </div>
                <div className="overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm">
                  {site.accounts.length === 0 ? (
                    <div className="flex items-start gap-2.5 px-4 py-4 text-xs leading-relaxed text-muted-foreground">
                      <KeyRound className="mt-0.5 size-3.5 shrink-0 opacity-60" aria-hidden="true" />
                      <span>{t("credentials.empty")}</span>
                    </div>
                  ) : (
                    site.accounts.map((account, index) => {
                      const displayName = credentialAccountName(
                        account,
                        t("credentials.unnamed_account"),
                      );
                      const meta =
                        credentialAccountMeta(account, displayName, t) ||
                        t("credentials.no_remark");
                      const busy = busyKey === `${site.site}:${account.id}`;
                      return (
                        <div
                          key={account.id}
                          className={cn(
                            "flex min-h-[64px] items-start gap-3 px-4 py-3",
                            index > 0 && "border-t border-border/50",
                          )}
                        >
                          <CredentialAccountAvatar
                            account={account}
                            displayName={displayName}
                            className="mt-0.5 size-8"
                          />
                          <div className="min-w-0 flex-1">
                            <div className="flex items-center gap-1.5 text-[13px] font-medium text-foreground">
                              <span className="truncate">{displayName}</span>
                              {account.primary && (
                                <span className="inline-flex h-[18px] shrink-0 items-center rounded-md bg-primary px-1.5 text-[10px] font-medium text-primary-foreground">
                                  {t("credentials.default_badge")}
                                </span>
                              )}
                            </div>
                            <div className="mt-0.5 truncate text-[11.5px] text-muted-foreground">
                              {meta}
                            </div>
                            {Object.entries(account.fields ?? {}).length > 0 && (
                              <div className="mt-2 flex flex-wrap items-center gap-1.5">
                                {Object.entries(account.fields ?? {}).map(([field, masked]) => {
                                  const fieldLabel = credentialFieldLabel(field, t);
                                  return (
                                    <span
                                      key={field}
                                      data-testid={`credential-field-${field}`}
                                      className="inline-flex items-center gap-1 rounded-lg border border-border/60 bg-background/50 py-0.5 pl-2 pr-0.5 text-[11px] text-muted-foreground"
                                    >
                                      <span className="font-medium text-foreground/80">{fieldLabel}</span>
                                      <span className="tracking-[0.08em] text-muted-foreground/70">{masked}</span>
                                      <Button
                                        size="sm"
                                        variant="ghost"
                                        isDisabled={busyKey !== null || savingField}
                                        onPress={() => {
                                          setEditingField({ site: site.site, account, field });
                                          setEditValue("");
                                        }}
                                        className="h-5 min-w-0 rounded-md px-1.5 text-[10.5px] text-muted-foreground"
                                      >
                                        {t("credentials.replace")}
                                      </Button>
                                      <Button
                                        size="sm"
                                        variant="ghost"
                                        isDisabled={busyKey !== null || savingField}
                                        onPress={() =>
                                          setPendingClear({ site: site.site, account, field })
                                        }
                                        className="h-5 min-w-0 rounded-md px-1.5 text-[10.5px] text-destructive data-[hovered=true]:bg-destructive/10"
                                      >
                                        {t("credentials.clear_field")}
                                      </Button>
                                    </span>
                                  );
                                })}
                              </div>
                            )}
                          </div>
                          <div className="flex shrink-0 items-center gap-1">
                            {!account.primary && (
                              <Button
                                size="sm"
                                variant="ghost"
                                isDisabled={busyKey !== null}
                                onPress={() =>
                                  void handleSetPrimary(site.site, account)
                                }
                                className="h-7 px-2 text-xs text-muted-foreground"
                              >
                                {t("credentials.set_default")}
                              </Button>
                            )}
                            <Button
                              size="sm"
                              variant="ghost"
                              isDisabled={busyKey !== null}
                              onPress={() =>
                                setPendingDelete({ site: site.site, account })
                              }
                              className="h-7 px-2 text-xs text-destructive data-[hovered=true]:bg-destructive/10"
                            >
                              {busy
                                ? t("credentials.deleting")
                                : t("credentials.delete")}
                            </Button>
                          </div>
                        </div>
                      );
                    })
                  )}
                </div>
              </section>
            );
          })}
          {sites.length === 0 && !loading && (
            <div className="flex items-center justify-center gap-2 rounded-2xl border border-dashed border-border/70 px-4 py-8 text-xs text-muted-foreground">
              <Plus className="size-3.5" aria-hidden="true" />
              {t("credentials.empty")}
            </div>
          )}
          <p className="text-[11.5px] leading-relaxed text-muted-foreground/80">
            {t("credentials.footer_note")}
          </p>
        </div>
      )}

      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={editingField !== null}
          onOpenChange={(open) => {
            if (!open && !savingField) {
              setEditingField(null);
              setEditValue("");
            }
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-md">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("credentials.replace_title", {
                    site: editingField ? credentialSiteName(editingField.site, t) : "",
                    field: editingField ? credentialFieldLabel(editingField.field, t) : "",
                  })}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <p className="text-sm leading-relaxed text-muted-foreground">
                  {t("credentials.replace_body", {
                    field: editingField ? credentialFieldLabel(editingField.field, t) : "",
                    site: editingField ? credentialSiteName(editingField.site, t) : "",
                  })}
                </p>
                <Input
                  type="password"
                  autoComplete="off"
                  value={editValue}
                  onChange={(event) => setEditValue(event.target.value)}
                  aria-label={
                    editingField
                      ? t("credentials.replace_placeholder", {
                          field: credentialFieldLabel(editingField.field, t),
                        })
                      : ""
                  }
                  placeholder={
                    editingField
                      ? t("credentials.replace_placeholder", {
                          field: credentialFieldLabel(editingField.field, t),
                        })
                      : ""
                  }
                  className="mt-3 w-full"
                />
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  isDisabled={savingField}
                  onPress={() => {
                    setEditingField(null);
                    setEditValue("");
                  }}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  isDisabled={!editValue.trim() || savingField}
                  onPress={() => void replaceField()}
                >
                  {t("credentials.replace_save")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>

      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={pendingClear !== null}
          onOpenChange={(open) => {
            if (!open) setPendingClear(null);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-md">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("credentials.clear_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <p className="text-sm leading-relaxed text-muted-foreground">
                  {pendingClear
                    ? t("credentials.clear_confirm_body", {
                        site: credentialSiteName(pendingClear.site, t),
                        name: credentialAccountName(
                          pendingClear.account,
                          t("credentials.unnamed_account"),
                        ),
                        field: credentialFieldLabel(pendingClear.field, t),
                      })
                    : ""}
                </p>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setPendingClear(null)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  onPress={() => void confirmClearField()}
                >
                  {t("credentials.clear_confirm")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>

      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={pendingDelete !== null}
          onOpenChange={(open) => {
            if (!open) setPendingDelete(null);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-md">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("credentials.delete_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm leading-relaxed text-muted-foreground">
                  {t("credentials.delete_confirm_body", {
                    name: pendingDelete
                      ? credentialAccountName(
                          pendingDelete.account,
                          t("credentials.unnamed_account"),
                        )
                      : "",
                    site: pendingDelete
                      ? credentialSiteName(pendingDelete.site, t)
                      : "",
                  })}
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setPendingDelete(null)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  onPress={() => void confirmDelete()}
                >
                  {t("credentials.delete_confirm")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </div>
  );
}