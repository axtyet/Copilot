import { useId } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { cn } from "@/lib/utils";
import type { PluginCredentialAccount } from "./api";
import { credentialAccountMeta } from "./credential-display";
import { CredentialAccountRadioList } from "./CredentialAccountRadioList";

/**
 * 凭证字段（契约 v2 §3.2 credential 类型）。
 *
 * settings.schema 里的 `credential` 字段不落插件 settings，而是按站点存进宿主的站点凭证库
 * （同一站点被多个插件复用）。设置项结构：设置项名称 → 说明 → 已保存账号单选列表 → 粘贴新凭证输入框。
 * 输入框永远不显示已保存凭证明文；粘贴新值并保存会加入凭证库并切换为这个插件使用的账号。
 */
export interface CredentialFieldProps {
  label: string;
  value: string;
  onChange: (value: string) => void;
  placeholder?: string;
  help?: string;
  disabled?: boolean;
  invalid?: boolean;
  /** 多行（Cookie 等长文本）；默认单行密码框 */
  multiline?: boolean;
  /** textarea 行数（multiline 时生效，缺省 3） */
  rows?: number;
  /** 该站点凭证库里已保存的账号（来自宿主凭证库） */
  accounts?: PluginCredentialAccount[];
  /** 当前插件在该站点选择的账号 id；缺省用站点默认账号 */
  selectedAccountId?: string;
  /** 选择/切换该插件使用的账号（立即保存，不需要点表单保存） */
  onSelectAccount?: (accountId: string) => void;
  /** 正在切换账号 */
  selectingAccount?: boolean;
  /** 凭证权限/接口错误提示（如插件未获 credentials 授权） */
  credentialError?: string;
  /** 提供后显示「清除此凭证」入口（任何 credential 字段都能清，不只 Cookie 动作） */
  onClear?: () => void;
  /** 正在清除凭证 */
  clearing?: boolean;
  /** 只显示已保存账号与选择（同页已有 password/secret 字段负责输入，不重复放粘贴框）。 */
  accountsOnly?: boolean;
}

export function CredentialField({
  label,
  value,
  onChange,
  placeholder,
  help,
  disabled = false,
  invalid = false,
  multiline = false,
  rows = 3,
  accounts = [],
  selectedAccountId,
  onSelectAccount,
  selectingAccount = false,
  credentialError,
  onClear,
  clearing = false,
  accountsOnly = false,
}: CredentialFieldProps) {
  const { t } = useTranslation();
  const fieldId = useId();
  const fieldClass = cn(
    "w-full rounded-field border border-border bg-surface px-3 py-2 text-sm text-foreground outline-none transition-colors duration-200 focus:border-accent disabled:opacity-60",
    invalid && "border-destructive",
  );
  // 后端用 __none__ 表示插件明确退出该站点登录（不回退默认账号）；此时单选列表不高亮任何账号。
  const selectedId =
    selectedAccountId === "__none__"
      ? ""
      : selectedAccountId && accounts.some((account) => account.id === selectedAccountId)
        ? selectedAccountId
        : accounts.find((account) => account.primary)?.id ?? "";

  return (
    <div className="space-y-3">
      <div>
        <div className="flex items-start justify-between gap-2">
          <label htmlFor={fieldId} className="block text-sm font-medium text-foreground">
            {label}
            {invalid && (
              <span className="ml-0.5 text-destructive" aria-hidden="true">
                *
              </span>
            )}
          </label>
          {onClear && !accountsOnly && (
            <Button
              size="sm"
              variant="ghost"
              isDisabled={disabled || clearing}
              onPress={onClear}
              className="-my-1 h-7 shrink-0 px-2 text-[11px] text-muted-foreground"
            >
              {t("plugins.credential_clear")}
            </Button>
          )}
        </div>
        {help && (
          <p className="mt-1 text-xs leading-relaxed text-muted-foreground">{help}</p>
        )}
      </div>

      {credentialError && (
        <div
          role="alert"
          className="rounded-lg border border-destructive/30 bg-destructive/10 px-3 py-2 text-xs leading-relaxed text-destructive"
        >
          {credentialError}
        </div>
      )}

      {accounts.length > 0 && (
        <div>
          <div className="mb-1.5 text-[11px] text-muted-foreground">
            {t("plugins.credential_saved_accounts")}
          </div>
          <CredentialAccountRadioList
            accounts={accounts}
            value={selectedId}
            onChange={(accountId) => {
              if (accountId !== selectedId) onSelectAccount?.(accountId);
            }}
            ariaLabel={t("plugins.credential_saved_accounts")}
            isDisabled={disabled || selectingAccount || !onSelectAccount}
            unnamedLabel={t("plugins.credential_unnamed_account")}
            defaultBadgeLabel={t("credentials.default_badge")}
            renderMeta={(account, displayName) =>
              credentialAccountMeta(account, displayName, t)
            }
          />
        </div>
      )}

      {!accountsOnly && (
      <div>
        {multiline ? (
          <textarea
            id={fieldId}
            value={value}
            onChange={(event) => onChange(event.target.value)}
            placeholder={placeholder}
            disabled={disabled}
            rows={rows}
            autoComplete="off"
            aria-invalid={invalid || undefined}
            className={cn(fieldClass, "resize-y")}
          />
        ) : (
          <input
            id={fieldId}
            type="password"
            value={value}
            onChange={(event) => onChange(event.target.value)}
            placeholder={placeholder}
            disabled={disabled}
            autoComplete="off"
            aria-invalid={invalid || undefined}
            className={fieldClass}
          />
        )}
        <p className="mt-1.5 text-[11px] leading-relaxed text-muted-foreground">
          {t("plugins.credential_paste_hint")}
        </p>
      </div>
      )}
      {accountsOnly && accounts.length === 0 && !credentialError && (
        <p className="text-[11px] leading-relaxed text-muted-foreground">
          {t("plugins.credential_accounts_only_empty")}
        </p>
      )}
    </div>
  );
}