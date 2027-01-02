import { useState, useEffect, useCallback, useRef } from "react";
import { useTranslation } from "react-i18next";
import { Plus, Trash2, Edit2, Check, X, ChevronRight, Gauge, Shield, FlaskConical } from "lucide-react";
import { Button, Input, Label, NumberField } from "@heroui/react";
import { Switch } from "@/components/ui/switch";
import {
  getDomainRateLimits,
  createDomainRateLimit,
  updateDomainRateLimit,
  deleteDomainRateLimit,
  getFetchSettings,
  updateFetchSettings,
  ApiError,
} from "@/api";
import type { FetchSettings, DomainRateLimit } from "@/types/settings";
import { AutoRefreshHistorySection } from "@/components/settings/tabs/AutoRefreshHistorySection";
import { EntryDiagnosisSection } from "@/components/settings/tabs/RecommendAdvancedSections";
import {
  SectionCard,
  SettingRow,
} from "@/components/settings/settings-primitives";
import {
  useUISettingKey,
  useUISettingActions,
} from "@/hooks/useUISettings";
import { cn } from "@/lib/utils";

export function AdvancedSettings() {
  const { t } = useTranslation();
  /* 实验布局批：实验性设置集（默认全关；只控制实验布局「入口」可见性） */
  const experimentalMaster = useUISettingKey("experimentalFeaturesEnabled");
  const experimentalPictureHover = useUISettingKey("experimentalPictureHover");
  const experimentalArticleRows = useUISettingKey("experimentalArticleRows");
  const {
    setExperimentalFeaturesEnabled,
    setExperimentalPictureHover,
    setExperimentalArticleRows,
  } = useUISettingActions();
  const [items, setItems] = useState<DomainRateLimit[]>([]);
  const [isLoading, setIsLoading] = useState(true);

  // 拉取设置（用户 11-20）：定时频率 / 全局并发 / 同主机并发 / 单源超时。
  // 都是「下一轮生效」：后端每轮刷新开始时读一次，改完不用重启。
  const [fetchDraft, setFetchDraft] = useState<FetchSettings | null>(null);
  const [fetchSaving, setFetchSaving] = useState(false);
  /** 拉取参数折叠行展开态：默认收起；草稿 state 留在父组件，收起不丢未保存改动 */
  const [fetchOpen, setFetchOpen] = useState(false);
  /**
   * 最新草稿的 ref。
   *
   * HeroUI 的 NumberField（底层 react-aria）**只在失焦/回车时才提交值** ——
   * 于是「改完直接点保存」时 state 还是旧值（按钮还是禁用态，点了没反应，最难查的那种失败）。
   * 点保存本身会让输入框失焦、onChange 立刻触发，只是那次 setState 赶不上这次点击的闭包；
   * 所以这里同时写一份 ref，保存时以 ref 为准。
   */
  const draftRef = useRef<FetchSettings | null>(null);
  const [fetchStatus, setFetchStatus] = useState<{
    kind: "ok" | "error";
    text: string;
  } | null>(null);

  const loadFetchSettings = useCallback(async () => {
    try {
      const data = await getFetchSettings();
      setFetchDraft(data);
      draftRef.current = data;
    } catch {
      // 读不到就整块不显示，不要摆一堆 0 让人以为设置坏了
    }
  }, []);

  useEffect(() => {
    void loadFetchSettings();
  }, [loadFetchSettings]);

  const handleSaveFetch = useCallback(async () => {
    // 以 ref 为准：失焦提交的值可能还没进 state（见 draftRef 注释）
    const draft = draftRef.current ?? fetchDraft;
    if (!draft) return;
    setFetchSaving(true);
    setFetchStatus(null);
    try {
      const saved = await updateFetchSettings(draft);
      setFetchDraft(saved);
      draftRef.current = saved;
      setFetchStatus({ kind: "ok", text: t("settings.fetch_saved") });
    } catch (error) {
      setFetchStatus({
        kind: "error",
        text:
          error instanceof ApiError
            ? error.message
            : t("settings.fetch_save_failed"),
      });
    } finally {
      setFetchSaving(false);
    }
  }, [fetchDraft, t]);

  /** 折叠行摘要：加载完成后用当前草稿真实值；未加载时给「加载中…」 */
  const fetchSummaryText = fetchDraft
    ? t("settings.fetch_summary", {
        interval: fetchDraft.intervalMinutes,
        concurrency: fetchDraft.concurrency,
        perHost: fetchDraft.perHostConcurrency,
        timeout: fetchDraft.timeoutSeconds,
      })
    : t("settings.fetch_summary_loading");

  // Add state
  const [newHost, setNewHost] = useState("");
  const [newInterval, setNewInterval] = useState("");

  // Edit state
  const [editingHost, setEditingHost] = useState<string | null>(null);
  const [editInterval, setEditInterval] = useState<number>(0);

  const loadData = useCallback(async () => {
    try {
      const data = await getDomainRateLimits();
      setItems(data.items);
    } catch {
      // ignore
    } finally {
      setIsLoading(false);
    }
  }, []);

  useEffect(() => {
    loadData();
  }, [loadData]);

  const isValidHostFormat = (h: string) => {
    const trimmed = h.trim();
    if (!trimmed) return false;
    if (trimmed === "localhost") return true;

    // IPv4 check
    const ipv4Regex =
      /^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$/;
    if (ipv4Regex.test(trimmed)) return true;

    // IPv6 check (simplified but robust enough for frontend)
    if (trimmed.includes(":")) {
      const ipv6Regex =
        /^([0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}$|^(([0-9a-fA-F]{1,4}:)*[0-9a-fA-F]{1,4})?::(([0-9a-fA-F]{1,4}:)*[0-9a-fA-F]{1,4})?$/;
      return ipv6Regex.test(trimmed);
    }

    // Domain check (RFC 1123, requires at least one dot)
    const domainRegex =
      /^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$/;
    return domainRegex.test(trimmed);
  };

  const handleCreate = async () => {
    if (!newHost.trim() || !isValidHostFormat(newHost)) return;

    const interval = Math.max(0, parseInt(newInterval) || 0);
    try {
      await createDomainRateLimit(newHost.trim(), interval);
      setNewHost("");
      setNewInterval("");
      await loadData();
    } catch {
      // ignore
    }
  };

  const startEdit = (item: DomainRateLimit) => {
    setEditingHost(item.host);
    setEditInterval(item.intervalSeconds);
  };

  const cancelEdit = () => {
    setEditingHost(null);
    setEditInterval(0);
  };

  const handleUpdate = async () => {
    if (!editingHost) return;
    try {
      await updateDomainRateLimit(editingHost, editInterval);
      setEditingHost(null);
      await loadData();
    } catch {
      // ignore
    }
  };

  const handleDelete = async (host: string) => {
    if (!confirm(t("settings.confirm_delete") || "Are you sure?")) return;
    try {
      await deleteDomainRateLimit(host);
      await loadData();
    } catch {
      // ignore
    }
  };

  if (isLoading) {
    return (
      <div className="flex items-center justify-center py-8">
        <div className="size-6 animate-spin rounded-full border-2 border-primary border-t-transparent" />
      </div>
    );
  }

  const fetchRows: Array<{
    key: keyof FetchSettings;
    label: string;
    hint: string;
    min: number;
    max: number;
  }> = [
    {
      key: "intervalMinutes",
      label: t("settings.fetch_interval"),
      hint: t("settings.fetch_interval_hint"),
      min: 1,
      max: 1440,
    },
    {
      key: "concurrency",
      label: t("settings.fetch_concurrency"),
      hint: t("settings.fetch_concurrency_hint"),
      min: 1,
      max: 64,
    },
    {
      key: "perHostConcurrency",
      label: t("settings.fetch_per_host"),
      hint: t("settings.fetch_per_host_hint"),
      min: 1,
      max: 64,
    },
    {
      key: "timeoutSeconds",
      label: t("settings.fetch_timeout"),
      hint: t("settings.fetch_timeout_hint"),
      min: 1,
      max: 300,
    },
  ];

  return (
    <div className="space-y-5">
      {/* 自动刷新历史（用户 12-17；第十九批重做）：定时刷新结果不再弹框，来这里回看。 */}
      <AutoRefreshHistorySection />

      {/* 推荐系统：条目诊断 */}
      <EntryDiagnosisSection />

      {/* 拉取：频率与并发（用户 11-20；第五批 I 收拢为折叠行） */}
      <section
        className="overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm"
        data-testid="fetch-collapsible"
      >
        <button
          type="button"
          aria-expanded={fetchOpen}
          aria-controls="fetch-settings-body"
          onClick={() => setFetchOpen((v) => !v)}
          className="flex w-full items-center gap-2 px-4 py-3.5 text-left transition-colors hover:bg-secondary/30 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
        >
          <ChevronRight
            className={cn(
              "size-4 shrink-0 text-muted-foreground transition-transform duration-150",
              fetchOpen && "rotate-90",
            )}
            aria-hidden="true"
          />
          <span className="flex size-8 shrink-0 items-center justify-center rounded-[var(--radius)] bg-primary/10 text-primary">
            <Gauge className="size-4" />
          </span>
          <span className="flex min-w-0 flex-1 flex-col">
            <span className="text-sm font-semibold text-foreground">
              {t("settings.fetch_title")}
            </span>
            <span className="break-words text-xs text-muted-foreground">
              {fetchSummaryText}
            </span>
          </span>
          <span className="shrink-0 rounded-md bg-secondary/60 px-2 py-0.5 text-xs tabular-nums text-muted-foreground">
            {t("settings.fetch_count", { count: fetchRows.length })}
          </span>
          <span className="shrink-0 text-xs text-muted-foreground">
            {fetchOpen ? t("actions.collapse") : t("settings.collapsible_view")}
          </span>
        </button>
        {fetchOpen && (
          <div
            id="fetch-settings-body"
            className="border-t border-border/50 px-3 py-1.5"
          >
            {fetchDraft ? (
              <>
                <div className="divide-y divide-border/50">
                  {fetchRows.map((row) => (
                    <SettingRow key={row.key} label={row.label} hint={row.hint}>
                      <NumberField
                        value={fetchDraft[row.key]}
                        minValue={row.min}
                        maxValue={row.max}
                        onChange={(value) =>
                          setFetchDraft((prev) => {
                            if (!prev) return prev;
                            const next = { ...prev, [row.key]: Number(value) || 0 };
                            draftRef.current = next;
                            return next;
                          })
                        }
                        className="w-32"
                      >
                        <Label className="sr-only">{row.label}</Label>
                        <NumberField.Group>
                          <NumberField.DecrementButton>-</NumberField.DecrementButton>
                          <NumberField.Input />
                          <NumberField.IncrementButton>+</NumberField.IncrementButton>
                        </NumberField.Group>
                      </NumberField>
                    </SettingRow>
                  ))}
                </div>

                <div className="flex flex-wrap items-center gap-3 px-1 pb-2 pt-3">
                  <Button
                    size="sm"
                    variant="primary"
                    onPress={handleSaveFetch}
                    isDisabled={fetchSaving}
                  >
                    {t("actions.save")}
                  </Button>
                  <div className="text-xs text-muted-foreground">
                    {t("settings.fetch_scope_hint")}
                  </div>
                  {fetchStatus && (
                    <span
                      className={cn(
                        "text-xs",
                        fetchStatus.kind === "ok"
                          ? "text-muted-foreground"
                          : "text-destructive",
                      )}
                    >
                      {fetchStatus.text}
                    </span>
                  )}
                </div>
              </>
            ) : (
              <div className="px-1 py-3 text-xs text-muted-foreground">
                {t("settings.fetch_summary_loading")}
              </div>
            )}
          </div>
        )}
      </section>

      {/* Domain Rate Limits Section */}
      <SectionCard
        icon={<Shield className="size-4" />}
        title={t("settings.advanced_domain_limits")}
        description={t("settings.advanced_domain_limits_description")}
      >
        <div className="space-y-2 px-1 py-2.5">
          {/* Add Row */}
          <div className="flex flex-wrap items-center gap-2">
            <Input
              type="text"
              value={newHost}
              onChange={(e) => setNewHost(e.target.value)}
              placeholder="example.com"
              aria-label={t("settings.advanced_host")}
              className="h-9 min-w-[120px] flex-1 text-sm"
            />
            <div className="flex shrink-0 items-center gap-2">
              <Input
                type="number"
                min="0"
                value={newInterval}
                onChange={(e) => setNewInterval(e.target.value)}
                placeholder={t("settings.advanced_seconds")}
                aria-label={t("settings.advanced_interval")}
                className="h-9 w-24 text-sm"
              />
              <Button
                size="sm"
                variant="secondary"
                isIconOnly
                onPress={handleCreate}
                isDisabled={!newHost.trim() || !isValidHostFormat(newHost)}
                aria-label={t("settings.advanced_add_domain")}
              >
                <Plus className="size-4" />
              </Button>
            </div>
          </div>

          {/* List */}
          {items.length === 0 ? (
            <div className="rounded-lg border border-dashed border-border p-6 text-center text-sm text-muted-foreground">
              {t("settings.advanced_no_domains")}
            </div>
          ) : (
            <div className="space-y-2">
              {items.map((item) => {
                const isEditing = editingHost === item.host;
                return (
                  <div
                    key={item.id}
                    className="flex flex-wrap items-center gap-2 rounded-md px-2 py-1.5 transition-colors hover:bg-secondary/25"
                  >
                    <div
                      className="min-w-[120px] flex-1 px-2 text-sm font-mono truncate"
                      title={item.host}
                    >
                      {item.host}
                    </div>

                    {isEditing ? (
                      <div className="flex shrink-0 items-center gap-1">
                        <Input
                          type="number"
                          min="0"
                          value={editInterval}
                          autoFocus
                          onChange={(e) =>
                            setEditInterval(
                              Math.max(0, parseInt(e.target.value) || 0),
                            )
                          }
                          aria-label={t("settings.advanced_interval")}
                          className="h-9 w-24 text-sm"
                        />
                        <Button
                          size="sm"
                          variant="ghost"
                          isIconOnly
                          onPress={handleUpdate}
                          aria-label={t("settings.advanced_edit")}
                          className="text-primary hover:bg-primary/10"
                        >
                          <Check className="size-4" />
                        </Button>
                        <Button
                          size="sm"
                          variant="ghost"
                          isIconOnly
                          onPress={cancelEdit}
                          aria-label={t("actions.cancel")}
                        >
                          <X className="size-4" />
                        </Button>
                      </div>
                    ) : (
                      <div className="flex shrink-0 items-center gap-1">
                        <div className="w-20 text-center text-xs text-muted-foreground">
                          {item.intervalSeconds}s
                        </div>
                        <Button
                          size="sm"
                          variant="ghost"
                          isIconOnly
                          onPress={() => startEdit(item)}
                          aria-label={t("settings.advanced_edit")}
                        >
                          <Edit2 className="size-4" />
                        </Button>
                        <Button
                          size="sm"
                          variant="ghost"
                          isIconOnly
                          onPress={() => handleDelete(item.host)}
                          aria-label={t("settings.advanced_delete")}
                          className="hover:bg-destructive/10 hover:text-destructive"
                        >
                          <Trash2 className="size-4" />
                        </Button>
                      </div>
                    )}
                  </div>
                );
              })}
            </div>
          )}
        </div>
      </SectionCard>

      {/* 实验性设置（实验布局批）：这些尚未定型、可能被移除或破坏性更新。
          开关只控制「实验布局入口」在选择器/顶栏的可见性 —— 关闭仅隐藏入口，
          已选中的实验布局仍照常渲染。总开关关 = 下面两项全隐藏。 */}
      <SectionCard
        icon={<FlaskConical className="size-5" />}
        title={t("settings.experimental_title")}
        description={t("settings.experimental_description")}
      >
        <div className="space-y-0">
          <SettingRow
            label={t("settings.experimental_master")}
            hint={t("settings.experimental_master_hint")}
          >
            <Switch
              checked={experimentalMaster}
              onCheckedChange={setExperimentalFeaturesEnabled}
              aria-label={t("settings.experimental_master")}
            />
          </SettingRow>
          <SettingRow
            label={t("settings.experimental_picture_hover")}
            hint={t("settings.experimental_picture_hover_hint")}
            disabled={!experimentalMaster}
          >
            <Switch
              checked={experimentalPictureHover}
              onCheckedChange={setExperimentalPictureHover}
              disabled={!experimentalMaster}
              aria-label={t("settings.experimental_picture_hover")}
            />
          </SettingRow>
          <SettingRow
            label={t("settings.experimental_article_rows")}
            hint={t("settings.experimental_article_rows_hint")}
            disabled={!experimentalMaster}
          >
            <Switch
              checked={experimentalArticleRows}
              onCheckedChange={setExperimentalArticleRows}
              disabled={!experimentalMaster}
              aria-label={t("settings.experimental_article_rows")}
            />
          </SettingRow>
        </div>
      </SectionCard>
    </div>
  );
}
