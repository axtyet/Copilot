import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from "react";
import { QueryClientContext } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Button, Chip, EmptyState, Skeleton, Tabs } from "@heroui/react";
import { Check, Copy, RefreshCw } from "lucide-react";
import { cn } from "@/lib/utils";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { useDeclarativeForm } from "./useDeclarativeForm";
import { copyToClipboard, showToast } from "@/stores/toast-store";
import { invokePluginAction } from "./api";
import { pluginLang, type ChipTone } from "./areas";
import {
  parsePanelSpec,
  type DeclarativeActionSpec,
  type FormFieldSpec,
  type FormSpec,
  type InfoGroupSpec,
  type InfoItemSpec,
  type PanelFormSection,
  type PanelInfoSection,
  type PanelListSection,
  type PanelRowSpec,
  type PanelSectionSpec,
  type PanelSpec,
  type PanelTabsSection,
} from "./declarative";
import {
  DeclarativeFields,
  DeclarativeSubmitButton,
  HostInlineError,
  HostLinkRow,
  type ResolveText,
} from "./DeclarativeUI";
import { PluginIcon, PluginIconProvider } from "./icons";
import { usePluginText } from "./useAreas";
import { applyPluginRefresh } from "./useInvokePluginAction";
import { dispatchPluginResultNavigate } from "./plugin-navigate-host";
import type { PluginInvokeResult, PluginSelection } from "./types";

/**
 * 声明式面板（`panel` = PanelSpec）的宿主渲染：
 *   - 设置 → 插件卡片里的授权区下方直接内嵌（整页只有设置抽屉一层滚动，没有 iframe / 独立滚动容器）；
 *   - 表单段：宿主 HeroUI Select / HeroSwitch / Input，提交后调插件动作并刷新整份面板；
 *   - 列表段：宿主卡片（标题/徽标/meta/链接/行内动作，两段式确认、骨架/空态/错误/刷新）。
 *
 * 所有动作都经 `invokePluginAction` 走宿主后端门禁；不传 HTML、不写插件 id 特判。
 */

const EMPTY_SELECTION: PluginSelection = {};

type PanelActionResultHandler = (result: PluginInvokeResult) => void;

/** 声明式面板内动作成功后把完整结果（refresh 等）交还外层宿主；无 Provider 时为空操作。 */
const PanelActionResultContext = createContext<PanelActionResultHandler | undefined>(undefined);

function usePanelActionResult(): PanelActionResultHandler {
  return useContext(PanelActionResultContext) ?? noopPanelActionResult;
}

function noopPanelActionResult(): void {}

function panelErrorMessage(error: unknown, fallback: string): string {
  const raw = error instanceof Error ? error.message : typeof error === "string" ? error : "";
  return raw.trim() || fallback;
}

function chipColor(tone: ChipTone | undefined): "default" | "accent" | "success" | "warning" | "danger" {
  switch (tone) {
    case "info":
      return "accent";
    case "success":
      return "success";
    case "warning":
      return "warning";
    case "danger":
      return "danger";
    default:
      return "default";
  }
}

function actionButtonVariant(style: DeclarativeActionSpec["style"]): "primary" | "secondary" | "ghost" | "danger" {
  switch (style) {
    case "primary":
      return "primary";
    case "danger":
      return "danger";
    case "ghost":
      return "ghost";
    default:
      return "secondary";
  }
}

/** 初始加载骨架：形状与表单 + 链接卡片接近，不造成布局跳动。 */
export function DeclarativePanelSkeleton() {
  return (
    <div className="space-y-5" data-slot="plugin-panel-skeleton" aria-busy="true">
      <div className="space-y-3">
        <Skeleton className="h-4 w-24 rounded" />
        <Skeleton className="h-3 w-40 rounded" />
        <Skeleton className="h-9 w-full rounded-lg" />
        <Skeleton className="h-9 w-full rounded-lg" />
        <Skeleton className="h-10 w-full rounded-lg" />
        <Skeleton className="h-9 w-28 rounded-lg" />
      </div>
      <div className="space-y-3">
        <Skeleton className="h-4 w-24 rounded" />
        <Skeleton className="h-28 w-full rounded-xl" />
        <Skeleton className="h-28 w-full rounded-xl" />
      </div>
    </div>
  );
}

