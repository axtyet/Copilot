import { useCallback, useEffect, useMemo, useState } from "react";
import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button, TextArea } from "@heroui/react";
import { useQueryClient } from "@tanstack/react-query";
import { cn } from "@/lib/utils";
import { showToast } from "@/stores/toast-store";
import { Select } from "@/components/ui/select";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { useSettingsDirty } from "@/stores/settings-dirty-store";
import {
  fetchPluginCredentials,
  fetchPluginSettings,
  invokePluginAction,
  savePluginCredential,
  savePluginSettings,
} from "./api";
import { normalizeSettings } from "./settings-schema";
import { URL_REWRITE_RESULT } from "./useFeedUrlRewrite";
import { SYNC_ADD_POLICY_QUERY_KEY } from "./syncSourceKeys";
import type { CredentialSiteLabels } from "./settings-schema";
import { CredentialField } from "./CredentialField";
import { ActionResultView, parseActionResult } from "./action-result";
import { QrLoginModal } from "./QrLoginModal";
import type {
  ActionResponse,
  PluginMeta,
  SettingsAction,
  SettingsField,
  SettingsGroup,
  SettingsSchema,
} from "./types";

/**
 * settings.schema 通用渲染器（契约 v2 §3.2 / §3.3 / §3.4）。
 *
 * 插件声明 `settings.schema` 后，设置页不再按旧 sections / credentialSites 拼表单，而是由这里
 * 按 groups（stack / tabs / collapse）、fields 全类型统一渲染，并把 schema 动作交给
 * action-result 按 ActionResponse 渲染结果。
 *
 * - 值容器是 `Record<string, string>`（与后端 GetSettings/PutSettings 逐字一致）；switch 用
 *   "true"/"false"，number 用字符串保存。
 * - 凭证字段（type=credential）不落插件设置，按站点走站点凭证库（fetchPluginCredentials /
 *   savePluginCredential），复用旧的「登录一次、多插件共享」语义。
 * - 脏状态 / 重置 / 离开确认走 useSettingsDirty（与旧组件同一套全局未保存提示）。
 * - 视觉对齐旧 `BarkNotifySection` / `PluginSectionForm`（lead 要求「截图与现在一致」）：
 *   单行 input、rounded-full 小按钮，不自造一套 HeroUI 主题皮肤。
 */
export interface SettingsSchemaFormProps {
  plugin: PluginMeta;
}

type Values = Record<string, string>;
type Credentials = Record<string, Record<string, string>>;

interface Snapshot {
  values: Values;
  credentials: Credentials;
}

function defaultOf(field: SettingsField): string {
  if (field.default === undefined) return "";
  if (typeof field.default === "boolean") return field.default ? "true" : "false";
  return String(field.default);
}

function isVisible(field: SettingsField, values: Values): boolean {
  const when = field.visibleWhen;
  if (!when) return true;
  const current = values[when.key] ?? "";
  if (when.eq !== undefined && current === when.eq) return true;
  if (when.in && when.in.includes(current)) return true;
  return false;
}

function cloneCredentials(input: Credentials): Credentials {
  const out: Credentials = {};
  for (const [site, fields] of Object.entries(input)) out[site] = { ...fields };
  return out;
}

/**
 * 宿主 hook 动作（`result: "urlRewrite"`）：由宿主在添加订阅等链路后台调用，
 * 不是给用户点的按钮，设置页不渲染按钮与结果。
 */
function isHostHookAction(action: SettingsAction): boolean {
  return action.result === URL_REWRITE_RESULT;
}

