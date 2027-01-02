import { useTranslation } from "react-i18next";
import { AlertDialog, Button } from "@heroui/react";
import { describePluginPermission, type PluginGrants } from "./grants";

/**
 * 待确认的启用请求：插件 + 当前对照（声明 vs 已授权）。
 */
export interface PendingConsent {
  pluginId: string;
  name: string;
  grants: PluginGrants;
}

interface PluginConsentDialogProps {
  pending: PendingConsent | null;
  /** 确认请求处理中（保存授权 / 启用中），确认按钮置灰。 */
  busy: boolean;
  onConfirm: () => void;
  onClose: () => void;
}

/**
 * 启用前权限确认弹窗（首次启用 / 更新新增声明权限时弹出）。
 *
 * 插件页与「远程访问」设置页共用这一份：展示插件申请的能力词、代抓主机与替换设施，
 * 用户点头后由调用方 `savePluginGrants` → 启用；弹窗本身不写授权、不调启停。
 */
export function PluginConsentDialog({
  pending,
  busy,
  onConfirm,
  onClose,
}: PluginConsentDialogProps) {
  const { t, i18n } = useTranslation();

  const describe = (word: string) =>
    describePluginPermission(word, pending?.grants.descriptions[word], langOf(i18n.language), t);

  return (
    <AlertDialog>
      <Button className="hidden" aria-hidden />
      <AlertDialog.Backdrop
        isOpen={pending !== null}
        onOpenChange={(open) => {
          if (!open) onClose();
        }}
      >
        <AlertDialog.Container>
          <AlertDialog.Dialog className="max-w-lg">
            <AlertDialog.Header>
              <AlertDialog.Heading>{t("plugins.consent_title")}</AlertDialog.Heading>
            </AlertDialog.Header>
            <AlertDialog.Body>
              {pending && (
                <div className="space-y-3 text-sm text-muted-foreground">
                  <p>{t("plugins.consent_name", { name: pending.name })}</p>
                  {pending.grants.capabilityEntries.length > 0 && (
                    <div>
                      <div className="mb-1.5 text-xs font-medium text-foreground">
                        {t("plugins.install_permissions")}
                      </div>
                      <ul className="space-y-1">
                        {pending.grants.capabilityEntries.map((entry) => (
                          <li
                            key={entry.value}
                            className="flex items-baseline justify-between gap-2"
                          >
                            <span className="text-foreground">
                              {entry.unknown
                                ? t("plugin_grants.unknown")
                                : describe(entry.value)}
                            </span>
                            <code className="text-[11px] text-muted-foreground">
                              {entry.value}
                            </code>
                          </li>
                        ))}
                      </ul>
                    </div>
                  )}
                  {pending.grants.hostEntries.length > 0 && (
                    <div>
                      <div className="mb-1.5 text-xs font-medium text-foreground">
                        {t("plugins.install_hosts")}
                      </div>
                      <ul className="space-y-1">
                        {pending.grants.hostEntries.map((entry) => (
                          <li
                            key={entry.value}
                            className="flex items-baseline justify-between gap-2"
                          >
                            <span className="text-foreground">
                              {entry.value === "*"
                                ? t("plugin_grants.wildcard_host")
                                : entry.value}
                            </span>
                            <code className="text-[11px] text-muted-foreground">
                              {entry.value}
                            </code>
                          </li>
                        ))}
                      </ul>
                    </div>
                  )}
                  {(pending.grants.replaceEntries ?? []).length > 0 && (
                    <div>
                      <div className="mb-1.5 text-xs font-medium text-foreground">
                        {t("plugin_grants.replaces")}
                      </div>
                      <ul className="space-y-1">
                        {(pending.grants.replaceEntries ?? []).map((entry) => (
                          <li
                            key={entry.value}
                            className="flex items-baseline justify-between gap-2"
                          >
                            <span className="text-foreground">
                              {entry.unknown
                                ? t("plugin_grants.unknown")
                                : t(`plugin_grants.replace_${entry.value}`)}
                            </span>
                            <code className="text-[11px] text-muted-foreground">
                              {entry.value}
                            </code>
                          </li>
                        ))}
                      </ul>
                    </div>
                  )}
                  <p className="text-xs leading-relaxed">{t("plugins.consent_body")}</p>
                </div>
              )}
            </AlertDialog.Body>
            <AlertDialog.Footer>
              <Button size="sm" variant="ghost" onPress={onClose}>
                {t("plugins.consent_cancel")}
              </Button>
              <Button
                size="sm"
                variant="primary"
                isDisabled={busy}
                onPress={onConfirm}
              >
                {t("plugins.consent_confirm")}
              </Button>
            </AlertDialog.Footer>
          </AlertDialog.Dialog>
        </AlertDialog.Container>
      </AlertDialog.Backdrop>
    </AlertDialog>
  );
}

function langOf(language: string | undefined): string {
  return language?.startsWith("en") ? "en" : "zh";
}
