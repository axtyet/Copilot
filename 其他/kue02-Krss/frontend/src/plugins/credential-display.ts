import type { TFunction } from "i18next";
import type { PluginCredentialAccount } from "./api";

/** 凭证库站点显示名（bilibili / zhihu / x 走 i18n，其余站点原样显示）。 */
export function credentialSiteName(site: string, t: TFunction): string {
  const label = t(`credentials.site_${site}`, { defaultValue: "" });
  return label || site;
}

/** 凭证字段显示名：cookie / apiKey 走 i18n，其它自定义字段名原样显示。 */
export function credentialFieldLabel(field: string, t: TFunction): string {
  if (field === "cookie") return t("credentials.field_cookie");
  if (/^api[_-]?key$/i.test(field)) return t("credentials.field_api_key");
  return field;
}

/** 账号显示名：平台昵称 > 用户备注 > 兜底文案。 */
export function credentialAccountName(
  account: PluginCredentialAccount,
  fallback: string,
): string {
  return account.name?.trim() || account.label?.trim() || fallback;
}

/** 账号头像占位字：名字前两个字符（中文取前两字，英文转大写）。 */
export function credentialAccountInitials(name: string): string {
  const trimmed = name.trim();
  if (!trimmed) return "?";
  const chars = Array.from(trimmed);
  // 中文等非 ASCII 名字取首字（「主号」→「主」），英文取前两位缩写
  if (chars.every((ch) => (ch.codePointAt(0) ?? 0) <= 0x7f)) return chars.slice(0, 2).join("").toUpperCase();
  return chars.slice(0, 1).join("");
}

/** 账号副标题：备注（与昵称不同时）+ 来源（如来自某个评论插件）。 */
export function credentialAccountMeta(
  account: PluginCredentialAccount,
  displayName: string,
  t: TFunction,
): string {
  const parts: string[] = [];
  if (account.label?.trim() && account.label.trim() !== displayName) {
    parts.push(account.label.trim());
  }
  if (account.source?.startsWith("plugin:")) {
    parts.push(
      t("plugins.credential_source_plugin", {
        id: account.source.slice("plugin:".length),
      }),
    );
  }
  return parts.join(" · ");
}