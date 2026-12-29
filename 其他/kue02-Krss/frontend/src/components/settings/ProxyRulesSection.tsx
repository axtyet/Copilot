import { useCallback, useEffect, useState, type ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Button, Input } from "@heroui/react";
import { Globe, Plus, Trash2 } from "lucide-react";

import {
  ApiError,
  createProxyRule,
  deleteProxyRule,
  getProxyRules,
  updateProxyRule,
} from "@/api";
import type { ProxyRule, ProxyRuleInput } from "@/types/api";
import { cn } from "@/lib/utils";
import { showToast } from "@/stores/toast-store";
import { Dialog, DialogContent, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { Switch } from "@/components/ui/switch";
import { SectionCard } from "@/components/settings/settings-primitives";

type RuleMode = ProxyRule["mode"];

interface RuleDraft {
  pattern: string;
  mode: RuleMode;
  custom: boolean;
  type: "http" | "socks5";
  host: string;
  port: number;
  username: string;
  password: string;
}

const EMPTY_DRAFT: RuleDraft = {
  pattern: "",
  mode: "direct",
  custom: false,
  type: "http",
  host: "",
  port: 0,
  username: "",
  password: "",
};

function draftFromRule(rule: ProxyRule): RuleDraft {
  const cfg = rule.config;
  return {
    pattern: rule.pattern,
    mode: rule.mode,
    custom: Boolean(cfg),
    type: cfg?.type === "socks5" ? "socks5" : "http",
    host: cfg?.host ?? "",
    port: cfg?.port ?? 0,
    username: cfg?.username ?? "",
    password: cfg?.password ?? "",
  };
}

function toInput(draft: RuleDraft, enabled: boolean, sortOrder: number): ProxyRuleInput {
  const input: ProxyRuleInput = {
    pattern: draft.pattern.trim(),
    mode: draft.mode,
    enabled,
    sortOrder,
  };
  if (draft.mode !== "direct" && draft.custom) {
    input.config = {
      type: draft.type,
      host: draft.host.trim(),
      port: draft.port,
      username: draft.username.trim() || undefined,
      password: draft.password || undefined,
    };
  }
  return input;
}

/**
 * 域名级代理规则（代理作用域 · 迁移 45）。
 *
 * 不依赖订阅，按「请求目标域名」生效 —— 媒体下发、插件代抓、主题仓库这些没有 feedID
 * 的出网路径也能被覆盖。优先级：调用方显式 > 域名规则 > 订阅/文件夹 > 全局。
 */
export function ProxyRulesSection({ header }: { header?: ReactNode } = {}) {
  const { t } = useTranslation();
  const [rules, setRules] = useState<ProxyRule[] | null>(null);
  const [loadError, setLoadError] = useState(false);
  const [saving, setSaving] = useState(false);
  /** undefined = 弹窗关闭；null = 新增；ProxyRule = 编辑 */
  const [editing, setEditing] = useState<ProxyRule | null | undefined>(undefined);
  const [draft, setDraft] = useState<RuleDraft>(EMPTY_DRAFT);

  const load = useCallback(() => {
    setLoadError(false);
    getProxyRules()
      .then((next) => {
        setRules(next);
        setLoadError(false);
      })
      .catch(() => {
        setRules(null);
        setLoadError(true);
      });
  }, []);

  /** 后端 4xx 的文案比「保存失败」有用（比如域名重复、端口非法）。 */
  const errorText = (err: unknown, fallback: string) => {
    if (err instanceof ApiError) {
      if (err.status === 409) return t("proxy.rules_err_duplicate");
      if (err.status === 404) return t("proxy.rules_err_not_found");
      if (err.status === 400) return t("proxy.rules_err_invalid");
    }
    return err instanceof Error && err.message ? err.message : fallback;
  };

  useEffect(() => {
    load();
  }, [load]);

  const openNew = () => {
    setDraft(EMPTY_DRAFT);
    setEditing(null);
  };

  const openEdit = (rule: ProxyRule) => {
    setDraft(draftFromRule(rule));
    setEditing(rule);
  };

  const handleToggle = async (rule: ProxyRule, enabled: boolean) => {
    setRules((prev) =>
      prev ? prev.map((r) => (r.id === rule.id ? { ...r, enabled } : r)) : prev,
    );
    try {
      await updateProxyRule(rule.id, toInput(draftFromRule(rule), enabled, rule.sortOrder));
    } catch (err) {
      showToast(errorText(err, t("proxy.rules_save_failed")));
      load();
    }
  };

  const handleDelete = async (rule: ProxyRule) => {
    if (!window.confirm(t("proxy.rules_delete_confirm", { pattern: rule.pattern }))) {
      return;
    }
    try {
      await deleteProxyRule(rule.id);
      setRules((prev) => (prev ? prev.filter((r) => r.id !== rule.id) : prev));
      showToast(t("proxy.rules_deleted"));
    } catch (err) {
      showToast(errorText(err, t("proxy.rules_save_failed")));
    }
  };

  const handleSave = async () => {
    setSaving(true);
    try {
      if (editing) {
        const updated = await updateProxyRule(
          editing.id,
          toInput(draft, editing.enabled, editing.sortOrder),
        );
        setRules((prev) =>
          prev ? prev.map((r) => (r.id === updated.id ? updated : r)) : prev,
        );
        showToast(t("proxy.rules_updated"));
      } else {
        const created = await createProxyRule(toInput(draft, true, (rules?.length ?? 0)));
        setRules((prev) => (prev ? [...prev, created] : [created]));
        showToast(t("proxy.rules_created"));
      }
      setEditing(undefined);
    } catch (err) {
      showToast(errorText(err, t("proxy.rules_save_failed")));
    } finally {
      setSaving(false);
    }
  };

  const modeOptions = [
    { value: "direct", label: t("proxy.direct") },
    { value: "proxy", label: t("proxy.use_proxy") },
    { value: "smart", label: t("proxy.smart") },
  ];
  const typeOptions = [
    { value: "http", label: "HTTP" },
    { value: "socks5", label: "SOCKS5" },
  ];
  const configIncomplete =
    draft.mode !== "direct" &&
    draft.custom &&
    (!draft.host.trim() || draft.port <= 0);
  const canSave = Boolean(draft.pattern.trim()) && !configIncomplete;

  return (
    <>
      <SectionCard
        icon={<Globe className="size-4" />}
        title={t("proxy.rules_group_title")}
        description={t("proxy.rules_group_description")}
      >
        {header}
        <div
          className={cn(
            "flex flex-wrap items-start justify-between gap-3 px-1 pb-2 pt-3",
            header && "mt-1 border-t border-border/50",
          )}
        >
          <div className="flex min-w-0 flex-1 gap-3">
            <span className="mt-0.5 flex size-8 shrink-0 items-center justify-center rounded-[var(--radius)] bg-primary/10 text-primary">
              <Globe className="size-4" aria-hidden="true" />
            </span>
            <div className="min-w-0">
              <h3 className="text-sm font-medium text-foreground">
                {t("proxy.rules_title")}
              </h3>
              <p className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                {t("proxy.rules_description")}
              </p>
            </div>
          </div>
          <Button size="sm" variant="outline" onPress={openNew}>
            <Plus className="size-4" />
            {t("proxy.rules_add")}
          </Button>
        </div>
        {rules === null && !loadError && (
          <p className="px-1 py-3 text-sm text-muted-foreground">
            {t("entry.loading")}
          </p>
        )}
        {loadError && (
          <div className="flex items-center justify-between gap-3 px-1 py-3 text-sm text-destructive">
            <span>{t("proxy.rules_load_failed")}</span>
            <Button size="sm" variant="ghost" onPress={load}>
              {t("proxy.rules_retry")}
            </Button>
          </div>
        )}
        {rules !== null && rules.length === 0 && (
          <p className="px-1 py-3 text-xs text-muted-foreground">
            {t("proxy.rules_empty")}
          </p>
        )}
        {rules !== null && rules.length > 0 && (
          <div className="divide-y divide-border/50">
            {rules.map((rule) => (
              <div
                key={rule.id}
                className="flex min-h-12 flex-wrap items-center justify-between gap-x-4 gap-y-2 px-1 py-2.5"
              >
                <button
                  type="button"
                  onClick={() => openEdit(rule)}
                  className="min-w-0 flex-1 text-left"
                >
                  <div className="truncate font-mono text-sm text-foreground">
                    {rule.pattern}
                  </div>
                  <div className="mt-0.5 flex flex-wrap items-center gap-2 text-xs text-muted-foreground">
                    <span
                      className={cn(
                        "rounded-full border border-border px-2 py-0.5",
                        rule.mode === "direct"
                          ? "text-green-600 dark:text-green-400"
                          : "text-primary",
                      )}
                    >
                      {rule.mode === "direct"
                        ? t("proxy.direct")
                        : rule.mode === "smart"
                          ? t("proxy.smart")
                          : t("proxy.use_proxy")}
                    </span>
                    {rule.mode !== "direct" && (
                      <span>
                        {rule.config
                          ? t("proxy.rules_custom_proxy")
                          : t("proxy.rules_global_proxy")}
                      </span>
                    )}
                  </div>
                </button>
                <div className="flex shrink-0 items-center gap-2">
                  <Switch
                    checked={rule.enabled}
                    onCheckedChange={(checked) => handleToggle(rule, checked)}
                    aria-label={`${t("proxy.rules_enabled")} ${rule.pattern}`}
                  />
                  <Button
                    isIconOnly
                    size="sm"
                    variant="ghost"
                    aria-label={`${t("proxy.rules_delete")} ${rule.pattern}`}
                    onPress={() => handleDelete(rule)}
                  >
                    <Trash2 className="size-4" />
                  </Button>
                </div>
              </div>
            ))}
          </div>
        )}
      </SectionCard>

      <Dialog open={editing !== undefined} onOpenChange={(open) => !open && setEditing(undefined)}>
        <DialogContent className="max-w-lg p-5">
          <DialogHeader>
            <DialogTitle>
              {editing ? t("proxy.rules_edit_title") : t("proxy.rules_new_title")}
            </DialogTitle>
          </DialogHeader>

          <div className="mt-4 space-y-4">
            <div className="grid grid-cols-[52px_1fr] items-center gap-x-3 gap-y-1.5">
              <label className="text-sm text-foreground" htmlFor="proxy-rule-pattern">
                {t("proxy.rules_pattern")}
              </label>
              <Input
                id="proxy-rule-pattern"
                value={draft.pattern}
                onChange={(e) => setDraft({ ...draft, pattern: e.target.value })}
                placeholder="*.example.com"
                aria-label={t("proxy.rules_pattern")}
              />
              <p className="col-start-2 text-xs leading-relaxed text-muted-foreground">
                {t("proxy.rules_pattern_hint")}
              </p>
            </div>

            <div className="grid grid-cols-[52px_1fr] items-center gap-x-3">
              <span className="text-sm text-foreground">{t("proxy.rules_mode")}</span>
              <SegmentedControl
                className="justify-self-start"
                value={draft.mode}
                onValueChange={(value) => setDraft({ ...draft, mode: value as RuleMode })}
                options={modeOptions}
              />
            </div>

            {draft.mode !== "direct" && (
              <div className="grid grid-cols-[1fr_auto] items-center gap-x-3">
                <span className="text-sm text-foreground">
                  {t("proxy.rules_use_custom_proxy")}
                </span>
                <Switch
                  checked={draft.custom}
                  onCheckedChange={(checked) => setDraft({ ...draft, custom: checked })}
                  aria-label={t("proxy.rules_use_custom_proxy")}
                />
              </div>
            )}

            {draft.mode !== "direct" && draft.custom && (
              <div className="space-y-3 rounded-[var(--radius)] border border-border p-3">
                <SegmentedControl
                  value={draft.type}
                  onValueChange={(value) =>
                    setDraft({ ...draft, type: value === "socks5" ? "socks5" : "http" })
                  }
                  options={typeOptions}
                />
                <div className="grid grid-cols-[1fr_96px] gap-2">
                  <Input
                    value={draft.host}
                    onChange={(e) => setDraft({ ...draft, host: e.target.value })}
                    placeholder="127.0.0.1"
                    aria-label={t("settings.proxy_host")}
                  />
                  <Input
                    type="number"
                    value={draft.port || ""}
                    onChange={(e) =>
                      setDraft({ ...draft, port: parseInt(e.target.value, 10) || 0 })
                    }
                    placeholder="7890"
                    aria-label={t("settings.proxy_port")}
                  />
                </div>
                <div className="grid grid-cols-2 gap-2">
                  <Input
                    value={draft.username}
                    onChange={(e) => setDraft({ ...draft, username: e.target.value })}
                    placeholder={t("settings.proxy_username")}
                    aria-label={t("settings.proxy_username")}
                  />
                  <Input
                    type="password"
                    value={draft.password}
                    onChange={(e) => setDraft({ ...draft, password: e.target.value })}
                    placeholder={t("settings.proxy_password")}
                    aria-label={t("settings.proxy_password")}
                  />
                </div>
              </div>
            )}
          </div>

          <div className="mt-5 flex justify-end gap-2">
            <Button variant="ghost" onPress={() => setEditing(undefined)}>
              {t("proxy.rules_cancel")}
            </Button>
            <Button onPress={handleSave} isDisabled={!canSave || saving}>
              {t("proxy.rules_save")}
            </Button>
          </div>
        </DialogContent>
      </Dialog>
    </>
  );
}