function PanelFormSection({
  form,
  plugin,
  surface,
  selection,
  lang,
  resolve,
  onReload,
  onSubmitted,
}: {
  form: PanelFormSection;
  plugin: string;
  surface: string;
  selection: PluginSelection;
  lang: string;
  resolve: ResolveText;
  onReload: () => void;
  onSubmitted: () => void;
}) {
  const { t } = useTranslation();
  const notifyActionResult = usePanelActionResult();
  const state = useDeclarativeForm(form);
  const [busy, setBusy] = useState(false);
  const [submitError, setSubmitError] = useState<string | undefined>(undefined);

  const submit = useCallback(async () => {
    if (busy) return;
    const validation = state.validate(t("plugin_area.form.required"), resolve);
    if (!validation.ok) return;
    setBusy(true);
    setSubmitError(undefined);
    try {
      const submitSpec = form.submit;
      const result = await invokePluginAction(plugin, submitSpec.action, {
        surface: submitSpec.surface ?? surface,
        selection: submitSpec.surface && submitSpec.surface !== surface ? {} : selection,
        params: state.params(),
        lang,
      });
      notifyActionResult(result);
      if (result.message) showToast(result.message);
      setBusy(false);
      onSubmitted();
      onReload();
    } catch (error) {
      setSubmitError(panelErrorMessage(error, t("plugin_area.error.generic")));
      setBusy(false);
    }
  }, [busy, form.submit, lang, notifyActionResult, onReload, onSubmitted, plugin, resolve, selection, state, surface, t]);

  const title = form.title !== undefined ? resolve(form.title) : "";
  const description = form.description !== undefined ? resolve(form.description) : "";
  const submitLabel = form.submit.label !== undefined ? resolve(form.submit.label) : t("plugin_area.form.submit");

  return (
    <section className="space-y-3" data-slot="plugin-panel-form">
      {(title || description) && (
        <div className="space-y-0.5">
          {title && <h3 className="text-sm font-medium text-foreground">{title}</h3>}
          {description && <p className="text-xs leading-relaxed text-muted-foreground">{description}</p>}
        </div>
      )}
      <DeclarativeFields
        fields={form.fields}
        values={state.values}
        fieldErrors={state.fieldErrors}
        invalid={state.invalid}
        disabled={busy}
        resolve={resolve}
        onChange={state.changeField}
      />
      {state.formError && <HostInlineError message={state.formError} />}
      {submitError && (
        <HostInlineError message={submitError} onRetry={() => void submit()} retryLabel={t("plugin_area.retry")} />
      )}
      <div className="flex flex-wrap items-center justify-end gap-2 pt-0.5">
        <DeclarativeSubmitButton
          label={submitLabel}
          icon={form.submit.icon}
          style={form.submit.style === "danger" || form.submit.style === "secondary" ? form.submit.style : "primary"}
          pending={busy}
          pendingLabel={t("plugin_area.form.submitting")}
          onPress={() => void submit()}
        />
      </div>
    </section>
  );
}

function PanelRowCard({
  row,
  plugin,
  surface,
  selection,
  lang,
  resolve,
  onReload,
}: {
  row: PanelRowSpec;
  plugin: string;
  surface: string;
  selection: PluginSelection;
  lang: string;
  resolve: ResolveText;
  onReload: () => void;
}) {
  const { t } = useTranslation();
  const notifyActionResult = usePanelActionResult();
  const [pendingKey, setPendingKey] = useState<string | null>(null);
  const [confirmKey, setConfirmKey] = useState<string | null>(null);
  const [rowError, setRowError] = useState<{ key: string; message: string } | null>(null);

  const runAction = useCallback(
    async (action: DeclarativeActionSpec) => {
      if (pendingKey) return;
      const id = action.id ?? action.action;
      const key = `${row.key}:${id}`;
      setPendingKey(key);
      setRowError(null);
      try {
        const result = await invokePluginAction(plugin, action.action, {
          surface: action.surface ?? surface,
          selection: action.surface && action.surface !== surface ? {} : selection,
          params: action.params,
          lang,
        });
        notifyActionResult(result);
        if (result.message) showToast(result.message);
        setConfirmKey(null);
        setPendingKey(null);
        onReload();
      } catch (error) {
        setPendingKey(null);
        setRowError({ key, message: panelErrorMessage(error, t("plugin_area.error.generic")) });
      }
    },
    [lang, notifyActionResult, onReload, pendingKey, plugin, row.key, selection, surface, t],
  );

  return (
    <li
      className="space-y-3 rounded-xl border border-border/60 bg-background px-3.5 py-3"
      data-slot="plugin-panel-row"
      data-row-key={row.key}
    >
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="min-w-0 flex-1 space-y-1">
          <div className="flex min-w-0 flex-wrap items-center gap-1.5">
            <span className="min-w-0 break-words text-sm font-medium text-foreground">
              {resolve(row.title)}
            </span>
            {row.badges.map((badge, index) => (
              <Chip key={`${index}-${resolve(badge.label)}`} size="sm" variant="soft" color={chipColor(badge.tone)}>
                {resolve(badge.label)}
              </Chip>
            ))}
          </div>
          {row.meta.length > 0 && (
            <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground">
              {row.meta.map((item, index) => (
                <span key={index}>{resolve(item)}</span>
              ))}
            </div>
          )}
        </div>
      </div>

      {row.links.length > 0 && (
        <div className="space-y-2.5 border-t border-border/40 pt-2.5">
          {row.links.map((link, index) => (
            <HostLinkRow key={`${index}-${link.url}`} item={link} resolve={resolve} />
          ))}
        </div>
      )}

      {row.actions.length > 0 && (
        <div className="space-y-2 border-t border-border/40 pt-2.5">
          <div className="flex flex-wrap items-center gap-2">
            {row.actions.map((action) => {
              const id = action.id ?? action.action;
              const key = `${row.key}:${id}`;
              const busy = pendingKey === key;
              return (
                <Button
                  key={id}
                  size="sm"
                  variant={actionButtonVariant(action.style)}
                  className="h-9 shrink-0 gap-1.5 px-3 text-xs"
                  isDisabled={pendingKey !== null || action.disabled === true}
                  isPending={busy}
                  onPress={() => {
                    if (action.disabled === true) return;
                    setRowError(null);
                    if (action.confirm !== undefined) setConfirmKey(key);
                    else void runAction(action);
                  }}
                >
                  {!busy && action.icon && <PluginIcon name={action.icon} className="size-3.5" />}
                  {action.label !== undefined ? resolve(action.label) : action.action}
                </Button>
              );
            })}
          </div>

          {row.actions.map((action) => {
            const id = action.id ?? action.action;
            const key = `${row.key}:${id}`;
            if (confirmKey !== key || action.confirm === undefined) return null;
            const busy = pendingKey === key;
            return (
              <div
                key={`confirm-${id}`}
                className="flex flex-col gap-2.5 rounded-lg border border-destructive/20 bg-destructive/5 px-3 py-2.5 sm:flex-row sm:items-center sm:justify-between"
                data-slot="plugin-panel-confirm"
              >
                <p className="min-w-0 flex-1 text-xs leading-relaxed text-foreground">
                  {resolve(action.confirm)}
                </p>
                <div className="flex shrink-0 flex-wrap items-center justify-end gap-2">
                  <Button
                    size="sm"
                    variant="ghost"
                    className="h-8 px-2.5 text-xs"
                    isDisabled={busy}
                    onPress={() => setConfirmKey(null)}
                  >
                    {action.cancelLabel !== undefined ? resolve(action.cancelLabel) : t("plugin_area.confirm.cancel")}
                  </Button>
                  <Button
                    size="sm"
                    variant={action.style === "danger" ? "danger" : "primary"}
                    className="h-8 px-3 text-xs"
                    isDisabled={pendingKey !== null}
                    isPending={busy}
                    onPress={() => void runAction(action)}
                  >
                    {action.confirmLabel !== undefined ? resolve(action.confirmLabel) : t("plugin_area.confirm.ok")}
                  </Button>
                </div>
              </div>
            );
          })}

          {rowError && <HostInlineError message={rowError.message} />}
        </div>
      )}
    </li>
  );
}

