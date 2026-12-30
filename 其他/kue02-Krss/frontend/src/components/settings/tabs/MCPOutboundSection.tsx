import { useCallback, useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button, Tabs } from "@heroui/react";
import { ChevronRight, Copy, Server, TriangleAlert } from "lucide-react";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { SectionCard } from "@/components/settings/settings-primitives";
import { cn } from "@/lib/utils";
import {
  createMCPOutboundToken,
  getMCPOutbound,
  revokeMCPOutboundToken,
  updateMCPOutbound,
} from "@/api";
import { buildMCPClientConfigExample, mcpErrorMessage } from "@/lib/mcp";
import type { MCPOutboundStatus } from "@/types/mcp";
import { copyToClipboard } from "@/stores/toast-store";
import { MCPJsonView } from "./MCPJsonView";

/**
 * 设置 → 关于与数据里的出向段：「Krss 作为 MCP 服务器」。
 *
 * 三层信息，全部平铺在 SectionCard 里（不再套多层边框/卡片）：
 *   1. 状态与开关：端点 / 协议 / 暴露计数 + 启用、允许写操作；
 *   2. 接入与令牌：对外访问地址 + 长期 Token（未生成 / 明文 / 旧哈希 + 生成、复制、重新生成、撤销）；
 *   3. 客户端配置：复制即用的 HTTP / SSE 示例。
 * 卡片默认收起为一行摘要，展开后控件保持原行为；收起再展开不丢草稿与状态。
 */
