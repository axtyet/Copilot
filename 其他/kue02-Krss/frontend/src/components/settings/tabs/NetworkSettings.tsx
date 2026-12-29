import { useState, useEffect, useMemo, useRef } from "react";
import { useTranslation } from "react-i18next";
import { useSettingsDirty } from "@/stores/settings-dirty-store";
import {
  getNetworkSettings,
  updateNetworkSettings,
  testNetworkProxy,
  getProxyMemory,
  clearProxyMemory,
} from "@/api";
import { useProxySources } from "@/hooks/useProxySources";
import { ProxyOverrideManager } from "@/components/settings/ProxyOverrideManager";
import { ProxyRulesSection } from "@/components/settings/ProxyRulesSection";
import type {
  NetworkSettings as NetworkSettingsType,
  ProxyType,
  IPStack,
} from "@/types/settings";
import type { ProxyDomainMemoryItem } from "@/types/api";
import { cn } from "@/lib/utils";
import { showToast } from "@/stores/toast-store";
import { Button, Input } from "@heroui/react";
import { ChevronRight, Globe, Network, Server, ShieldCheck } from "lucide-react";
import { Switch } from "@/components/ui/switch";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { Dialog, DialogContent, DialogTitle } from "@/components/ui/dialog";
import {
  SectionCard,
  SettingRow,
  Sheet,
} from "@/components/settings/settings-primitives";

