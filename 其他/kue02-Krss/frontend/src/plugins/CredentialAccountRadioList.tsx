import { Radio, RadioGroup } from "@heroui/react";
import type { PluginCredentialAccount } from "./api";
import { credentialAccountName } from "./credential-display";
import { CredentialAccountAvatar } from "./CredentialAccountAvatar";

/**
 * 凭证账号单选列表：插件设置字段与插件调用凭证的选账号弹层共用同一套 HeroUI RadioGroup。
 */
export function CredentialAccountRadioList({
  accounts,
  value,
  onChange,
  ariaLabel,
  isDisabled = false,
  unnamedLabel,
  defaultBadgeLabel,
  renderMeta,
}: {
  accounts: PluginCredentialAccount[];
  value: string;
  onChange: (accountId: string) => void;
  ariaLabel: string;
  isDisabled?: boolean;
  unnamedLabel: string;
  defaultBadgeLabel: string;
  renderMeta: (account: PluginCredentialAccount, displayName: string) => string;
}) {
  return (
    <RadioGroup
      value={value}
      onChange={onChange}
      isDisabled={isDisabled}
      aria-label={ariaLabel}
      className="w-full gap-0 overflow-hidden rounded-xl border border-border bg-card"
    >
      {accounts.map((account) => {
        const displayName = credentialAccountName(account, unnamedLabel);
        const meta = renderMeta(account, displayName);
        return (
          <Radio
            key={account.id}
            value={account.id}
            className="group mt-0! w-full border-b border-border/60 last:border-b-0"
          >
            <Radio.Content className="flex min-h-[52px] w-full items-center gap-2.5 px-3 py-2 text-left transition-colors data-[hovered=true]:bg-item-hover data-[selected=true]:bg-accent/5">
              <Radio.Control className="size-4 shrink-0 rounded-full border border-border bg-surface shadow-none group-data-[selected=true]:border-accent group-data-[selected=true]:bg-accent">
                <Radio.Indicator />
              </Radio.Control>
              <CredentialAccountAvatar
                account={account}
                displayName={displayName}
                className="size-7"
              />
              <span className="min-w-0 flex-1">
                <span className="flex items-center gap-1.5 text-[13px] font-medium text-foreground">
                  <span className="truncate">{displayName}</span>
                  {account.primary && (
                    <span className="inline-flex h-[18px] shrink-0 items-center rounded-md bg-primary px-1.5 text-[10px] font-medium text-primary-foreground">
                      {defaultBadgeLabel}
                    </span>
                  )}
                </span>
                {meta && (
                  <span className="mt-0.5 block truncate text-[11px] text-muted-foreground">
                    {meta}
                  </span>
                )}
              </span>
            </Radio.Content>
          </Radio>
        );
      })}
    </RadioGroup>
  );
}