export function MCPOutboundSection() {
  const { t } = useTranslation();

  const [status, setStatus] = useState<MCPOutboundStatus | null>(null);
  const [isLoading, setIsLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [isSaving, setIsSaving] = useState(false);
  const [isGenerating, setIsGenerating] = useState(false);
  const [isRevoking, setIsRevoking] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);
  const [confirmRevoke, setConfirmRevoke] = useState(false);
  /** 客户端配置示例的写法：HTTP 与 SSE 两种都给，可复制 */
  const [exampleTransport, setExampleTransport] = useState<"http" | "sse">(
    "http",
  );
  /** 对外访问地址的本地草稿（文本框要显式保存，不跟开关一样即时落） */
  const [baseUrlDraft, setBaseUrlDraft] = useState<string | null>(null);
  /** 摘要行默认收起；展开后才渲染完整表单（状态都在组件层，收起再展开不丢草稿/Token/开关/错误） */
  const [expanded, setExpanded] = useState(false);

  const load = useCallback(async () => {
    setIsLoading(true);
    setLoadError(null);
    try {
      setStatus(await getMCPOutbound());
    } catch (err) {
      // 只存原文；空串表示没有可显示的原文，渲染时退回「加载失败」
      setLoadError(mcpErrorMessage(err));
    } finally {
      setIsLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const clientConfig = useMemo(() => {
    // 对外地址优先用用户填的 baseUrl；没填才回落到浏览器当前 origin
    // （生产单机部署时两者一致；开发时前后端不同源，必须填）。
    const origin =
      status?.baseUrl?.trim() ||
      (typeof window === "undefined" ? undefined : window.location.origin);
    // 复制即用 —— 有真 Token 直接填进去
    return buildMCPClientConfigExample(origin, exampleTransport, status?.token);
  }, [exampleTransport, status?.baseUrl, status?.token]);

  const saveConfig = useCallback(
    async (
      changes: Partial<
        Pick<MCPOutboundStatus, "enabled" | "writeEnabled" | "baseUrl">
      >,
    ): Promise<boolean> => {
      if (!status) return false;
      const previous = status;
      const next = { ...status, ...changes };
      // 开关是即时型（本项目设置页的惯例）：先落本地让开关跟手，失败再退回来并报错
      setStatus(next);
      setIsSaving(true);
      setActionError(null);
      try {
        setStatus(
          await updateMCPOutbound({
            enabled: next.enabled,
            writeEnabled: next.writeEnabled,
            baseUrl: next.baseUrl ?? "",
          }),
        );
        return true;
      } catch (err) {
        setStatus(previous);
        setActionError(
          err instanceof Error ? err.message : t("data_control.mcp_save_failed"),
        );
        return false;
      } finally {
        setIsSaving(false);
      }
    },
    [status, t],
  );

  const handleGenerateToken = useCallback(async () => {
    setIsGenerating(true);
    setActionError(null);
    try {
      // 明文存库 —— 返回的状态里直接带明文，常驻显示
      setStatus(await createMCPOutboundToken());
    } catch (err) {
      setActionError(
        err instanceof Error
          ? err.message
          : t("data_control.mcp_token_generate_failed"),
      );
    } finally {
      setIsGenerating(false);
    }
  }, [t]);

  const handleRevokeToken = useCallback(async () => {
    setIsRevoking(true);
    setActionError(null);
    try {
      await revokeMCPOutboundToken();
      setConfirmRevoke(false);
      await load();
    } catch (err) {
      setActionError(
        err instanceof Error
          ? err.message
          : t("data_control.mcp_token_revoke_failed"),
      );
    } finally {
      setIsRevoking(false);
    }
  }, [load, t]);

  /** 生成时间 raw UTC → 本地化显示；坏值回落原文 */
  const createdAtLabel = useMemo(() => {
    const raw = status?.tokenCreatedAt;
    if (!raw) return "—";
    const time = new Date(raw).getTime();
    if (Number.isNaN(time)) return raw;
    return new Date(time).toLocaleString();
  }, [status?.tokenCreatedAt]);

  /** 摘要行：加载中 / 加载失败 / 已开启·X 个工具 / Y 个资源（错误态仍可点开看原文） */
  const summary = useMemo(() => {
    if (isLoading) return t("data_control.mcp_loading");
    if (loadError !== null) return t("data_control.mcp_outbound_summary_error");
    if (status) {
      return t(
        status.enabled
          ? "data_control.mcp_outbound_summary_enabled"
          : "data_control.mcp_outbound_summary_disabled",
        { tools: status.toolCount, resources: status.resourceCount },
      );
    }
    return "";
  }, [isLoading, loadError, status, t]);

  const summaryDotClass = isLoading
    ? "bg-muted-foreground/50 animate-pulse"
    : loadError !== null
      ? "bg-destructive"
      : status?.enabled
        ? "bg-emerald-500"
        : "bg-muted-foreground/40";

  const baseUrlValue = baseUrlDraft ?? status?.baseUrl ?? "";

  return (
    <SectionCard
      icon={<Server className="size-4" strokeWidth={1.75} />}
      title={t("data_control.mcp_outbound_title")}
      description={t("data_control.mcp_outbound_hint")}
    >
      {/* 折叠摘要：与卡片一体，不另套边框 */}
      <button
        type="button"
        aria-expanded={expanded}
        aria-controls="mcp-outbound-body"
        onClick={() => setExpanded((v) => !v)}
        className={cn(
          "flex w-full items-center justify-between gap-3 rounded-lg px-2 py-2.5 text-left transition-colors duration-200",
          "hover:bg-item-hover focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/30",
        )}
      >
        <span className="flex min-w-0 items-center gap-2.5">
          <span
            className={cn("size-1.5 shrink-0 rounded-full", summaryDotClass)}
            aria-hidden="true"
          />
          <span className="min-w-0 truncate text-sm text-foreground/80">
            {summary}
          </span>
        </span>
        <span className="flex shrink-0 items-center gap-0.5 text-xs text-muted-foreground">
          {expanded ? t("actions.collapse") : t("actions.expand")}
          <ChevronRight
            className={cn(
              "size-3.5 shrink-0 transition-transform duration-200",
              expanded && "rotate-90",
            )}
            aria-hidden="true"
          />
        </span>
      </button>

      {expanded && (
        <div
          id="mcp-outbound-body"
          className="space-y-5 border-t border-border/50 px-2 pb-3 pt-4"
        >
          {isLoading && (
            <div role="status" className="space-y-3">
              <span className="text-xs text-muted-foreground">
                {t("data_control.mcp_loading")}
              </span>
              <div className="grid grid-cols-1 gap-x-4 gap-y-3 sm:grid-cols-3">
                {[0, 1, 2].map((index) => (
                  <div key={index} className="space-y-1.5">
                    <div className="h-3 w-14 animate-pulse rounded bg-secondary" />
                    <div className="h-4 w-24 max-w-full animate-pulse rounded bg-secondary" />
                  </div>
                ))}
              </div>
              <div className="h-9 w-full animate-pulse rounded-lg bg-secondary" />
            </div>
          )}

          {loadError !== null && (
            <div
              role="alert"
              className="flex flex-col gap-2.5 rounded-lg bg-destructive/10 px-3 py-2.5 text-xs text-destructive sm:flex-row sm:items-center sm:justify-between"
            >
              <span className="min-w-0 break-all">
                {loadError || t("data_control.mcp_load_failed")}
              </span>
              <Button
                size="sm"
                variant="outline"
                className="h-9 shrink-0 self-start px-3.5 sm:self-auto"
                onPress={() => void load()}
              >
                {t("actions.retry")}
              </Button>
            </div>
          )}

          {status && (
            <>
              {/* 1. 状态与开关 */}
              <section className="space-y-3">
                <h3 className="text-xs font-medium text-muted-foreground">
                  {t("data_control.mcp_group_service")}
                </h3>

                <dl className="grid grid-cols-1 gap-x-4 gap-y-3 sm:grid-cols-3">
                  <div className="min-w-0">
                    <dt className="text-[11px] leading-4 text-muted-foreground">
                      {t("data_control.mcp_endpoint")}
                    </dt>
                    <dd className="mt-0.5 break-all font-mono text-xs text-foreground">
                      {status.endpoint}
                    </dd>
                  </div>
                  <div className="min-w-0">
                    <dt className="text-[11px] leading-4 text-muted-foreground">
                      {t("data_control.mcp_protocol")}
                    </dt>
                    <dd className="mt-0.5 break-all font-mono text-xs text-foreground">
                      {status.protocolVersion}
                    </dd>
                  </div>
                  <div className="min-w-0">
                    <dt className="text-[11px] leading-4 text-muted-foreground">
                      {t("data_control.mcp_exposed")}
                    </dt>
                    <dd className="mt-0.5 text-xs text-foreground">
                      {t("data_control.mcp_exposed_count", {
                        tools: status.toolCount,
                        resources: status.resourceCount,
                      })}
                    </dd>
                  </div>
                </dl>

                <div className="divide-y divide-border/40">
                  <div className="flex items-center justify-between gap-4 py-2.5 first:pt-0">
                    <div className="min-w-0">
                      <div className="text-sm font-medium text-foreground">
                        {t("data_control.mcp_enable")}
                      </div>
                      <div className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                        {t("data_control.mcp_enable_hint")}
                      </div>
                    </div>
                    <HeroSwitch
                      aria-label={t("data_control.mcp_enable")}
                      isSelected={status.enabled}
                      isDisabled={isSaving}
                      onChange={(checked: boolean) =>
                        void saveConfig({ enabled: checked })
                      }
                    />
                  </div>

                  <div className="flex items-center justify-between gap-4 py-2.5 last:pb-0">
                    <div className="min-w-0">
                      <div className="text-sm font-medium text-foreground">
                        {t("data_control.mcp_allow_write")}
                      </div>
                      <div className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                        {t("data_control.mcp_allow_write_hint")}
                      </div>
                    </div>
                    <HeroSwitch
                      aria-label={t("data_control.mcp_allow_write")}
                      isSelected={status.writeEnabled}
                      isDisabled={isSaving || !status.enabled}
                      onChange={(checked: boolean) =>
                        void saveConfig({ writeEnabled: checked })
                      }
                    />
                  </div>
                </div>
              </section>

              {/* 2. 接入地址与 Token */}
              <section className="space-y-4 border-t border-border/40 pt-4">
                <h3 className="text-xs font-medium text-muted-foreground">
                  {t("data_control.mcp_group_access")}
                </h3>

                <div className="space-y-2">
                  <label
                    htmlFor="mcp-outbound-base-url"
                    className="text-sm font-medium text-foreground"
                  >
                    {t("data_control.mcp_base_url")}
                  </label>
                  <p className="text-xs leading-relaxed text-muted-foreground">
                    {t("data_control.mcp_base_url_hint")}
                  </p>
                  <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
                    <input
                      id="mcp-outbound-base-url"
                      type="url"
                      aria-label={t("data_control.mcp_base_url")}
                      value={baseUrlValue}
                      onChange={(event) => setBaseUrlDraft(event.target.value)}
                      placeholder="http://192.0.2.1:8082"
                      className={cn(
                        // flex-1 只在桌面横排生效；移动端竖排时 flex-1 会把输入框高度压成内容高度
                        "h-9 w-full min-w-0 sm:flex-1 rounded-field border border-border bg-background px-3 font-mono text-xs text-foreground",
                        "placeholder:text-muted-foreground/60",
                        "focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/30",
                      )}
                    />
                    <Button
                      size="sm"
                      className="h-9 w-full shrink-0 px-4 sm:w-auto"
                      isDisabled={isSaving || baseUrlValue === (status.baseUrl ?? "")}
                      onPress={() =>
                        void (async () => {
                          const saved = await saveConfig({
                            baseUrl: baseUrlValue.trim(),
                          });
                          if (saved) setBaseUrlDraft(null);
                        })()
                      }
                    >
                      {t("actions.save")}
                    </Button>
                  </div>
                </div>

                <div className="space-y-2.5">
                  <h4 className="text-sm font-medium text-foreground">
                    {t("data_control.mcp_token_title")}
                  </h4>

                  {!status.tokenSet && (
                    <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
                      <p className="min-w-0 text-xs leading-relaxed text-muted-foreground">
                        {t("data_control.mcp_token_not_set")}
                      </p>
                      <Button
                        size="sm"
                        className="h-9 w-full shrink-0 px-4 sm:w-auto"
                        isDisabled={isGenerating}
                        onPress={() => void handleGenerateToken()}
                      >
                        {isGenerating
                          ? t("data_control.mcp_token_generating")
                          : t("data_control.mcp_token_generate")}
                      </Button>
                    </div>
                  )}

                  {/* 明文常驻：显示 + 复制 + 重新生成 + 撤销 */}
                  {status.tokenSet && status.token && (
                    <div className="space-y-3">
                      <div className="flex min-w-0 items-center gap-2 rounded-lg border border-border/70 bg-background py-1 pl-3 pr-1.5">
                        <code className="min-w-0 flex-1 break-all py-1 font-mono text-xs leading-relaxed text-foreground">
                          {status.token}
                        </code>
                        <Button
                          size="sm"
                          variant="outline"
                          className="h-8 shrink-0 px-2.5"
                          onPress={() =>
                            void copyToClipboard(
                              status.token ?? "",
                              t("data_control.mcp_token_copied"),
                              t("actions.copy_failed"),
                            )
                          }
                        >
                          <Copy className="size-3.5" aria-hidden="true" />
                          {t("data_control.mcp_token_copy")}
                        </Button>
                      </div>

                      <dl className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1.5 text-xs">
                        <dt className="text-muted-foreground">
                          {t("data_control.mcp_token_prefix")}
                        </dt>
                        <dd className="min-w-0 break-all font-mono text-foreground">
                          {status.tokenPrefix ?? "—"}
                        </dd>
                        <dt className="text-muted-foreground">
                          {t("data_control.mcp_token_created_at")}
                        </dt>
                        <dd className="min-w-0 break-all text-foreground">
                          {createdAtLabel}
                        </dd>
                      </dl>

                      <div className="flex flex-wrap items-center gap-2">
                        <Button
                          size="sm"
                          variant="outline"
                          className="h-9 px-3.5"
                          isDisabled={isGenerating}
                          onPress={() => void handleGenerateToken()}
                        >
                          {t("data_control.mcp_token_regenerate")}
                        </Button>
                        <Button
                          size="sm"
                          variant="danger"
                          className="h-9 px-3.5"
                          isDisabled={isRevoking}
                          onPress={() => setConfirmRevoke(true)}
                        >
                          {t("data_control.mcp_token_revoke")}
                        </Button>
                      </div>
                    </div>
                  )}

                  {/* 存量哈希：明文不可回显，点一次重新生成即可 */}
                  {status.tokenSet && !status.token && (
                    <div className="space-y-3">
                      <div
                        role="status"
                        className="flex items-start gap-2 rounded-lg bg-amber-500/10 px-3 py-2.5 text-xs leading-relaxed text-amber-800 dark:text-amber-300"
                      >
                        <TriangleAlert
                          className="mt-0.5 size-3.5 shrink-0"
                          aria-hidden="true"
                        />
                        <span className="min-w-0 break-words">
                          {t("data_control.mcp_token_legacy_hint")}
                        </span>
                      </div>
                      <div className="flex flex-wrap items-center gap-2">
                        <Button
                          size="sm"
                          variant="outline"
                          className="h-9 px-3.5"
                          isDisabled={isGenerating}
                          onPress={() => void handleGenerateToken()}
                        >
                          {t("data_control.mcp_token_regenerate")}
                        </Button>
                        <Button
                          size="sm"
                          variant="danger"
                          className="h-9 px-3.5"
                          isDisabled={isRevoking}
                          onPress={() => setConfirmRevoke(true)}
                        >
                          {t("data_control.mcp_token_revoke")}
                        </Button>
                      </div>
                    </div>
                  )}
                </div>
              </section>

              {actionError && (
                <div
                  role="alert"
                  className="flex items-start gap-2 break-all rounded-lg bg-destructive/10 px-3 py-2.5 text-xs text-destructive"
                >
                  <TriangleAlert
                    className="mt-0.5 size-3.5 shrink-0"
                    aria-hidden="true"
                  />
                  <span className="min-w-0">{actionError}</span>
                </div>
              )}

              {/* 3. 客户端配置示例 */}
              <section className="space-y-2.5 border-t border-border/40 pt-4">
                <h3 className="text-xs font-medium text-muted-foreground">
                  {t("data_control.mcp_group_client")}
                </h3>
                <div className="flex flex-col gap-2.5 sm:flex-row sm:items-start sm:justify-between">
                  <div className="min-w-0">
                    <div className="text-sm font-medium text-foreground">
                      {t("data_control.mcp_client_config")}
                    </div>
                    <p className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                      {t("data_control.mcp_client_config_hint")}
                    </p>
                  </div>
                  <Button
                    size="sm"
                    variant="secondary"
                    className="h-9 w-full shrink-0 px-3.5 sm:w-auto"
                    onPress={() =>
                      void copyToClipboard(
                        clientConfig,
                        t("data_control.mcp_client_config_copied"),
                        t("actions.copy_failed"),
                      )
                    }
                  >
                    <Copy className="size-3.5" aria-hidden="true" />
                    {t("data_control.mcp_client_config_copy")}
                  </Button>
                </div>

                <Tabs.Root
                  selectedKey={exampleTransport}
                  onSelectionChange={(key) =>
                    setExampleTransport(key as "http" | "sse")
                  }
                >
                  <Tabs.ListContainer className="w-full">
                    <Tabs.List className="w-full">
                      <Tabs.Tab
                        id="http"
                        className="h-9 flex-1 text-xs data-[selected=true]:bg-card data-[selected=true]:font-medium data-[selected=true]:text-foreground data-[selected=true]:shadow-sm"
                      >
                        {t("data_control.mcp_client_config_http")}
                      </Tabs.Tab>
                      <Tabs.Tab
                        id="sse"
                        className="h-9 flex-1 text-xs data-[selected=true]:bg-card data-[selected=true]:font-medium data-[selected=true]:text-foreground data-[selected=true]:shadow-sm"
                      >
                        {t("data_control.mcp_client_config_sse")}
                      </Tabs.Tab>
                    </Tabs.List>
                  </Tabs.ListContainer>
                  <Tabs.Panel id="http" className="pt-2.5">
                    <MCPJsonView code={clientConfig} maxHeight="220px" />
                  </Tabs.Panel>
                  <Tabs.Panel id="sse" className="pt-2.5">
                    <MCPJsonView code={clientConfig} maxHeight="220px" />
                  </Tabs.Panel>
                </Tabs.Root>
              </section>
            </>
          )}
        </div>
      )}

      {/* 撤销 token 需要确认（会让现有 agent 立刻失效） */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={confirmRevoke}
          onOpenChange={(open) => !open && setConfirmRevoke(false)}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("data_control.mcp_token_revoke_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm text-muted-foreground">
                  {t("data_control.mcp_token_revoke_confirm_body")}
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setConfirmRevoke(false)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  isDisabled={isRevoking}
                  onPress={() => void handleRevokeToken()}
                >
                  {t("data_control.mcp_token_revoke")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </SectionCard>
  );
}