function InfoValueRow({
  item,
  resolve,
}: {
  item: InfoItemSpec;
  resolve: ResolveText;
}) {
  const { t } = useTranslation();
  const [copied, setCopied] = useState(false);
  const timer = useRef<number | undefined>(undefined);
  useEffect(
    () => () => {
      if (timer.current !== undefined) window.clearTimeout(timer.current);
    },
    [],
  );
  const label = resolve(item.label);
  const hint = item.hint !== undefined ? resolve(item.hint) : "";
  const copy = () => {
    void copyToClipboard(item.value, t("plugin_area.info.copied_toast"), t("actions.copy_failed")).then((ok) => {
      if (!ok) return;
      setCopied(true);
      if (timer.current !== undefined) window.clearTimeout(timer.current);
      timer.current = window.setTimeout(() => setCopied(false), 1600);
    });
  };
  return (
    <div
      className="flex flex-col gap-1.5 py-2.5 first:pt-0.5 last:pb-0.5 sm:flex-row sm:items-center sm:justify-between sm:gap-4"
      data-slot="plugin-info-item"
      data-item-key={item.key}
    >
      <div className="min-w-0 space-y-0.5 sm:max-w-[38%]">
        <dt className="text-xs font-medium text-muted-foreground">{label}</dt>
        {hint && <p className="text-[11px] leading-relaxed text-muted-foreground/80">{hint}</p>}
      </div>
      <dd className="flex min-w-0 items-start gap-2 sm:flex-1 sm:items-center sm:justify-end">
        <span
          className={cn(
            "min-w-0 flex-1 break-all text-xs leading-5 text-foreground sm:flex-none sm:text-right",
            item.mono && "font-mono tabular-nums",
          )}
        >
          {item.value}
        </span>
        {item.copyable && (
          <Button
            size="sm"
            variant="ghost"
            className="h-10 shrink-0 gap-1.5 px-2.5 text-xs sm:h-8"
            aria-label={t("plugin_area.info.copy_aria", { label })}
            onPress={copy}
          >
            {copied ? <Check className="size-3.5" aria-hidden="true" /> : <Copy className="size-3.5" aria-hidden="true" />}
            <span>{copied ? t("plugin_area.info.copied") : t("plugin_area.info.copy")}</span>
          </Button>
        )}
      </dd>
    </div>
  );
}