export function NetworkSettings() {
  const { t } = useTranslation();
  const [settings, setSettings] = useState<NetworkSettingsType>({
    enabled: false,
    type: "http",
    host: "",
    port: 0,
    username: "",
    password: "",
    ipStack: "default",
    mode: "proxy",
  });
  const [isSaving, setIsSaving] = useState(false);
  /** 12-7：加载/保存成功时的快照，用来判断「有没有未保存的改动」 */
  const [baseline, setBaseline] = useState<string | null>(null);
  /** 端口是否被用户编辑过：老库残留的非法端口在未编辑前不阻断保存 */
  const [portTouched, setPortTouched] = useState(false);
  const [isTesting, setIsTesting] = useState(false);
  const [saveStatus, setSaveStatus] = useState<"idle" | "success" | "error">(
    "idle",
  );
  const [testStatus, setTestStatus] = useState<"idle" | "success" | "error">(
    "idle",
  );
  const [testMessage, setTestMessage] = useState("");
  // 按来源覆盖（14 批）：计数来自服务端一览，管理面板单独弹
  const [managerOpen, setManagerOpen] = useState(false);
  /** 代理配置：收起/展开编辑（无论代理启用与否，默认都收成一行摘要） */
  const [configExpanded, setConfigExpanded] = useState(false);
  /** 智能档的域记忆（列表 + 清空中状态） */
  const [memory, setMemory] = useState<ProxyDomainMemoryItem[] | null>(null);
  const [clearingMemory, setClearingMemory] = useState(false);
  /** 智能记忆完整列表弹层（不再直接铺在设置页上） */
  const [memoryDialogOpen, setMemoryDialogOpen] = useState(false);
  /** 弹层触发按钮：Radix 非 DialogTrigger 场景不自动归还焦点，这里手动还 */
  const memoryTriggerRef = useRef<HTMLSpanElement | null>(null);
  const { data: proxySources } = useProxySources();
  const counts = {
    folders: proxySources?.counts.folders ?? 0,
    feeds: proxySources?.counts.feeds ?? 0,
    proxiedFeeds: proxySources?.counts.proxiedFeeds ?? 0,
    globalEnabled: proxySources?.counts.globalEnabled ?? false,
    // 没拿到数据时不显示「全局未启用」那条警告（避免把「还没加载」显示成结论）
    known: Boolean(proxySources),
  };

  /** 端口留空（0）表示未填写；填写后由前端校验 1–65535（后端全局设置保存时不做端口范围校验） */
  const portInvalid =
    settings.port !== 0 && (settings.port < 1 || settings.port > 65535);
  /** 用户本次会话新输入的非法端口；历史持久化脏值在未编辑前不阻断保存 */
  const portInvalidNew = portInvalid && portTouched;

  useEffect(() => {
    getNetworkSettings()
      .then((data) => {
        // 老库没有 mode 键：后端返回空串，按旧行为=proxy 归一
        setSettings({ ...data, mode: data.mode === "smart" ? "smart" : "proxy" });
        setBaseline(JSON.stringify({ ...data, mode: data.mode === "smart" ? "smart" : "proxy" }));
      })
      .catch(() => {
        // ignore
      });
    getProxyMemory()
      .then(setMemory)
      .catch(() => setMemory([]));
  }, []);

  /** 持久化前归一化：未触碰的历史脏端口（非法值）写库前清成 0（未填写），避免把非法端口原样回写库 */
  const normalizePersisted = (next: NetworkSettingsType): NetworkSettingsType =>
    portInvalid && !portTouched ? { ...next, port: 0 } : next;

  /**
   * 旁路自动保存统一出口：
   * - 新输入的非法端口（已触碰）未解决前不写库，绕过不了保存守卫；
   * - 历史脏端口随本次保存归一化为 0。
   * 返回是否落库成功；被守卫拦下或请求失败时回退本地草稿。
   */
  const persistBypass = async (next: NetworkSettingsType): Promise<boolean> => {
    if (portInvalidNew) return false;
    const normalized = normalizePersisted(next);
    try {
      await updateNetworkSettings(normalized);
      setSettings(normalized);
      setBaseline(JSON.stringify(normalized));
      setPortTouched(false);
      return true;
    } catch {
      return false;
    }
  };

  const handleEnabledChange = async (checked: boolean) => {
    const next = { ...settings, enabled: checked };
    setSettings(next);
    const ok = await persistBypass(next);
    if (!ok) setSettings(settings);
  };

  const handleTypeChange = (type: ProxyType) => {
    setSettings({ ...settings, type });
  };

  const handleIPStackChange = async (ipStack: IPStack) => {
    const next = { ...settings, ipStack };
    setSettings(next);
    const ok = await persistBypass(next);
    if (!ok) setSettings(settings);
  };

  const handleModeChange = async (mode: "proxy" | "smart") => {
    const next = { ...settings, mode };
    setSettings(next);
    const ok = await persistBypass(next);
    if (!ok) setSettings(settings);
  };

  const handleMemoryDialogOpenChange = (open: boolean) => {
    setMemoryDialogOpen(open);
    if (!open) {
      // Radix 非 DialogTrigger 场景不自动归还焦点；等弹层卸载后手动还给触发按钮
      setTimeout(() => {
        memoryTriggerRef.current?.querySelector("button")?.focus();
      }, 0);
    }
  };

  const handleClearMemory = async () => {
    setClearingMemory(true);
    try {
      const result = await clearProxyMemory();
      setMemory([]);
      showToast(t("settings.proxy_memory_cleared", { count: result.cleared }));
    } catch {
      showToast(t("settings.proxy_memory_clear_failed"));
    } finally {
      setClearingMemory(false);
    }
  };

  const handleSave = async () => {
    // 兜底：用户新输入的非法端口已被保存按钮禁用，这里拦住脏状态一键保存的旁路
    if (portInvalidNew) return;
    setIsSaving(true);
    setSaveStatus("idle");
    const normalized = normalizePersisted(settings);
    try {
      await updateNetworkSettings(normalized);
      setSettings(normalized);
      setBaseline(JSON.stringify(normalized));
      setPortTouched(false);
      setSaveStatus("success");
      setTimeout(() => setSaveStatus("idle"), 2000);
    } catch {
      setSaveStatus("error");
    } finally {
      setIsSaving(false);
    }
  };

  const networkDirty =
    baseline !== null && JSON.stringify(settings) !== baseline;
  useSettingsDirty("network", networkDirty, t("settings.dirty_label_network"), () =>
    handleSave(),
  );

  const handleTest = async () => {
    setIsTesting(true);
    setTestStatus("idle");
    setTestMessage("");
    try {
      const result = await testNetworkProxy(settings);
      if (result.success) {
        setTestStatus("success");
        setTestMessage(result.message || t("settings.proxy_test_success"));
      } else {
        setTestStatus("error");
        setTestMessage(result.error || t("settings.proxy_test_failed"));
      }
    } catch (err) {
      setTestStatus("error");
      setTestMessage(
        err instanceof Error ? err.message : t("settings.proxy_test_failed"),
      );
    } finally {
      setIsTesting(false);
      setTimeout(() => {
        setTestStatus("idle");
        setTestMessage("");
      }, 3000);
    }
  };

  const proxyTypeOptions = useMemo(
    () => [
      { value: "http" as ProxyType, label: "HTTP" },
      { value: "socks5" as ProxyType, label: "SOCKS5" },
    ],
    [],
  );

  const ipStackOptions = useMemo(
    () => [
      { value: "default" as IPStack, label: t("settings.ip_stack_default") },
      { value: "ipv4" as IPStack, label: t("settings.ip_stack_ipv4") },
      { value: "ipv6" as IPStack, label: t("settings.ip_stack_ipv6") },
    ],
    [t],
  );

  const proxyModeOptions = useMemo(
    () => [
      { value: "proxy" as const, label: t("settings.proxy_mode_proxy") },
      { value: "smart" as const, label: t("settings.proxy_mode_smart") },
    ],
    [t],
  );

  const canTest = settings.host && settings.port > 0 && !portInvalid;
  // 历史持久化脏值未编辑时仍可保存；只有用户新输入的非法端口才禁用保存
  const canSave = !isSaving && !portInvalidNew;

  /** 记忆摘要：加载中 / 空态 / 有结论三种文案；计数来自 memory */
  const memorySummary =
    memory === null
      ? t("entry.loading")
      : memory.length === 0
        ? t("settings.proxy_memory_empty")
        : t("settings.proxy_memory_summary", { count: memory.length });
  const canClearMemory =
    !clearingMemory && memory !== null && memory.length > 0;
  // 加载中（null）禁用；空态可打开，弹层内展示空态文案
  const canViewMemory = memory !== null;

  /** 代理配置摘要：类型 · 主机:端口 · 已保存/未保存；没填完整给引导文案但仍可点开 */
  const configAddress =
    settings.host && settings.port > 0
      ? `${settings.type.toUpperCase()} · ${settings.host}:${settings.port}`
      : `${settings.type.toUpperCase()} · ${t("settings.proxy_config_summary_empty")}`;
  const configSummary = `${configAddress} · ${
    networkDirty
      ? t("settings.proxy_config_summary_unsaved")
      : t("settings.saved")
  }`;

  return (
    <div className="space-y-5">
      {/* 网络栈：IP 协议优先级（标题与选择器同一行） */}
      <SectionCard
        icon={<Globe className="size-4" />}
        title={t("settings.ip_stack")}
        description={t("settings.ip_stack_description")}
        action={
          <SegmentedControl
            value={settings.ipStack}
            onValueChange={handleIPStackChange}
            options={ipStackOptions}
          />
        }
      />

      {/* 代理总开关 + 模式 + 智能档记忆 */}
      <SectionCard
        icon={<Network className="size-4" />}
        title={t("settings.proxy_enabled")}
        description={t("settings.proxy_enabled_description")}
        action={
          <Switch
            checked={settings.enabled}
            onCheckedChange={handleEnabledChange}
          />
        }
      >
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("settings.proxy_mode")}
            hint={t("settings.proxy_mode_description")}
            disabled={!settings.enabled}
          >
            <SegmentedControl
              className="shrink-0"
              value={settings.mode}
              onValueChange={handleModeChange}
              options={proxyModeOptions}
            />
          </SettingRow>

          {settings.mode === "smart" && (
            <div className="px-1 py-2.5">
              <div className="flex flex-wrap items-center justify-between gap-x-3 gap-y-2 rounded-[var(--radius)] border border-border px-3 py-2">
                <div className="flex min-w-0 flex-1 items-center gap-2">
                  <ChevronRight className="size-3.5 shrink-0 text-muted-foreground" />
                  <div className="min-w-0">
                    <div className="text-sm text-foreground">
                      {t("settings.proxy_memory_title")}
                    </div>
                    <div className="whitespace-normal break-words text-xs leading-snug text-muted-foreground">
                      {memorySummary}
                    </div>
                  </div>
                </div>
                <div className="flex shrink-0 items-center gap-2">
                  <Button
                    size="sm"
                    variant="outline"
                    onPress={handleClearMemory}
                    isDisabled={!canClearMemory}
                  >
                    {t("settings.proxy_memory_clear")}
                  </Button>
                  <span ref={memoryTriggerRef} className="inline-flex">
                    <Button
                      size="sm"
                      variant="primary"
                      onPress={() => setMemoryDialogOpen(true)}
                      isDisabled={!canViewMemory}
                    >
                      {t("settings.proxy_memory_view")}
                    </Button>
                  </span>
                </div>
              </div>
            </div>
          )}
        </div>
      </SectionCard>

      {/* 代理规则：按来源覆盖 + 域名级规则收进同一张卡（2026-12-25 设置页精简第一批） */}
      <ProxyRulesSection
        header={
          <div className="py-2">
            <div className="flex flex-wrap items-start justify-between gap-3 px-1">
              <div className="flex min-w-0 flex-1 gap-3">
                <span className="mt-0.5 flex size-8 shrink-0 items-center justify-center rounded-[var(--radius)] bg-primary/10 text-primary">
                  <ShieldCheck className="size-4" />
                </span>
                <div className="min-w-0">
                  <h3 className="text-sm font-medium text-foreground">
                    {t("proxy.section_title")}
                  </h3>
                  <p className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                    {t("proxy.section_description")}
                  </p>
                </div>
              </div>
              <Button
                size="sm"
                variant="outline"
                onPress={() => setManagerOpen(true)}
              >
                {t("proxy.manage")}
              </Button>
            </div>
            <div className="mt-2.5 flex flex-wrap items-center gap-2 px-1">
              <span className="rounded-full border border-border px-2 py-0.5 text-xs text-muted-foreground">
                {t("proxy.counts_folders", { count: counts.folders })}
              </span>
              <span className="rounded-full border border-border px-2 py-0.5 text-xs text-muted-foreground">
                {t("proxy.counts_feeds", { count: counts.feeds })}
              </span>
              <span className="rounded-full border border-border px-2 py-0.5 text-xs text-muted-foreground">
                {t("proxy.counts_proxied", { count: counts.proxiedFeeds })}
              </span>
              {/* 全局总开关没开：只有「单独指定」的来源能走代理，说清楚免得被当成 bug */}
              {counts.known && !counts.globalEnabled && (
                <span className="rounded-full border border-dashed border-border px-2 py-0.5 text-xs text-muted-foreground">
                  {t("proxy.global_disabled_warning")}
                </span>
              )}
            </div>
          </div>
        }
      />

      {/* 代理配置：无论启用与否默认收成一行摘要，点开仍能编辑；收起不丢未保存编辑 */}
      <Sheet dataTestId="proxy-config-card">
        <div className="flex items-center justify-between gap-2 px-4 py-3">
          <button
            type="button"
            aria-expanded={configExpanded}
            aria-controls={configExpanded ? "proxy-config-body" : undefined}
            onClick={() => setConfigExpanded((v) => !v)}
            className="flex min-w-0 flex-1 items-center gap-2 text-left"
          >
            <ChevronRight
              aria-hidden="true"
              className={cn(
                "size-3.5 shrink-0 text-muted-foreground transition-transform duration-200",
                configExpanded && "rotate-90",
              )}
            />
            <span className="flex size-8 shrink-0 items-center justify-center rounded-[var(--radius)] bg-primary/10 text-primary">
              <Server className="size-4" aria-hidden="true" />
            </span>
            <span className="shrink-0 text-sm font-semibold text-foreground">
              {t("settings.proxy_config_title")}
            </span>
            <span className="min-w-0 truncate text-sm text-muted-foreground">
              {configSummary}
            </span>
          </button>
          <Button
            size="sm"
            variant="secondary"
            aria-expanded={configExpanded}
            aria-controls={configExpanded ? "proxy-config-body" : undefined}
            onPress={() => setConfigExpanded((v) => !v)}
          >
            {configExpanded
              ? t("settings.proxy_collapse")
              : t("settings.proxy_config_edit")}
          </Button>
        </div>

        {configExpanded && (
          <div
            id="proxy-config-body"
            className="divide-y divide-border/50 px-3 py-1.5"
          >
            <SettingRow label={t("settings.proxy_type")}>
              <SegmentedControl
                className="shrink-0"
                value={settings.type}
                onValueChange={handleTypeChange}
                options={proxyTypeOptions}
                ariaLabel={t("settings.proxy_type")}
              />
            </SettingRow>

            <SettingRow label={t("settings.proxy_host_port")}>
              <div className="flex flex-wrap items-center gap-2">
                <Input
                  type="text"
                  value={settings.host}
                  onChange={(e) =>
                    setSettings({ ...settings, host: e.target.value })
                  }
                  placeholder="127.0.0.1"
                  aria-label={t("settings.proxy_host")}
                  className="w-32 sm:w-36"
                />
                <Input
                  type="number"
                  min={1}
                  max={65535}
                  value={settings.port || ""}
                  onChange={(e) => {
                    setPortTouched(true);
                    setSettings({
                      ...settings,
                      port: parseInt(e.target.value, 10) || 0,
                    });
                  }}
                  placeholder="7890"
                  aria-label={t("settings.proxy_port")}
                  aria-invalid={portInvalidNew || undefined}
                  aria-describedby={
                    portInvalid ? "proxy-port-invalid" : undefined
                  }
                  className="w-20"
                />
                {portInvalid && (
                  <span
                    id="proxy-port-invalid"
                    className="w-full text-xs text-destructive"
                  >
                    {t("settings.proxy_port_invalid")}
                  </span>
                )}
              </div>
            </SettingRow>

            <SettingRow label={t("settings.proxy_auth")}>
              <div className="flex flex-wrap items-center gap-2">
                <Input
                  type="text"
                  value={settings.username}
                  onChange={(e) =>
                    setSettings({ ...settings, username: e.target.value })
                  }
                  placeholder={t("settings.proxy_username")}
                  aria-label={t("settings.proxy_username")}
                  autoComplete="username"
                  className="w-24 sm:w-28"
                />
                <Input
                  type="password"
                  value={settings.password}
                  onChange={(e) =>
                    setSettings({ ...settings, password: e.target.value })
                  }
                  placeholder={t("settings.proxy_password")}
                  aria-label={t("settings.proxy_password")}
                  autoComplete="current-password"
                  className="w-24 sm:w-28"
                />
              </div>
            </SettingRow>

            <div className="flex flex-wrap items-center justify-end gap-2 px-1 py-2.5">
              {testMessage && (
                <span
                  className={cn(
                    "mr-auto text-sm",
                    testStatus === "success" && "text-green-600",
                    testStatus === "error" && "text-destructive",
                  )}
                >
                  {testMessage}
                </span>
              )}
              <Button
                size="sm"
                variant="outline"
                onPress={handleTest}
                isDisabled={isTesting || !canTest}
                className={cn(
                  testStatus === "success" && "border-green-600 text-green-600",
                  testStatus === "error" && "border-destructive text-destructive",
                )}
              >
                {isTesting
                  ? t("settings.proxy_testing")
                  : t("settings.proxy_test")}
              </Button>
              <Button
                size="sm"
                variant="primary"
                onPress={handleSave}
                isDisabled={!canSave}
                className={cn(
                  saveStatus === "success" &&
                    "bg-green-600 text-white hover:bg-green-600",
                  saveStatus === "error" &&
                    "bg-destructive text-destructive-foreground hover:bg-destructive",
                )}
              >
                {isSaving
                  ? t("settings.saving")
                  : saveStatus === "success"
                    ? t("settings.saved")
                    : t("settings.save")}
              </Button>
            </div>
          </div>
        )}
      </Sheet>

      {/* 智能代理记忆完整列表弹层：骨架照 ProxyOverrideManager —— 固定高度 + flex 列 + 中间真滚动层 */}
      <Dialog open={memoryDialogOpen} onOpenChange={handleMemoryDialogOpenChange}>
        <DialogContent
          onCloseAutoFocus={(event) => event.preventDefault()}
          className="h-[70vh] max-h-[80vh] w-[560px] max-w-[92vw] gap-0 overflow-hidden p-0"
        >
          <div className="flex h-full min-h-0 flex-col bg-background">
            <div className="flex shrink-0 items-center justify-between gap-3 border-b border-border px-6 py-4">
              <DialogTitle className="text-xl font-bold">
                {t("settings.proxy_memory_title")}
              </DialogTitle>
              {memory !== null && memory.length > 0 && (
                <span className="text-xs text-muted-foreground">
                  {t("settings.proxy_memory_dialog_count", {
                    count: memory.length,
                  })}
                </span>
              )}
            </div>

            <div
              className="min-h-0 flex-1 overflow-y-auto px-6 py-4"
              data-slot="proxy-memory-scroll"
            >
              {memory === null && (
                <div className="py-4 text-sm text-muted-foreground">
                  {t("entry.loading")}
                </div>
              )}
              {memory !== null && memory.length === 0 && (
                <div className="py-4 text-sm text-muted-foreground">
                  {t("settings.proxy_memory_empty")}
                </div>
              )}
              {memory !== null &&
                memory.map((item) => (
                  <div
                    key={item.host}
                    className="flex items-center justify-between gap-3 border-b border-border/60 py-2.5 last:border-b-0"
                  >
                    <span className="min-w-0 truncate font-mono text-sm text-foreground">
                      {item.host}
                    </span>
                    <span
                      className={cn(
                        "shrink-0 text-xs",
                        item.mode === "proxy"
                          ? "text-primary"
                          : "text-green-600 dark:text-green-400",
                      )}
                    >
                      {item.mode === "proxy"
                        ? t("settings.proxy_memory_mode_proxy")
                        : t("settings.proxy_memory_mode_direct")}
                    </span>
                  </div>
                ))}
            </div>

            <div className="flex shrink-0 items-center justify-end border-t border-border px-6 py-3">
              <Button
                size="sm"
                variant="ghost"
                onPress={() => handleMemoryDialogOpenChange(false)}
              >
                {t("actions.close")}
              </Button>
            </div>
          </div>
        </DialogContent>
      </Dialog>

      {/* 覆盖管理面板（弹层，与效果图一致：列表 + 单条 ⚙ 展开） */}
      <ProxyOverrideManager open={managerOpen} onOpenChange={setManagerOpen} />
    </div>
  );
}
