/**
 * 结构化错误码（契约 v2 §4.1，与 SDK `sdk/plugin` 的常量对齐）。
 *
 * 插件动作返回的 `errorCode` 顶层字段：
 *   - `not_configured`：必要配置没填完，引导去插件设置；
 *   - `auth_expired`：授权 / 凭证过期，引导去重新授权；
 *   - `rate_limited`：被限流，提示稍后重试（不带跳转入口）；
 *   - `upstream_error`：上游出错，提示可重试（不带跳转入口）。
 *
 * 认不出的 code 一律按「旧插件」处理：宿主忽略，保持原 message 展示，不弹引导条。
 */
export const PLUGIN_ERROR_CODES = [
  "not_configured",
  "auth_expired",
  "rate_limited",
  "upstream_error",
] as const;

export type PluginErrorCode = (typeof PLUGIN_ERROR_CODES)[number];

/** 把未知 / 非字符串 / 空串的 code 归一为 `undefined`；已知码原样返回。 */
export function normalizePluginErrorCode(value: unknown): PluginErrorCode | undefined {
  if (typeof value !== "string" || value === "") return undefined;
  return (PLUGIN_ERROR_CODES as readonly string[]).includes(value)
    ? (value as PluginErrorCode)
    : undefined;
}