function PanelInfoGroupFields({
  fields,
  submit,
  plugin,
  surface,
  selection,
  lang,
  resolve,
  onReload,
  footer,
}: {
  fields: FormFieldSpec[];
  submit: DeclarativeActionSpec;
  plugin: string;
  surface: string;
  selection: PluginSelection;
  lang: string;
  resolve: ResolveText;
  onReload: () => void;
  footer?: (controls: { submitButton: ReactNode; busy: boolean }) => ReactNode;
}) {
  const { t } = useTranslation();
  const notifyActionResult = usePanelActionResult();
  const form = useMemo<FormSpec>(() => ({ fields, submit }), [fields, submit]);
  const state = useDeclarativeForm(form);
  const [busy, setBusy] = useState(false);
  const [submitError, setSubmitError] = useState<string | undefined>(undefined);

  const save = useCallback(async () => {
    if (busy) return;
    const validation = state.validate(t("plugin_area.form.required"), resolve);
    if (!validation.ok) return;
    setBusy(true);
    setSubmitError(undefined);
    try {
      const result = await invokePluginAction(plugin, submit.action, {
        surface: submit.surface ?? surface,
        selection: submit.surface && submit.surface !== surface ? {} : selection,
        params: state.params(),
        lang,
      });
      notifyActionResult(result);
      if (result.message) showToast(result.message);
      setBusy(false);
      onReload();
    } catch (error) {
      setSubmitError(panelErrorMessage(error, t("plugin_area.error.generic")));
      setBusy(false);
    }
  }, [busy, lang, notifyActionResult, onReload, plugin, resolve, selection, state, submit, surface, t]);

  const submitLabel = submit.label !== undefined ? resolve(submit.label) : t("plugin_area.form.submit");
  const submitButton = (
    <DeclarativeSubmitButton
      label={submitLabel}
      icon={submit.icon}
      style={submit.style === "danger" || submit.style === "secondary" ? submit.style : "primary"}
      pending={busy}
      pendingLabel={t("plugin_area.form.submitting")}
      onPress={() => void save()}
    />
  );

  return (
    <div className="space-y-3 border-t border-border/40 pt-3" data-slot="plugin-info-fields">
      <DeclarativeFields
        fields={fields}
        values={state.values}
        fieldErrors={state.fieldErrors}
        invalid={state.invalid}
        disabled={busy}
        resolve={resolve}
        onChange={state.changeField}
      />
      {state.formError && <HostInlineError message={state.formError} />}
      {submitError && (
        <HostInlineError message={submitError} onRetry={() => void save()} retryLabel={t("plugin_area.retry")} />
      )}
      {footer ? footer({ submitButton, busy }) : <div className="flex justify-end">{submitButton}</div>}
    </div>
  );
}