export function SettingsSchemaForm({ plugin }: SettingsSchemaFormProps) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();

  const schema = useMemo<SettingsSchema>(() => {
    const labels: CredentialSiteLabels = {
      groupTitle: (site) => t("plugins.schema_credential_group_title", { site }),
      fieldLabel: (site) => t("plugins.credential_cookie_label", { site }),
    };
    return normalizeSettings({
      schema: plugin.schema,
      sections: plugin.sections,
      credentialSites: plugin.credentialSites,
      credentialLabels: labels,
    });
  }, [plugin, t]);

  const [values, setValues] = useState<Values>({});
  const [credentials, setCredentials] = useState<Credentials>({});
  const [snapshot, setSnapshot] = useState<Snapshot>({ values: {}, credentials: {} });
  const [invalidKeys, setInvalidKeys] = useState<Set<string>>(new Set());
  const [saving, setSaving] = useState(false);
  const [actionResults, setActionResults] = useState<Record<string, ActionResponse>>({});
  const [runningAction, setRunningAction] = useState<string | null>(null);
  const [pendingAction, setPendingAction] = useState<SettingsAction | null>(null);
  // 扫码登录动作（qr 结果不占 actionResults 版面，改为宿主通用弹窗渲染，契约 v2 §4.4）
  const [qrAction, setQrAction] = useState<{
    action: SettingsAction;
    response: Extract<ActionResponse, { kind: "qr" }>;
  } | null>(null);

  // 载入设置 + 站点凭证，并补上 schema 缺省值。snapshot 作为「已保存」基线用于脏判断/重置。
  const load = useCallback(async () => {
    const defaults: Values = {};
    for (const group of schema.groups) {
      for (const field of group.fields ?? []) {
        if (field.type !== "credential" && field.default !== undefined) {
          defaults[field.key] = defaultOf(field);
        }
      }
    }
    let loaded: Values;
    let loadedCreds: Credentials;
    try {
      loaded = await fetchPluginSettings(plugin.id);
    } catch {
      loaded = {};
    }
    try {
      loadedCreds = await fetchPluginCredentials(plugin.id);
    } catch {
      loadedCreds = {};
    }
    const nextValues: Values = { ...defaults, ...loaded };
    const nextCreds = cloneCredentials(loadedCreds ?? {});
    setValues(nextValues);
    setCredentials(nextCreds);
    setSnapshot({ values: { ...nextValues }, credentials: cloneCredentials(nextCreds) });
  }, [plugin.id, schema]);

  useEffect(() => {
    void load();
  }, [load]);

  const dirty = useMemo(() => {
    if (JSON.stringify(values) !== JSON.stringify(snapshot.values)) return true;
    return JSON.stringify(credentials) !== JSON.stringify(snapshot.credentials);
  }, [values, credentials, snapshot]);

  const handleSave = useCallback(async (): Promise<boolean> => {
    // 必填校验（仅可见字段）
    const invalid = new Set<string>();
    for (const group of schema.groups) {
      for (const field of group.fields ?? []) {
        if (field.type === "credential" || field.type === "action" || field.type === "label" || field.type === "divider") {
          continue;
        }
        if (!field.required || !isVisible(field, values)) continue;
        if (!(values[field.key] ?? "").trim()) invalid.add(field.key);
      }
    }
    if (invalid.size > 0) {
      setInvalidKeys(invalid);
      showToast(t("plugins.schema_required_field"));
      return false;
    }
    setInvalidKeys(new Set());
    setSaving(true);
    try {
      await savePluginSettings(plugin.id, values);
      // 凭证字段按站点落库（与旧 CredentialSitesForm 同一接口）
      for (const [site, fields] of Object.entries(credentials)) {
        const before = snapshot.credentials[site];
        if (before && JSON.stringify(before) === JSON.stringify(fields)) continue;
        await savePluginCredential(plugin.id, site, fields);
      }
      setSnapshot({ values: { ...values }, credentials: cloneCredentials(credentials) });
      // 插件设置（含开关 / 凭证）变化会影响新增订阅路由策略，保存后失效策略缓存让新增页重拉。
      void queryClient.invalidateQueries({ queryKey: SYNC_ADD_POLICY_QUERY_KEY });
      showToast(t("plugins.settings_saved"));
      return true;
    } catch (error) {
      showToast(
        t("plugins.settings_save_failed") +
          (error instanceof Error ? `：${error.message}` : ""),
      );
      return false;
    } finally {
      setSaving(false);
    }
  }, [plugin.id, values, credentials, snapshot, schema, t]);

  const handleReset = useCallback(() => {
    setValues({ ...snapshot.values });
    setCredentials(cloneCredentials(snapshot.credentials));
    setInvalidKeys(new Set());
  }, [snapshot]);

  useSettingsDirty(plugin.id, dirty, plugin.name, () => {
    void handleSave();
  });

  const invalidate = useCallback(
    (names: string[] | undefined) => {
      for (const name of names ?? []) {
        const key = name === "feeds" || name === "entries" || name === "filters" || name === "views" || name === "decorations" ? name : null;
        if (key) void queryClient.invalidateQueries({ queryKey: [key] });
      }
    },
    [queryClient],
  );

  const runAction = useCallback(
    async (action: SettingsAction) => {
      // 旧行为：动作读的是已保存的 settings store，不是表单当前值。
      // 所以有未保存改动时先保存；保存失败（含必填校验不通过）就中止，不调动作。
      if (dirty) {
        const saved = await handleSave();
        if (!saved) return;
      }
      setRunningAction(action.id);
      try {
        const result = await invokePluginAction(plugin.id, action.id, {
          surface: "settings.section",
          selection: {},
          params: values,
        });
        if (result.message) showToast(result.message);
        invalidate(result.refresh);
        const parsed = parseActionResult(result);
        if (parsed.kind === "qr") {
          // qr 结果不占 actionResults 版面，改由宿主通用扫码弹窗渲染（契约 v2 §4.4，零站点适配）。
          setActionResults((prev) => {
            if (!(action.id in prev)) return prev;
            const next = { ...prev };
            delete next[action.id];
            return next;
          });
          setQrAction({ action, response: parsed });
        } else if (parsed.kind === "toast") {
          setActionResults((prev) => {
            const next = { ...prev };
            delete next[action.id];
            return next;
          });
        } else if (!(parsed.kind === "inline" && !result.kind && !result.message)) {
          setActionResults((prev) => ({ ...prev, [action.id]: parsed }));
        }
        // 清除凭证类动作（如「清除 Cookie」）：成功后把该站点在 schema 里声明的 credential 字段
        // 以空串写回，后端 SiteCredentialService.Set 遇空串会 Delete 掉，再重载一次让界面同步。
        // 放在动作成功之后执行；接口抛错由下面的 catch 显示错误，不静默。
        if (action.clearsCredential) {
          const site = action.clearsCredential;
          const keys = new Set<string>();
          for (const group of schema.groups) {
            for (const field of group.fields ?? []) {
              if (field.type === "credential" && field.site === site) {
                keys.add(field.field ?? field.key);
              }
            }
          }
          if (keys.size > 0) {
            const cleared: Record<string, string> = {};
            for (const key of keys) cleared[key] = "";
            await savePluginCredential(plugin.id, site, cleared);
          }
          await load();
        }
      } catch (error) {
        showToast(
          t("plugins.schema_action_failed", {
            reason: error instanceof Error ? error.message : String(error),
          }),
        );
      } finally {
        setRunningAction(null);
      }
    },
    [plugin.id, values, invalidate, t, dirty, handleSave, schema, load],
  );

  const triggerAction = useCallback(
    (action: SettingsAction) => {
      if (action.confirm) {
        setPendingAction(action);
        return;
      }
      void runAction(action);
    },
    [runAction],
  );

  const onSettled = useCallback(() => {
    void queryClient.invalidateQueries({ queryKey: ["feeds"] });
    void load();
  }, [queryClient, load]);

  const setValue = useCallback((key: string, value: string) => {
    setValues((prev) => ({ ...prev, [key]: value }));
  }, []);

  const setCredential = useCallback((site: string, field: string, value: string) => {
    setCredentials((prev) => ({ ...prev, [site]: { ...(prev[site] ?? {}), [field]: value } }));
  }, []);

  const renderField = (group: SettingsGroup, field: SettingsField, usedActions: Set<string>): ReactNode => {
    if (field.type === "divider") {
      return <hr key={`${group.id}-${field.key}-divider`} className="border-border/60" />;
    }
    if (field.type === "label") {
      return (
        <p key={`${group.id}-${field.key}-label`} className="text-xs text-muted-foreground">
          {field.label ?? field.key}
        </p>
      );
    }
    if (!isVisible(field, values)) return null;

    if (field.type === "action") {
      const action = (group.actions ?? []).find((item) => item.id === field.key || item.id === field.field);
      if (!action || isHostHookAction(action)) return null;
      usedActions.add(action.id);
      return (
        <div key={`${group.id}-${field.key}-action`} className="flex flex-wrap items-center gap-2 self-end">
          {actionButton(action)}
          {actionInlineResult(action)}
          {actionBlockResult(action)}
        </div>
      );
    }

    const id = `${group.id}-${field.key}`;
    const invalid = invalidKeys.has(field.key);
    const labelNode = field.label ? (
      <label htmlFor={id} className="block text-xs text-muted-foreground">
        {field.label}
        {field.required && (
          <span className="ml-0.5 text-destructive" aria-hidden="true">*</span>
        )}
      </label>
    ) : null;

    if (field.type === "credential") {
      const site = field.site ?? "";
      const fieldKey = field.field ?? field.key;
      return (
        <div key={id} className="space-y-1">
          <CredentialField
            label={field.label ?? fieldKey}
            value={credentials[site]?.[fieldKey] ?? ""}
            onChange={(value) => setCredential(site, fieldKey, value)}
            placeholder={field.placeholder}
            help={field.help}
            disabled={field.disabled}
            invalid={invalid}
            multiline={field.multiline}
            rows={field.rows}
          />
        </div>
      );
    }

    if (field.type === "switch") {
      return (
        <div key={id} className="flex items-center justify-between gap-2 py-1">
          <div className="min-w-0">
            {labelNode}
            {field.help && <p className="text-[11px] text-muted-foreground/70">{field.help}</p>}
          </div>
          <HeroSwitch
            isSelected={(values[field.key] ?? "false") === "true"}
            onChange={(next) => setValue(field.key, next ? "true" : "false")}
            isDisabled={field.disabled}
            aria-label={field.label ?? field.key}
          />
        </div>
      );
    }

    const control = (() => {
      if (field.type === "textarea") {
        return (
          <TextArea
            id={id}
            value={values[field.key] ?? ""}
            onChange={(event) => setValue(field.key, event.target.value)}
            placeholder={field.placeholder}
            disabled={field.disabled}
            rows={field.rows ?? 3}
            className={cn("w-full text-sm", invalid && "border-destructive")}
          />
        );
      }
      if (field.type === "select" || field.type === "radio") {
        return (
          <Select
            ariaLabel={field.label ?? field.key}
            value={values[field.key] ?? ""}
            onChange={(next) => setValue(field.key, next)}
            options={(field.options ?? []).map((option) => ({ value: option.value, label: option.label }))}
            placeholder={field.placeholder}
            disabled={field.disabled}
            className={cn(invalid && "rounded-md ring-2 ring-destructive/40")}
          />
        );
      }
      const inputType = field.type === "number" ? "number" : "text";
      return (
        <input
          id={id}
          type={inputType}
          value={values[field.key] ?? ""}
          onChange={(event) => setValue(field.key, event.target.value)}
          placeholder={field.placeholder}
          disabled={field.disabled}
          min={field.min}
          max={field.max}
          step={field.step}
          autoComplete="off"
          aria-invalid={invalid || undefined}
          className={cn(
            "w-full rounded-field border border-border bg-surface px-3 py-2 text-sm text-foreground outline-none transition-colors duration-200 focus:border-accent disabled:opacity-60",
            invalid && "border-destructive",
          )}
        />
      );
    })();

    return (
      <div key={id} className="space-y-1">
        {labelNode}
        {control}
        {field.help && <p className="text-[11px] text-muted-foreground/70">{field.help}</p>}
      </div>
    );
  };

  const actionButton = (action: SettingsAction): ReactNode => {
    const running = runningAction === action.id;
    const style = action.style ?? "secondary";
    const cls =
      style === "primary"
        ? "rounded-full bg-accent px-3.5 py-1.5 text-xs font-medium text-accent-foreground transition-opacity duration-200 disabled:opacity-50"
        : style === "danger"
          ? "rounded-full bg-destructive px-3.5 py-1.5 text-xs font-medium text-destructive-foreground transition-opacity duration-200 disabled:opacity-50"
          : style === "ghost"
            ? "rounded-full px-3.5 py-1.5 text-xs font-medium text-muted-foreground transition-colors duration-200 hover:bg-item-hover hover:text-foreground disabled:opacity-50"
            : "rounded-full border border-border px-3.5 py-1.5 text-xs font-medium transition-colors duration-200 hover:bg-item-hover disabled:opacity-50";
    return (
      <button
        key={action.id}
        type="button"
        onClick={() => triggerAction(action)}
        disabled={running || runningAction !== null}
        className={cls}
      >
        {running ? t("plugins.schema_action_running") : action.label ?? action.id}
      </button>
    );
  };

  const actionInlineResult = (action: SettingsAction): ReactNode => {
    const result = actionResults[action.id];
    // inline 结果（如 Bark「测试推送已发出」）与按钮同一行；
    // preview/review/dialog 等有版面的结果统一放到按钮行下方。
    return result?.kind === "inline" ? (
      <ActionResultView key={`${action.id}-inline`} plugin={plugin.id} response={result} onSettled={onSettled} />
    ) : null;
  };

  const actionBlockResult = (action: SettingsAction): ReactNode => {
    const result = actionResults[action.id];
    if (!result || result.kind === "inline") return null;
    return (
      <div key={`${action.id}-result`} className="w-full">
        <ActionResultView plugin={plugin.id} response={result} onSettled={onSettled} />
      </div>
    );
  };

  const saveButton = (
    <button
      type="button"
      onClick={() => void handleSave()}
      disabled={saving || !dirty}
      className="rounded-full bg-accent px-3.5 py-1.5 text-xs font-medium text-accent-foreground transition-opacity duration-200 disabled:opacity-50"
    >
      {saving ? t("plugins.schema_saving") : t("plugins.schema_save")}
    </button>
  );

  const renderGroupBody = (group: SettingsGroup): ReactNode => {
    const fields = group.fields ?? [];
    const usedActions = new Set<string>();
    const fieldNodes = fields.map((field) => renderField(group, field, usedActions));
    const actionNodes = (group.actions ?? [])
      .filter((action) => !usedActions.has(action.id) && !isHostHookAction(action))
      .map((action) => actionButton(action));
    const inlineResults = (group.actions ?? [])
      .filter((action) => !usedActions.has(action.id) && !isHostHookAction(action))
      .map((action) => actionInlineResult(action));
    const blockResults = (group.actions ?? [])
      .filter((action) => !usedActions.has(action.id) && !isHostHookAction(action))
      .map((action) => actionBlockResult(action));
    // 单组 schema 把 Save 放进组内 action 行最前（对齐旧 Bark/RSSHub/Bili 的按钮布局）；
    // 多组时 Save 仍留在底部，见下方底部按钮的 singleGroup 判断。
    const singleGroup = schema.groups.length === 1;
    const showActionRow = actionNodes.length > 0 || singleGroup;
    return (
      <div className="space-y-3">
        {group.description && <p className="text-xs text-muted-foreground">{group.description}</p>}
        {fieldNodes}
        {showActionRow && (
          <div className="flex flex-wrap items-center gap-2">
            {singleGroup && saveButton}
            {actionNodes}
            {inlineResults}
          </div>
        )}
        {blockResults}
      </div>
    );
  };

  const [activeTab, setActiveTab] = useState(0);
  const tabsLayout = schema.groups.length > 1 && schema.groups.some((group) => (group.layout ?? "stack") === "tabs");
  const collapseLayout = schema.groups.length > 0 && schema.groups.every((group) => group.layout === "collapse");

  return (
    <div className="space-y-4">
      {collapseLayout ? (
        schema.groups.map((group) => (
          <details key={group.id} className="rounded-lg border border-border/60 px-3.5 py-3" open>
            <summary className="cursor-pointer text-sm font-medium">{group.title}</summary>
            <div className="pt-3">{renderGroupBody(group)}</div>
          </details>
        ))
      ) : tabsLayout ? (
        <div className="space-y-3">
          <div className="flex flex-wrap gap-1.5">
            {schema.groups.map((group, index) => (
              <button
                key={group.id}
                type="button"
                onClick={() => setActiveTab(index)}
                className={cn(
                  "rounded-full px-3 py-1 text-xs font-medium transition-colors",
                  index === activeTab
                    ? "bg-accent text-accent-foreground"
                    : "border border-border text-muted-foreground hover:bg-item-hover",
                )}
              >
                {group.title}
              </button>
            ))}
          </div>
          {schema.groups[activeTab] && (
            <div className="rounded-lg border border-border/60 px-3.5 py-3">
              {renderGroupBody(schema.groups[activeTab]!)}
            </div>
          )}
        </div>
      ) : (
        schema.groups.map((group) => (
          <section key={group.id} className="space-y-3">
            {group.title && <div className="text-sm font-medium">{group.title}</div>}
            {renderGroupBody(group)}
          </section>
        ))
      )}

      {/* 多组 schema 才在底部放 Save/Reset；单组已把 Save 放进组内 action 行，Reset 不显示。 */}
      {schema.groups.length > 1 && (
        <div className="flex flex-wrap items-center gap-2">
          {saveButton}
          <button
            type="button"
            onClick={handleReset}
            disabled={saving || !dirty}
            className="rounded-full border border-border px-3.5 py-1.5 text-xs font-medium transition-colors duration-200 hover:bg-item-hover disabled:opacity-50"
          >
            {t("plugins.schema_reset")}
          </button>
        </div>
      )}

      {pendingAction && pendingAction.confirm && (
        <AlertDialog isOpen onOpenChange={(next) => !next && setPendingAction(null)}>
          <AlertDialog.Backdrop isDismissable isKeyboardDismissDisabled={false}>
            <AlertDialog.Container>
              <AlertDialog.Dialog className="max-w-md">
                <AlertDialog.Header>
                  <AlertDialog.Heading>
                    {pendingAction.confirm.danger
                      ? t("plugins.schema_dialog_danger")
                      : pendingAction.confirm.title}
                  </AlertDialog.Heading>
                </AlertDialog.Header>
                <AlertDialog.Body>
                  {pendingAction.confirm.body && (
                    <p className="text-sm text-muted-foreground">{pendingAction.confirm.body}</p>
                  )}
                </AlertDialog.Body>
                <AlertDialog.Footer>
                  <Button variant="ghost" onPress={() => setPendingAction(null)}>
                    {t("actions.cancel")}
                  </Button>
                  <Button
                    onPress={() => {
                      const action = pendingAction;
                      setPendingAction(null);
                      if (action) void runAction(action);
                    }}
                  >
                    {pendingAction.confirm.title}
                  </Button>
                </AlertDialog.Footer>
              </AlertDialog.Dialog>
            </AlertDialog.Container>
          </AlertDialog.Backdrop>
        </AlertDialog>
      )}

      {qrAction && (
        <QrLoginModal
          pluginId={plugin.id}
          image={qrAction.response.image}
          poll={qrAction.response.poll}
          statusMap={qrAction.response.statusMap}
          expiresAt={qrAction.response.expiresAt}
          onClose={() => setQrAction(null)}
          onSuccess={() => {
            setQrAction(null);
            void load();
          }}
          onRetry={() => {
            const action = qrAction.action;
            setQrAction(null);
            void runAction(action);
          }}
        />
      )}
    </div>
  );
}
