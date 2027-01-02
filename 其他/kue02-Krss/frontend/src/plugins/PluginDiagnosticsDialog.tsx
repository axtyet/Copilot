import { useCallback, useEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Button, Chip, Modal } from "@heroui/react";
import { Copy, Download, RefreshCw } from "lucide-react";
import { fetchPluginDiagnostics } from "./api";
import type { PluginDiagnostics, PluginMeta } from "./types";
import { PluginDependenciesList } from "./PluginDependencies";
import {
  describeDiagnosticIssue,
  normalizeDiagnosticIssues,
} from "./diagnostic-issues";
import { cn } from "@/lib/utils";

function formatBytes(bytes?: number): string {
  if (!bytes || bytes <= 0) return "0 B";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
}

function OverviewRow({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="flex min-w-0 items-start gap-2 text-xs leading-5">
      <dt className="w-[88px] shrink-0 text-muted-foreground">{label}</dt>
      <dd className="min-w-0 flex-1 break-words tabular-nums text-foreground">{children}</dd>
    </div>
  );
}

function SectionTitle({ children, aside }: { children: ReactNode; aside?: React.ReactNode }) {
  return (
    <div className="flex items-center justify-between gap-2">
      <h4 className="text-xs font-medium text-muted-foreground">{children}</h4>
      {aside}
    </div>
  );
}

/** 来源分级本地化：旧口径 thirdparty 归一为 community；未知值原样返回。 */
function tierLabel(tier: string | undefined, t: (key: string) => string): string {
  const normalized = tier?.trim().toLowerCase();
  if (!normalized) return "";
  switch (normalized === "thirdparty" ? "community" : normalized) {
    case "official":
      return t("plugins.tier_official");
    case "community":
      return t("plugins.tier_community");
    case "local":
      return t("plugins.tier_local");
    case "imported":
      return t("plugins.tier_imported");
    case "builtin":
      return t("plugins.builtin");
    default:
      return tier?.trim() ?? "";
  }
}

/**
 * 插件诊断弹窗：打开时实时拉 GET /api/plugins/:id/diagnostics。
 * 概览 / 权限与站点 / 依赖 / 日志尾部四区发丝线分隔，无嵌套卡片；底部复制与下载 JSON。
 */
