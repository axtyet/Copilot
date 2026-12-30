import type { PluginMeta } from "./types";

/**
 * 插件是否可访问站点凭证库。
 *
 * 与后端 `requireCredentialAccess` 同口径：内置插件随宿主分发视为已获全部能力，
 * 外部插件必须声明 `credentials` 权限。判断前顺带裁掉权限词两侧空白，兼容旧后端未
 * normalize 的返回，避免与后端 `DeclaresPermission` 的 trim 口径不一致。
 */
export function pluginHasCredentialAccess(
  plugin: Pick<PluginMeta, "builtin" | "permissions">,
): boolean {
  if (plugin.builtin) return true;
  return (plugin.permissions ?? []).some((permission) => permission.trim() === "credentials");
}