function PanelInfoGroupView({
  group,
  groupIndex,
  plugin,
  surface,
  selection,
  lang,
  resolve,
  onReload,
}: {
  group: InfoGroupSpec;
  groupIndex: number;
  plugin: string;
  surface: string;
  selection: PluginSelection;
  lang: string;
  resolve: ResolveText;
  onReload: () => void;
}) {
  const { t } = useTranslation();
  const notifyActionResult = usePanelActionResult();
  const [pendingKey, setPendingKey] = useState<string | null>(null);
  const [confirmKey, setConfirmKey] = useState<string | null>(null);
  const [error, setError] = useState<string | undefined>(undefined);
  const expanded = group.toggle ? group.toggle.checked : true;
  const hasFields = Boolean(group.fields && group.fields.length > 0 && group.submit);
  const fieldsSignature = useMemo(
    () => JSON.stringify((group.fields ?? []).map((field) => [field.key, field.defaultValue])),
    [group.fields],
  );

  const runAction = useCallback(
    async (action: DeclarativeActionSpec, extraParams?: Record<string, unknown>, pendingId?: string) => {
      if (pendingKey) return;
      const id = pendingId ?? action.id ?? action.action;
      setPendingKey(id);
      setError(undefined);
      try {
        const params = extraParams ? { ...(action.params ?? {}), ...extraParams } : action.params;
        const result = await invokePluginAction(plugin, action.action, {
          surface: action.surface ?? surface,
          selection: action.surface && action.surface !== surface ? {} : selection,
          params,
          lang,
        });
        notifyActionResult(result);
        if (result.message) showToast(result.message);
        setConfirmKey(null);
        setPendingKey(null);
        onReload();
      } catch (err) {
        setPendingKey(null);
        setConfirmKey(null);
        setError(panelErrorMessage(err, t("plugin_area.error.generic")));
      }
    },
    [lang, notifyActionResult, onReload, pendingKey, plugin, selection, surface, t],
  );

  const toggle = group.toggle;
  const toggleLabel = toggle
    ? resolve(toggle.label !== undefined ? toggle.label : group.title)
    : "";
  const title = resolve(group.title);

  const renderGroupActions = (busyFromFields = false, trailing?: ReactNode) => {
    if (group.actions.length === 0 && !trailing) return null;
    const actionsDisabled = pendingKey !== null || busyFromFields;
    return (
      <div className="space-y-2">
        <div className={cn("flex flex-wrap items-center gap-2", trailing && "justify-between")}>
          {group.actions.length > 0 && (
            <div className="flex flex-wrap items-center gap-2">
              {group.actions.map((action) => {
                const key = `group:${group.key ?? groupIndex}:${action.id ?? action.action}`;
                const busy = pendingKey === key;
                return (
                  <Button
                    key={key}
                    size="sm"
                    variant={actionButtonVariant(action.style)}
                    className="h-9 shrink-0 gap-1.5 px-3 text-xs"
                    isDisabled={actionsDisabled}
                    isPending={busy}
                    onPress={() => {
                      setError(undefined);
                      if (action.confirm !== undefined) setConfirmKey(key);
                      else void runAction(action, undefined, key);
                    }}
                  >
                    {!busy && action.icon && <PluginIcon name={action.icon} className="size-3.5" />}
                    {action.label !== undefined ? resolve(action.label) : action.action}
                  </Button>
                );
              })}
            </div>
          )}
          {trailing}
        </div>
        {group.actions.map((action) => {
          const key = `group:${group.key ?? groupIndex}:${action.id ?? action.action}`;
          if (confirmKey !== key || action.confirm === undefined) return null;
          const busy = pendingKey === key;
          return (
            <div
              key={`confirm-${key}`}
              className="flex flex-col gap-2.5 rounded-lg border border-destructive/20 bg-destructive/5 px-3 py-2.5 sm:flex-row sm:items-center sm:justify-between"
              data-slot="plugin-panel-confirm"
            >
              <p className="min-w-0 flex-1 text-xs leading-relaxed text-foreground">
                {resolve(action.confirm)}
              </p>
              <div className="flex shrink-0 flex-wrap items-center justify-end gap-2">
                <Button
                  size="sm"
                  variant="ghost"
                  className="h-9 px-2.5 text-xs sm:h-8"
                  isDisabled={busy}
                  onPress={() => setConfirmKey(null)}
                >
                  {action.cancelLabel !== undefined
                    ? resolve(action.cancelLabel)
                    : t("plugin_area.confirm.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant={action.style === "danger" ? "danger" : "primary"}
                  className="h-9 px-3 text-xs sm:h-8"
                  isDisabled={actionsDisabled}
                  isPending={busy}
                  onPress={() => void runAction(action, undefined, key)}
                >
                  {action.confirmLabel !== undefined
                    ? resolve(action.confirmLabel)
                    : t("plugin_area.confirm.ok")}
                </Button>
              </div>
            </div>
          );
        })}
      </div>
    );
  };

  return (
    <div
      className="space-y-2.5 py-3 first:pt-2.5 last:pb-2.5"
      data-slot="plugin-info-group"
      data-group-key={group.key}
      data-collapsed={expanded ? "false" : "true"}
    >
      <div className="flex min-w-0 items-center justify-between gap-3">
        <div className="flex min-w-0 flex-wrap items-center gap-1.5">
          <h4 className="min-w-0 break-words text-sm font-medium text-foreground">{title}</h4>
          {group.badges.map((badge, index) => (
            <Chip key={`${groupIndex}-${index}-${resolve(badge.label)}`} size="sm" variant="soft" color={chipColor(badge.tone)}>
              {resolve(badge.label)}
            </Chip>
          ))}
        </div>
        {toggle && (
          <div className="flex shrink-0 items-center" data-slot="plugin-info-group-toggle">
            <HeroSwitch
              isSelected={toggle.checked}
              isDisabled={pendingKey !== null}
              aria-label={toggleLabel}
              onChange={(next) => {
                void runAction(toggle.action, { [toggle.key]: next }, "__toggle__");
              }}
            />
          </div>
        )}
      </div>
      {error && <HostInlineError message={error} />}
      {expanded && (
        <>
          {group.description !== undefined && (
            <p className="text-xs leading-relaxed text-muted-foreground">{resolve(group.description)}</p>
          )}
          {group.items.length > 0 && (
            <dl className="divide-y divide-border/30">
              {group.items.map((item, itemIndex) => (
                <InfoValueRow key={item.key ?? `item-${itemIndex}`} item={item} resolve={resolve} />
              ))}
            </dl>
          )}
          {hasFields && group.submit ? (
            <PanelInfoGroupFields
              key={`fields-${fieldsSignature}`}
              fields={group.fields ?? []}
              submit={group.submit}
              plugin={plugin}
              surface={surface}
              selection={selection}
              lang={lang}
              resolve={resolve}
              onReload={onReload}
              footer={({ submitButton, busy }) => renderGroupActions(busy, submitButton)}
            />
          ) : (
            group.actions.length > 0 && (
              <div className="border-t border-border/40 pt-2.5">{renderGroupActions(false)}</div>
            )
          )}
        </>
      )}
    </div>
  );
}

function PanelInfoSectionView({
  info,
  plugin,
  surface,
  selection,
  lang,
  resolve,
  onReload,
}: {
  info: PanelInfoSection;
  plugin: string;
  surface: string;
  selection: PluginSelection;
  lang: string;
  resolve: ResolveText;
  onReload: () => void;
}) {
  const { t } = useTranslation();
  const notifyActionResult = usePanelActionResult();
  const [pendingKey, setPendingKey] = useState<string | null>(null);
  const [confirmKey, setConfirmKey] = useState<string | null>(null);
  const [error, setError] = useState<string | undefined>(undefined);

  const runAction = useCallback(
    async (action: DeclarativeActionSpec) => {
      if (pendingKey) return;
      const key = action.id ?? action.action;
      setPendingKey(key);
      setError(undefined);
      try {
        const result = await invokePluginAction(plugin, action.action, {
          surface: action.surface ?? surface,
          selection: action.surface && action.surface !== surface ? {} : selection,
          params: action.params,
          lang,
        });
        notifyActionResult(result);
        if (result.message) showToast(result.message);
        setConfirmKey(null);
        setPendingKey(null);
        onReload();
      } catch (err) {
        setPendingKey(null);
        setError(panelErrorMessage(err, t("plugin_area.error.generic")));
      }
    },
    [lang, notifyActionResult, onReload, pendingKey, plugin, selection, surface, t],
  );

  const title = info.title !== undefined ? resolve(info.title) : "";
  const description = info.description !== undefined ? resolve(info.description) : "";

  return (
    <section className="space-y-3" data-slot="plugin-panel-info">
      {(title || description) && (
        <div className="space-y-0.5">
          {title && <h3 className="text-sm font-medium text-foreground">{title}</h3>}
          {description && <p className="text-xs leading-relaxed text-muted-foreground">{description}</p>}
        </div>
      )}
      <div className="divide-y divide-border/40 border-y border-border/40" data-slot="plugin-info-groups">
        {info.groups.map((group, groupIndex) => (
          <PanelInfoGroupView
            key={group.key ?? `group-${groupIndex}`}
            group={group}
            groupIndex={groupIndex}
            plugin={plugin}
            surface={surface}
            selection={selection}
            lang={lang}
            resolve={resolve}
            onReload={onReload}
          />
        ))}
      </div>

      {info.actions.length > 0 && (
        <div className="space-y-2">
          <div className="flex flex-wrap items-center justify-end gap-2">
            {info.actions.map((action) => {
              const key = action.id ?? action.action;
              const busy = pendingKey === key;
              return (
                <Button
                  key={key}
                  size="sm"
                  variant={actionButtonVariant(action.style)}
                  className="h-10 shrink-0 gap-1.5 px-3 text-xs sm:h-9"
                  isDisabled={pendingKey !== null}
                  isPending={busy}
                  onPress={() => {
                    setError(undefined);
                    if (action.confirm !== undefined) setConfirmKey(key);
                    else void runAction(action);
                  }}
                >
                  {!busy && action.icon && <PluginIcon name={action.icon} className="size-3.5" />}
                  {action.label !== undefined ? resolve(action.label) : action.action}
                </Button>
              );
            })}
          </div>

          {info.actions.map((action) => {
            const key = action.id ?? action.action;
            if (confirmKey !== key || action.confirm === undefined) return null;
            const busy = pendingKey === key;
            return (
              <div
                key={`confirm-${key}`}
                className="flex flex-col gap-2.5 rounded-lg border border-destructive/20 bg-destructive/5 px-3 py-2.5 sm:flex-row sm:items-center sm:justify-between"
                data-slot="plugin-panel-confirm"
              >
                <p className="min-w-0 flex-1 text-xs leading-relaxed text-foreground">{resolve(action.confirm)}</p>
                <div className="flex shrink-0 flex-wrap items-center justify-end gap-2">
                  <Button
                    size="sm"
                    variant="ghost"
                    className="h-9 px-2.5 text-xs sm:h-8"
                    isDisabled={busy}
                    onPress={() => setConfirmKey(null)}
                  >
                    {action.cancelLabel !== undefined ? resolve(action.cancelLabel) : t("plugin_area.confirm.cancel")}
                  </Button>
                  <Button
                    size="sm"
                    variant={action.style === "danger" ? "danger" : "primary"}
                    className="h-9 px-3 text-xs sm:h-8"
                    isDisabled={pendingKey !== null}
                    isPending={busy}
                    onPress={() => void runAction(action)}
                  >
                    {action.confirmLabel !== undefined ? resolve(action.confirmLabel) : t("plugin_area.confirm.ok")}
                  </Button>
                </div>
              </div>
            );
          })}

          {error && <HostInlineError message={error} />}
        </div>
      )}
    </section>
  );
}

function PanelLinkListSection({
  list,
  plugin,
  surface,
  selection,
  lang,
  resolve,
  reloading,
  onReload,
}: {
  list: PanelListSection;
  plugin: string;
  surface: string;
  selection: PluginSelection;
  lang: string;
  resolve: ResolveText;
  reloading: boolean;
  onReload: () => void;
}) {
  const { t } = useTranslation();
  const title = list.title !== undefined ? resolve(list.title) : "";
  const count = list.count !== undefined ? resolve(list.count) : "";
  const emptyTitle = list.emptyTitle !== undefined ? resolve(list.emptyTitle) : t("plugin_area.panel.empty_title");
  const emptyDescription =
    list.emptyDescription !== undefined ? resolve(list.emptyDescription) : undefined;

  return (
    <section className="space-y-3" data-slot="plugin-panel-list">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex min-w-0 flex-wrap items-baseline gap-x-2 gap-y-0.5">
          {title && <h3 className="text-sm font-medium text-foreground">{title}</h3>}
          {count && <span className="text-xs text-muted-foreground">{count}</span>}
        </div>
        <Button
          size="sm"
          variant="ghost"
          className="h-8 shrink-0 gap-1.5 px-2.5 text-xs"
          isDisabled={reloading}
          aria-label={t("plugin_area.panel.refresh")}
          onPress={onReload}
        >
          <RefreshCw className={cn("size-3.5", reloading && "animate-spin")} aria-hidden="true" />
          {t("plugin_area.panel.refresh")}
        </Button>
      </div>
      {list.rows.length === 0 ? (
        <EmptyState data-slot="plugin-panel-empty">
          <div className="flex flex-col items-center gap-1 px-4 py-7 text-center">
            <p className="text-sm font-medium text-foreground">{emptyTitle}</p>
            {emptyDescription && (
              <p className="max-w-sm text-xs leading-relaxed text-muted-foreground">{emptyDescription}</p>
            )}
          </div>
        </EmptyState>
      ) : (
        <ul className="space-y-2.5">
          {list.rows.map((row) => (
            <PanelRowCard
              key={row.key}
              row={row}
              plugin={plugin}
              surface={surface}
              selection={selection}
              lang={lang}
              resolve={resolve}
              onReload={onReload}
            />
          ))}
        </ul>
      )}
    </section>
  );
}

function PanelTabsSectionView({
  tabs,
  plugin,
  surface,
  selection,
  lang,
  resolve,
  formVersion,
  reloading,
  onReload,
  onSubmitted,
}: {
  tabs: PanelTabsSection;
  plugin: string;
  surface: string;
  selection: PluginSelection;
  lang: string;
  resolve: ResolveText;
  formVersion: number;
  reloading: boolean;
  onReload: () => void;
  onSubmitted: () => void;
}) {
  const { t } = useTranslation();
  const [selectedKey, setSelectedKey] = useState(() => tabs.tabs[0]?.key ?? "");
  const activeKey = tabs.tabs.some((tab) => tab.key === selectedKey) ? selectedKey : (tabs.tabs[0]?.key ?? "");
  const title = tabs.title !== undefined ? resolve(tabs.title) : "";
  const description = tabs.description !== undefined ? resolve(tabs.description) : "";

  return (
    <section className="space-y-2" data-slot="plugin-panel-tabs">
      {(title || description) && (
        <div className="space-y-0.5">
          {title && <h3 className="text-sm font-medium text-foreground">{title}</h3>}
          {description && <p className="text-xs leading-relaxed text-muted-foreground">{description}</p>}
        </div>
      )}
      <Tabs.Root
        selectedKey={activeKey}
        onSelectionChange={(key) => setSelectedKey(String(key))}
        className="w-full"
      >
        <Tabs.ListContainer className="w-full">
          <Tabs.List className="w-full" aria-label={title || t("plugin_area.tabs.aria_label")}>
            {tabs.tabs.map((tab) => (
              <Tabs.Tab
                key={tab.key}
                id={tab.key}
                className="h-9 flex-1 justify-center whitespace-nowrap text-xs data-[selected=true]:bg-card data-[selected=true]:font-medium data-[selected=true]:text-foreground data-[selected=true]:shadow-sm"
              >
                {resolve(tab.title)}
              </Tabs.Tab>
            ))}
          </Tabs.List>
        </Tabs.ListContainer>
        {tabs.tabs.map((tab) => (
          <Tabs.Panel key={tab.key} id={tab.key} className="pt-2.5 data-[inert=true]:hidden" shouldForceMount>
            <div className="space-y-3" data-slot="plugin-tab-panel" data-tab-key={tab.key}>
              {tab.sections.map((section, index) => (
                <PanelSectionView
                  key={`${tab.key}-section-${index}`}
                  section={section}
                  index={index}
                  plugin={plugin}
                  surface={surface}
                  selection={selection}
                  lang={lang}
                  resolve={resolve}
                  formVersion={formVersion}
                  reloading={reloading}
                  onReload={onReload}
                  onSubmitted={onSubmitted}
                />
              ))}
            </div>
          </Tabs.Panel>
        ))}
      </Tabs.Root>
    </section>
  );
}

function PanelSectionView({
  section,
  index,
  plugin,
  surface,
  selection,
  lang,
  resolve,
  formVersion,
  reloading,
  onReload,
  onSubmitted,
}: {
  section: PanelSectionSpec;
  index: number;
  plugin: string;
  surface: string;
  selection: PluginSelection;
  lang: string;
  resolve: ResolveText;
  formVersion: number;
  reloading: boolean;
  onReload: () => void;
  onSubmitted: () => void;
}) {
  if (section.type === "form") {
    return (
      <PanelFormSection
        key={`form-${index}-${formVersion}`}
        form={section}
        plugin={plugin}
        surface={surface}
        selection={selection}
        lang={lang}
        resolve={resolve}
        onReload={onReload}
        onSubmitted={onSubmitted}
      />
    );
  }
  if (section.type === "info") {
    return (
      <PanelInfoSectionView
        key={`info-${index}`}
        info={section}
        plugin={plugin}
        surface={surface}
        selection={selection}
        lang={lang}
        resolve={resolve}
        onReload={onReload}
      />
    );
  }
  if (section.type === "tabs") {
    return (
      <PanelTabsSectionView
        key={`tabs-${index}`}
        tabs={section}
        plugin={plugin}
        surface={surface}
        selection={selection}
        lang={lang}
        resolve={resolve}
        formVersion={formVersion}
        reloading={reloading}
        onReload={onReload}
        onSubmitted={onSubmitted}
      />
    );
  }
  return (
    <PanelLinkListSection
      key={`list-${index}`}
      list={section}
      plugin={plugin}
      surface={surface}
      selection={selection}
      lang={lang}
      resolve={resolve}
      reloading={reloading}
      onReload={onReload}
    />
  );
}

/** 纯展示：组内表单/列表；不负责拉取整份 PanelSpec（由外层 loader 包）。 */
export function DeclarativePanel({
  spec,
  plugin,
  surface,
  selection,
  lang,
  resolve,
  formVersion = 0,
  reloading = false,
  reloadError,
  onReload,
  onSubmitted,
  onActionResult,
}: {
  spec: PanelSpec;
  plugin: string;
  surface: string;
  selection: PluginSelection;
  lang: string;
  resolve: ResolveText;
  formVersion?: number;
  reloading?: boolean;
  reloadError?: string;
  onReload: () => void;
  onSubmitted: () => void;
  onActionResult?: PanelActionResultHandler;
}) {
  const { t } = useTranslation();
  return (
    <PanelActionResultContext.Provider value={onActionResult}>
      <PluginIconProvider pluginId={plugin}>
      <div className="space-y-5" data-slot="plugin-declarative-panel">
      {reloadError && (
        <HostInlineError
          message={reloadError}
          onRetry={onReload}
          retryLabel={t("plugin_area.retry")}
        />
      )}
      {spec.sections.map((section, index) => (
        <PanelSectionView
          key={`section-${index}`}
          section={section}
          index={index}
          plugin={plugin}
          surface={surface}
          selection={selection}
          lang={lang}
          resolve={resolve}
          formVersion={formVersion}
          reloading={reloading}
          onReload={onReload}
          onSubmitted={onSubmitted}
        />
      ))}
      </div>
      </PluginIconProvider>
    </PanelActionResultContext.Provider>
  );
}

/**
 * 设置卡片内的宿主声明式面板：进挂载时调插件 `loadAction` 拉 PanelSpec，写操作后按
 * PanelSpec.refresh（缺省回退 loadAction）重拉；整页只有设置抽屉滚动。
 */
export function PluginDeclarativePanel({
  plugin,
  loadAction,
  surface,
  label,
  selection = EMPTY_SELECTION,
}: {
  plugin: string;
  loadAction: string;
  surface: string;
  label?: string;
  selection?: PluginSelection;
}) {
  const { t, i18n } = useTranslation();
  const tRef = useRef(t);
  tRef.current = t;
  const { text } = usePluginText(plugin);
  const lang = pluginLang(i18n.language);
  const [spec, setSpec] = useState<PanelSpec | null>(null);
  const [loading, setLoading] = useState(true);
  const [reloading, setReloading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [reloadError, setReloadError] = useState<string | undefined>(undefined);
  const [formVersion, setFormVersion] = useState(0);
  const queryClient = useContext(QueryClientContext);
  const handleActionResult = useCallback(
    (result: PluginInvokeResult) => {
      // 面板内表单 / 列表 / 信息组动作的回执 navigate 同样要消费，不能只在 setBusy 的路径里丢掉。
      dispatchPluginResultNavigate(result, plugin);
      applyPluginRefresh(result.refresh, queryClient ?? undefined);
    },
    [plugin, queryClient],
  );
  // 表单提交后要等刷新拿到**新** PanelSpec 再 remount 表单；若提交瞬间就递增 formVersion，
  // 表单会用旧默认值初始化，随后新 spec 到达也不会重算 state（开关/输入回弹成保存前的值）。
  const pendingFormReset = useRef(false);

  const load = useCallback(
    async (mode: "initial" | "refresh", source?: PanelSpec | null) => {
      const refreshSpec = source?.refresh;
      const action = refreshSpec?.action ?? loadAction;
      const actionSurface = refreshSpec?.surface ?? surface;
      const params = refreshSpec?.params;
      if (mode === "initial") {
        setLoading(true);
        setError(null);
      } else {
        setReloading(true);
        setReloadError(undefined);
      }
      try {
        const result: PluginInvokeResult = await invokePluginAction(plugin, action, {
          surface: actionSurface,
          selection: refreshSpec?.surface && refreshSpec.surface !== surface ? {} : selection,
          params,
          lang,
        });
        dispatchPluginResultNavigate(result, plugin);
        const parsed =
          result.kind === "panel" ? parsePanelSpec(result.payload) : null;
        if (!parsed) {
          throw new Error(tRef.current("plugin_area.invalid_payload", { kind: "panel" }));
        }
        setSpec(parsed);
        if (mode === "refresh" && pendingFormReset.current) {
          pendingFormReset.current = false;
          setFormVersion((value) => value + 1);
        }
        setError(null);
        setReloadError(undefined);
      } catch (err) {
        const message = panelErrorMessage(err, tRef.current("plugin_area.error.generic"));
        if (mode === "initial") setError(message);
        else setReloadError(message);
      } finally {
        if (mode === "initial") setLoading(false);
        else setReloading(false);
      }
    },
    [lang, loadAction, plugin, selection, surface],
  );

  useEffect(() => {
    void load("initial");
  }, [load]);

  const refresh = useCallback(() => {
    void load(spec ? "refresh" : "initial", spec);
  }, [load, spec]);

  const submitted = useCallback(() => {
    pendingFormReset.current = true;
  }, []);

  const content = useMemo(() => {
    if (loading && !spec) return <DeclarativePanelSkeleton />;
    if (!spec) {
      return (
        <div className="space-y-2">
          {label && <div className="text-sm font-medium text-foreground">{label}</div>}
          <HostInlineError
            message={error ?? t("plugin_area.error.generic")}
            onRetry={() => void load("initial")}
            retryLabel={t("plugin_area.retry")}
          />
        </div>
      );
    }
    return (
      <DeclarativePanel
        spec={spec}
        plugin={plugin}
        surface={surface}
        selection={selection}
        lang={lang}
        resolve={text}
        formVersion={formVersion}
        reloading={reloading}
        reloadError={reloadError}
        onReload={refresh}
        onSubmitted={submitted}
        onActionResult={handleActionResult}
      />
    );
  }, [error, formVersion, handleActionResult, label, lang, load, loading, plugin, refresh, reloadError, reloading, selection, spec, submitted, surface, t, text]);

  return (
    <div className="space-y-3" data-slot="plugin-declarative-panel-host">
      {label && spec && <div className="text-sm font-medium text-foreground">{label}</div>}
      {content}
    </div>
  );
}