export function PluginDiagnosticsDialog({
  plugin,
  onClose,
}: {
  plugin: PluginMeta | null;
  onClose: () => void;
}) {
  const { t } = useTranslation();
  const [data, setData] = useState<PluginDiagnostics | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);
  const [copyError, setCopyError] = useState<string | null>(null);
  const copiedTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  // 请求序号：快速切换/关闭插件时，晚到的旧响应不得覆盖当前弹窗（标题 B、内容 A）。
  const requestSeq = useRef(0);

  const pluginId = plugin?.id ?? "";

  const load = useCallback(async (id: string) => {
    if (!id) return;
    const seq = ++requestSeq.current;
    setLoading(true);
    setError(null);
    setCopyError(null);
    try {
      const diag = await fetchPluginDiagnostics(id);
      if (seq !== requestSeq.current) return;
      setData(diag);
    } catch (err) {
      if (seq !== requestSeq.current) return;
      setData(null);
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      if (seq === requestSeq.current) setLoading(false);
    }
  }, []);

  useEffect(() => {
    // 失效掉上一个插件的在途请求（关闭弹窗时也要失效）。
    requestSeq.current += 1;
    setData(null);
    setError(null);
    setCopied(false);
    setCopyError(null);
    setLoading(false);
    if (!pluginId) return;
    void load(pluginId);
  }, [pluginId, load]);

  useEffect(
    () => () => {
      if (copiedTimer.current) clearTimeout(copiedTimer.current);
    },
    [],
  );

  const handleCopy = async () => {
    if (!data) return;
    setCopyError(null);
    try {
      await navigator.clipboard.writeText(JSON.stringify(data, null, 2));
      setCopied(true);
      if (copiedTimer.current) clearTimeout(copiedTimer.current);
      copiedTimer.current = setTimeout(() => setCopied(false), 2000);
    } catch {
      setCopyError(t("plugins.diag_copy_failed"));
    }
  };

  const handleDownload = () => {
    if (!data) return;
    const blob = new Blob([JSON.stringify(data, null, 2)], { type: "application/json" });
    const href = URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = href;
    link.download = `krss-plugin-${data.plugin.id}-diagnostics.json`;
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    setTimeout(() => URL.revokeObjectURL(href), 0);
  };

  const statusKey = (() => {
    if (!data) return "";
    if (!data.plugin.enabled) return "disabled";
    if (data.plugin.builtin) return "running";
    if (data.runtime.crashed) return "crashed";
    if (data.runtime.running) return "running";
    return "stopped";
  })();
  const statusLabel: Record<string, string> = {
    disabled: t("plugins.diag_status_disabled"),
    crashed: t("plugins.diag_status_crashed"),
    running: t("plugins.diag_status_running"),
    stopped: t("plugins.diag_status_stopped"),
  };
  const statusDanger = statusKey === "crashed";

  const permTotal = data ? data.permissions.declared.length + data.permissions.unknown.length : 0;
  const issues = normalizeDiagnosticIssues(data?.issues);

  return (
    <Modal>
      <Button className="hidden" aria-hidden />
      <Modal.Backdrop
        isOpen={plugin !== null}
        onOpenChange={(open) => {
          if (!open) onClose();
        }}
      >
        <Modal.Container>
          <Modal.Dialog className="max-w-2xl">
            <Modal.Header>
              <Modal.Heading>
                {t("plugins.diag_title", { name: plugin?.name ?? "" })}
              </Modal.Heading>
              {plugin && (
                <div className="flex flex-wrap items-center gap-2 text-xs text-muted-foreground">
                  {plugin.version && (
                    <span className="tabular-nums">v{plugin.version}</span>
                  )}
                  <span>
                    {plugin.builtin
                      ? t("plugins.diag_transport_builtin")
                      : t("plugins.diag_transport_external")}
                  </span>
                  {data && (
                    <Chip
                      size="sm"
                      variant="tertiary"
                      className={cn(
                        "border",
                        statusDanger
                          ? "border-destructive/40 text-destructive"
                          : "border-border text-muted-foreground",
                      )}
                    >
                      {statusLabel[statusKey]}
                    </Chip>
                  )}
                </div>
              )}
            </Modal.Header>
            <Modal.Body>
              {loading ? (
                <div className="space-y-2.5" data-testid="plugin-diagnostics-loading">
                  {[0, 1, 2, 3].map((i) => (
                    <div
                      key={i}
                      className="h-5 animate-pulse rounded-md bg-secondary/60"
                      style={{ width: `${90 - i * 12}%` }}
                    />
                  ))}
                </div>
              ) : error ? (
                <div className="space-y-2.5 py-2">
                  <p role="alert" className="text-xs text-destructive">
                    {t("plugins.diag_load_failed")}: {error}
                  </p>
                  <Button
                    size="sm"
                    variant="outline"
                    onPress={() => void load(pluginId)}
                  >
                    <RefreshCw className="size-3.5" aria-hidden />
                    {t("plugins.diag_retry")}
                  </Button>
                </div>
              ) : data ? (
                <div className="space-y-3.5" data-testid="plugin-diagnostics-content">
                  <section className="space-y-2">
                    <SectionTitle>{t("plugins.diag_overview")}</SectionTitle>
                    <dl className="space-y-1">
                      <OverviewRow label={t("plugins.diag_host_version")}>
                        {data.hostVersion || "—"}
                      </OverviewRow>
                      <OverviewRow label={t("plugins.diag_plugin_version")}>
                        {data.plugin.version ? `v${data.plugin.version}` : "—"}
                      </OverviewRow>
                      {data.plugin.sdkVersion && (
                        <OverviewRow label={t("plugins.diag_plugin_sdk_version")}>
                          {data.plugin.sdkVersion}
                        </OverviewRow>
                      )}
                      <OverviewRow label={t("plugins.diag_sdk_version")}>
                        {data.sdkVersion || "—"}
                      </OverviewRow>
                      <OverviewRow label={t("plugins.diag_source")}>
                        {data.plugin.builtin
                          ? t("plugins.diag_transport_builtin")
                          : [
                              tierLabel(data.plugin.tier, t),
                              data.plugin.source &&
                              data.plugin.source !== data.plugin.tier
                                ? data.plugin.source
                                : "",
                              data.plugin.repo,
                            ]
                              .filter(Boolean)
                              .join(" · ") || "—"}
                      </OverviewRow>
                      <OverviewRow label={t("plugins.diag_runtime_status")}>
                        {statusLabel[statusKey]}
                        {data.runtime.pid ? ` · PID ${data.runtime.pid}` : ""}
                      </OverviewRow>
                      {data.runtime.lastError && (
                        <OverviewRow label={t("plugins.diag_last_error")}>
                          <span className="text-destructive">{data.runtime.lastError}</span>
                        </OverviewRow>
                      )}
                      <OverviewRow label={t("plugins.diag_lifecycle_version")}>
                        {data.lifecycleVersion || "—"}
                      </OverviewRow>
                      <OverviewRow label={t("plugins.diag_install_size")}>
                        {data.plugin.builtin
                          ? t("plugins.diag_bundled")
                          : formatBytes(data.storage.installSizeBytes)}
                      </OverviewRow>
                      <OverviewRow label={t("plugins.diag_data_size")}>
                        {formatBytes(data.storage.dataDirBytes)}
                      </OverviewRow>
                    </dl>
                  </section>

                  <section className="space-y-2 border-t border-border/50 pt-3">
                    <SectionTitle
                      aside={
                        issues.length > 0 ? (
                          <span className="text-[11px] tabular-nums text-muted-foreground">
                            {t("plugins.diag_issues_summary", { count: issues.length })}
                          </span>
                        ) : undefined
                      }
                    >
                      {t("plugins.diag_issues")}
                    </SectionTitle>
                    {issues.length === 0 ? (
                      <p className="text-xs text-muted-foreground">
                        {t("plugins.diag_issues_empty")}
                      </p>
                    ) : (
                      <ul className="divide-y divide-border/50" data-testid="plugin-diagnostic-issues">
                        {issues.map((issue, index) => {
                          const resolved = describeDiagnosticIssue(issue, t);
                          return (
                            <li
                              key={`${issue.code}-${issue.subject ?? index}`}
                              className="space-y-0.5 py-1.5 first:pt-0 last:pb-0"
                            >
                              <div className="flex flex-wrap items-baseline gap-x-2">
                                <span className="text-xs text-foreground">{resolved.message}</span>
                                <span className="text-[11px] text-muted-foreground">
                                  {t(resolved.severityKey)}
                                </span>
                              </div>
                              {resolved.detail && (
                                <p className="text-[11px] text-muted-foreground">{resolved.detail}</p>
                              )}
                            </li>
                          );
                        })}
                      </ul>
                    )}
                  </section>

                  <section className="space-y-2 border-t border-border/50 pt-3">
                    <SectionTitle
                      aside={
                        <span className="text-[11px] tabular-nums text-muted-foreground">
                          {t("plugins.diag_permissions_summary", {
                            granted: data.permissions.granted.length,
                            declared: data.permissions.declared.length,
                          })}
                        </span>
                      }
                    >
                      {t("plugins.diag_permissions")}
                    </SectionTitle>
                    {permTotal === 0 && data.permissions.declared.length === 0 ? (
                      <p className="text-xs text-muted-foreground">
                        {t("plugins.diag_perm_none")}
                      </p>
                    ) : (
                      <div className="flex flex-wrap gap-1">
                        {data.permissions.declared.map((cap) => (
                          <span
                            key={cap}
                            className={cn(
                              "rounded-md border px-1.5 py-0.5 text-[11px] leading-4",
                              data.permissions.granted.includes(cap)
                                ? "border-border/60 bg-secondary/60 text-foreground"
                                : "border-destructive/40 text-destructive",
                            )}
                          >
                            {cap}
                          </span>
                        ))}
                        {data.permissions.unknown.map((cap) => (
                          <span
                            key={`unknown-${cap}`}
                            className="rounded-md border border-destructive/40 px-1.5 py-0.5 text-[11px] leading-4 text-destructive"
                          >
                            {cap} · {t("plugins.diag_perm_unknown")}
                          </span>
                        ))}
                      </div>
                    )}
                    {(data.replaces.declared.length > 0 || data.replaces.unknown.length > 0) && (
                      <div className="flex flex-wrap items-center gap-1">
                        <span className="text-[11px] text-muted-foreground">
                          {t("plugins.diag_replaces")}
                        </span>
                        {data.replaces.declared.map((rp) => (
                          <span
                            key={`replace-${rp}`}
                            className={cn(
                              "rounded-md border px-1.5 py-0.5 text-[11px] leading-4",
                              data.replaces.granted.includes(rp)
                                ? "border-border/60 bg-secondary/60 text-foreground"
                                : "border-destructive/40 text-destructive",
                            )}
                          >
                            {rp}
                          </span>
                        ))}
                        {data.replaces.unknown.map((rp) => (
                          <span
                            key={`replace-unknown-${rp}`}
                            className="rounded-md border border-destructive/40 px-1.5 py-0.5 text-[11px] leading-4 text-destructive"
                          >
                            {rp} · {t("plugins.diag_perm_unknown")}
                          </span>
                        ))}
                      </div>
                    )}
                    {(data.permissions.hostsDeclared.length > 0 ||
                      data.permissions.hostsGranted.length > 0) && (
                      <div className="flex flex-wrap items-center gap-1">
                        <span className="text-[11px] text-muted-foreground">
                          {t("plugins.diag_hosts_summary", {
                            granted: data.permissions.hostsGranted.length,
                            declared: data.permissions.hostsDeclared.length,
                          })}
                        </span>
                        {data.permissions.hostsDeclared.map((host) => (
                          <span
                            key={host}
                            className={cn(
                              "rounded-md border px-1.5 py-0.5 text-[11px] leading-4",
                              data.permissions.hostsGranted.includes(host)
                                ? "border-border/60 bg-secondary/60 text-foreground"
                                : "border-destructive/40 text-destructive",
                            )}
                          >
                            {host}
                          </span>
                        ))}
                      </div>
                    )}
                  </section>

                  <section className="space-y-2 border-t border-border/50 pt-3">
                    <SectionTitle>{t("plugins.diag_dependencies")}</SectionTitle>
                    <PluginDependenciesList dependencies={data.dependencies} />
                  </section>

                  <section className="space-y-2 border-t border-border/50 pt-3">
                    <SectionTitle
                      aside={
                        data.logTruncated ? (
                          <span className="text-[11px] text-muted-foreground">
                            {t("plugins.diag_logs_truncated")}
                          </span>
                        ) : undefined
                      }
                    >
                      {t("plugins.diag_logs")}
                    </SectionTitle>
                    {data.logTail ? (
                      <pre className="max-h-48 overflow-auto whitespace-pre-wrap break-all rounded-lg border border-border/50 bg-secondary/30 px-2.5 py-2 font-mono text-[11px] leading-4 text-foreground">
                        {data.logTail}
                      </pre>
                    ) : (
                      <p className="text-xs text-muted-foreground">
                        {t("plugins.diag_logs_empty")}
                      </p>
                    )}
                  </section>
                </div>
              ) : null}
            </Modal.Body>
            <Modal.Footer className="flex flex-wrap items-center justify-between gap-2">
              <div className="min-w-0 space-y-0.5">
                <p className="text-[11px] text-muted-foreground">
                  {t("plugins.diag_footer_hint")}
                </p>
                {copyError && (
                  <p role="alert" className="text-[11px] text-destructive">
                    {copyError}
                  </p>
                )}
              </div>
              <div className="flex items-center gap-2">
                <Button
                  size="sm"
                  variant="outline"
                  isDisabled={!data}
                  onPress={handleDownload}
                >
                  <Download className="size-3.5" aria-hidden />
                  {t("plugins.diag_download")}
                </Button>
                <Button
                  size="sm"
                  variant="primary"
                  isDisabled={!data}
                  onPress={() => void handleCopy()}
                >
                  <Copy className="size-3.5" aria-hidden />
                  {copied ? t("plugins.diag_copied") : t("plugins.diag_copy")}
                </Button>
              </div>
            </Modal.Footer>
            <Modal.CloseTrigger />
          </Modal.Dialog>
        </Modal.Container>
      </Modal.Backdrop>
    </Modal>
  );
}