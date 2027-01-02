import type { PluginDiagnosticIssue } from "./types";

/**
 * 诊断 issues 的归一化与文案映射（纯函数，不碰 React / i18n 实例）。
 *
 * 后端按固定 code 下发；前端把 code+params 映射成本地文案。认不出的 code 回退成
 * 「未识别的问题码 + params 摘要」，绝不抛错、不把原始结构摊给用户。
 */

/** 固定问题码 → i18n 文案键（params 占位名与后端约定一致）。 */
const CODE_MESSAGE_KEYS: Record<string, string> = {
  "area.unsupported": "plugins.diag_code_area_unsupported",
  "area.not_unified": "plugins.diag_code_area_not_unified",
  "area.dropped": "plugins.diag_code_area_dropped",
  "permission.missing": "plugins.diag_code_permission_missing",
  "permission.unknown": "plugins.diag_code_permission_unknown",
  "permission.host_missing": "plugins.diag_code_permission_host_missing",
  "permission.network_without_hosts": "plugins.diag_code_permission_network_without_hosts",
  "permission.cli_child_unmanaged": "plugins.diag_code_cli_child_unmanaged",
  "replaces.unknown": "plugins.diag_code_replaces_unknown",
  "compatibility.sdk_newer": "plugins.diag_code_sdk_newer",
  "compatibility.host_older": "plugins.diag_code_host_older",
  "dependency.missing": "plugins.diag_code_dependency_missing",
  "dependency.disabled": "plugins.diag_code_dependency_disabled",
  "capability.mismatch": "plugins.diag_code_capability_mismatch",
  "icon.missing": "plugins.diag_code_icon_missing",
};

/** scope → i18n 文案键（次级分类，辅助展示）。 */
const SCOPE_KEYS: Record<string, string> = {
  area: "plugins.diag_scope_area",
  permission: "plugins.diag_scope_permission",
  replaces: "plugins.diag_scope_replaces",
  compatibility: "plugins.diag_scope_compatibility",
  dependency: "plugins.diag_scope_dependency",
  capability: "plugins.diag_scope_capability",
  icon: "plugins.diag_scope_icon",
};

const SEVERITY_KEYS: Record<string, string> = {
  error: "plugins.diag_severity_error",
  warning: "plugins.diag_severity_warning",
  info: "plugins.diag_severity_info",
};

export type DiagnosticsTranslate = (
  key: string,
  params?: Record<string, string>,
) => string;

/** 容错归一：旧后端 / 异常载荷缺省为空数组；非对象条目剔除。 */
export function normalizeDiagnosticIssues(
  raw: unknown,
): PluginDiagnosticIssue[] {
  if (!Array.isArray(raw)) return [];
  const issues: PluginDiagnosticIssue[] = [];
  for (const item of raw) {
    if (!item || typeof item !== "object") continue;
    const record = item as Record<string, unknown>;
    if (typeof record.code !== "string" || record.code === "") continue;
    issues.push({
      scope: typeof record.scope === "string" ? record.scope : "",
      subject: typeof record.subject === "string" ? record.subject : undefined,
      code: record.code,
      severity:
        typeof record.severity === "string" ? record.severity : "info",
      params:
        record.params && typeof record.params === "object"
          ? Object.fromEntries(
              Object.entries(record.params as Record<string, unknown>).map(
                ([k, v]) => [k, String(v)],
              ),
            )
          : undefined,
    });
  }
  return issues;
}

export interface ResolvedDiagnosticIssue {
  message: string;
  /** 次级信息：scope 标签 / subject / 未知 code 的 params 摘要 */
  detail?: string;
  severity: string;
  severityKey: string;
}

/** code + params → 本地化文案；未知 code 回退展示 code 与 params 摘要。 */
export function describeDiagnosticIssue(
  issue: PluginDiagnosticIssue,
  t: DiagnosticsTranslate,
): ResolvedDiagnosticIssue {
  const params = issue.params ?? {};
  const messageKey = CODE_MESSAGE_KEYS[issue.code];
  const scopeKey = SCOPE_KEYS[issue.scope];
  const severityKey = SEVERITY_KEYS[issue.severity] ?? SEVERITY_KEYS.info!;

  if (messageKey) {
    const detail = [scopeKey ? t(scopeKey) : undefined, issue.subject]
      .filter(Boolean)
      .join(" · ");
    return {
      message: t(messageKey, params),
      detail: detail || undefined,
      severity: issue.severity,
      severityKey,
    };
  }

  // 未知 code：不崩，也不摊插件内部结构；只给 code 与 params 键值摘要。
  const paramSummary = Object.entries(params)
    .map(([k, v]) => `${k}=${v}`)
    .join(", ");
  const fallback = [issue.subject, paramSummary].filter(Boolean).join(" · ");
  return {
    message: t("plugins.diag_code_unknown", { code: issue.code }),
    detail: fallback || undefined,
    severity: issue.severity,
    severityKey,
  };
}
