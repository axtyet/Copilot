import { useEffect, useId, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Input, TextArea } from "@heroui/react";
import { Check, Copy, ExternalLink, RefreshCw, Search, TriangleAlert } from "lucide-react";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { cn } from "@/lib/utils";
import { copyToClipboard } from "@/stores/toast-store";
import type { PluginText } from "./areas";
import { HostSelect, type HostSelectOption, type HostSelectSection } from "./HostSelect";
import {
  isSafeHttpUrl,
  type DeclarativeOption,
  type FormFieldSpec,
  type FormValue,
  type FormValues,
  type LinkItemSpec,
} from "./declarative";
import { PluginIcon } from "./icons";

/**
 * 声明式宿主 UI 的原生控件层（HeroUI Select / HeroSwitch / Input / Button）。
 *
 * 只吃 `declarative.ts` 解析过的纯数据规格；不认插件 id、不读插件 HTML、不拼 innerHTML。
 * 表单值容器由调用方用 `useDeclarativeForm`（`./useDeclarativeForm`）管理：字段互斥、必填/规则校验、
 * 提交参数构造都在 `declarative.ts` 与 hook 里闭环。
 */

export type ResolveText = (value: unknown) => string;

function optionalText(value: PluginText | undefined, resolve: ResolveText): string {
  return value === undefined ? "" : resolve(value);
}

function optionToSelect(option: DeclarativeOption, resolve: ResolveText): HostSelectOption {
  return {
    value: option.value,
    label: resolve(option.label),
    ...(option.hint !== undefined ? { hint: resolve(option.hint) } : {}),
    ...(option.depth !== undefined ? { depth: option.depth } : {}),
    ...(option.disabled ? { disabled: true } : {}),
  };
}

function selectOptionsOf(field: FormFieldSpec, resolve: ResolveText): HostSelectOption[] {
  return (field.options ?? []).map((option) => optionToSelect(option, resolve));
}

function selectSectionsOf(field: FormFieldSpec, resolve: ResolveText): HostSelectSection[] {
  return (field.sections ?? []).map((section, index) => ({
    id: section.id ?? `section-${index}`,
    label: resolve(section.label),
    options: section.options.map((option) => optionToSelect(option, resolve)),
  }));
}

function FieldLabel({
  field,
  resolve,
  htmlFor,
}: {
  field: FormFieldSpec;
  resolve: ResolveText;
  htmlFor?: string;
}) {
  const label = optionalText(field.label, resolve) || field.key;
  const help = optionalText(field.help, resolve);
  return (
    <div className="space-y-0.5">
      <label htmlFor={htmlFor} className="block text-xs font-medium text-foreground">
        {label}
        {field.required && (
          <span className="ml-0.5 text-destructive" aria-hidden="true">
            *
          </span>
        )}
      </label>
      {help && <p className="text-[11px] leading-relaxed text-muted-foreground/80">{help}</p>}
    </div>
  );
}

function FieldError({ message }: { message?: string }) {
  if (!message) return null;
  return (
    <p role="alert" className="text-[11px] text-destructive">
      {message}
    </p>
  );
}

/** 可编辑文本字段旁的一键复制：复制当前输入值（含未保存改动），带短暂已复制反馈。 */
function CopyFieldButton({ value, label }: { value: string; label: string }) {
  const { t } = useTranslation();
  const [copied, setCopied] = useState(false);
  const timer = useRef<number | undefined>(undefined);
  useEffect(
    () => () => {
      if (timer.current !== undefined) window.clearTimeout(timer.current);
    },
    [],
  );
  const copy = () => {
    void copyToClipboard(value, t("plugin_area.info.copied_toast"), t("actions.copy_failed")).then((ok) => {
      if (!ok) return;
      setCopied(true);
      if (timer.current !== undefined) window.clearTimeout(timer.current);
      timer.current = window.setTimeout(() => setCopied(false), 1600);
    });
  };
  return (
    <Button
      size="sm"
      variant="ghost"
      className="h-9 shrink-0 gap-1.5 px-2.5 text-xs"
      aria-label={t("plugin_area.info.copy_aria", { label })}
      onPress={copy}
    >
      {copied ? <Check className="size-3.5" aria-hidden="true" /> : <Copy className="size-3.5" aria-hidden="true" />}
      <span>{copied ? t("plugin_area.info.copied") : t("plugin_area.info.copy")}</span>
    </Button>
  );
}

function MultiSelectField({
  field,
  value,
  error,
  disabled,
  resolve,
  onChange,
}: {
  field: FormFieldSpec;
  value: string[];
  error?: string;
  disabled: boolean;
  resolve: ResolveText;
  onChange: (value: string[]) => void;
}) {
  const { t } = useTranslation();
  const [query, setQuery] = useState("");
  const selected = new Set(value);
  const normalizedQuery = query.trim().toLowerCase();

  const allOptions = field.sections
    ? field.sections.flatMap((section) => section.options)
    : (field.options ?? []);

  const filterOptions = (options: DeclarativeOption[]): DeclarativeOption[] => {
    if (!normalizedQuery) return options;
    return options.filter((option) => {
      if (selected.has(option.value)) return true;
      const label = resolve(option.label).toLowerCase();
      return label.includes(normalizedQuery) || option.value.toLowerCase().includes(normalizedQuery);
    });
  };

  const noMatchOption: HostSelectOption = {
    value: "__krss_no_match__",
    label: t("plugin_area.form.no_match"),
    disabled: true,
  };

  let options: HostSelectOption[];
  let sections: HostSelectSection[] | undefined;
  if (field.sections) {
    const filtered = field.sections
      .map((section) => ({ ...section, options: filterOptions(section.options) }))
      .filter((section) => section.options.length > 0);
    if (filtered.length === 0) {
      options = [noMatchOption];
    } else {
      sections = filtered.map((section, index) => ({
        id: section.id ?? `section-${index}`,
        label: resolve(section.label),
        options: section.options.map((option) => optionToSelect(option, resolve)),
      }));
      options = [];
    }
  } else {
    const filtered = filterOptions(field.options ?? []);
    options = filtered.length > 0 ? filtered.map((option) => optionToSelect(option, resolve)) : [noMatchOption];
  }

  const selectedOptions = allOptions.filter((option) => selected.has(option.value));
  const label = optionalText(field.label, resolve) || field.key;

  const renderTrigger = () =>
    selectedOptions.length > 0 ? (
      <span className="truncate">
        {t("plugin_area.form.selected_count", { count: selectedOptions.length })}
      </span>
    ) : (
      ""
    );
  const searchNode = field.searchable ? (
    <div className="relative" data-slot="plugin-declarative-search">
      <Search
        className="pointer-events-none absolute left-3 top-1/2 size-3.5 -translate-y-1/2 text-muted-foreground"
        aria-hidden="true"
      />
      <Input
        value={query}
        onChange={(event) => setQuery(event.target.value)}
        placeholder={t("plugin_area.form.search_placeholder")}
        aria-label={t("plugin_area.form.search_placeholder")}
        disabled={disabled}
        className="h-9 w-full border border-border/60 bg-background pl-8 text-sm text-foreground"
      />
    </div>
  ) : undefined;
  const selectNode = sections ? (
    <HostSelect
      ariaLabel={label}
      multiple
      sections={sections}
      values={value}
      onValuesChange={onChange}
      renderTrigger={renderTrigger}
      placeholder={optionalText(field.placeholder, resolve) || t("plugin_area.form.select_placeholder")}
      disabled={disabled}
      invalid={Boolean(error)}
      popoverHeader={searchNode}
      onOpenChange={(open) => {
        if (!open) setQuery("");
      }}
    />
  ) : (
    <HostSelect
      ariaLabel={label}
      multiple
      options={options}
      values={value}
      onValuesChange={onChange}
      renderTrigger={renderTrigger}
      placeholder={optionalText(field.placeholder, resolve) || t("plugin_area.form.select_placeholder")}
      disabled={disabled}
      invalid={Boolean(error)}
      popoverHeader={searchNode}
      onOpenChange={(open) => {
        if (!open) setQuery("");
      }}
    />
  );

  return (
    <div className="space-y-1.5" data-slot="plugin-declarative-field" data-field-type="multiSelect">
      <FieldLabel field={field} resolve={resolve} />
      {selectNode}
      <FieldError message={error} />
    </div>
  );
}

function FieldControl({
  field,
  value,
  error,
  invalid,
  disabled,
  resolve,
  onChange,
  idPrefix,
}: {
  field: FormFieldSpec;
  value: FormValue | undefined;
  error?: string;
  invalid: boolean;
  disabled: boolean;
  resolve: ResolveText;
  onChange: (value: FormValue) => void;
  idPrefix: string;
}) {
  const { t } = useTranslation();
  const label = optionalText(field.label, resolve) || field.key;
  const placeholder = optionalText(field.placeholder, resolve);
  const id = `plugin-field-${idPrefix}-${field.key}`;
  const inputClass = cn(
    "h-9 w-full border bg-background text-sm text-foreground",
    invalid || error ? "border-destructive" : "border-border/60",
  );

  if (field.type === "switch") {
    const checked = value === true;
    const help = optionalText(field.help, resolve);
    return (
      <div
        className={cn(
          "flex items-center justify-between gap-3 rounded-lg border bg-background px-3 py-2.5",
          invalid || error ? "border-destructive" : "border-border/60",
        )}
        data-slot="plugin-declarative-field"
        data-field-type="switch"
      >
        <div className="min-w-0 space-y-0.5">
          <div className="text-xs font-medium text-foreground">
            {label}
            {field.required && (
              <span className="ml-0.5 text-destructive" aria-hidden="true">
                *
              </span>
            )}
          </div>
          {help && <p className="text-[11px] leading-relaxed text-muted-foreground/80">{help}</p>}
          <FieldError message={error} />
        </div>
        <HeroSwitch
          isSelected={checked}
          isDisabled={disabled}
          onChange={(next) => onChange(next)}
          aria-label={label}
        />
      </div>
    );
  }

  if (field.type === "select") {
    return (
      <div className="space-y-1.5" data-slot="plugin-declarative-field" data-field-type="select">
        <FieldLabel field={field} resolve={resolve} />
        {field.sections ? (
          <HostSelect
            ariaLabel={label}
            sections={selectSectionsOf(field, resolve)}
            value={typeof value === "string" ? value : ""}
            onChange={(next) => onChange(next)}
            placeholder={placeholder || t("plugin_area.form.select_placeholder")}
            disabled={disabled}
            invalid={invalid || Boolean(error)}
          />
        ) : (
          <HostSelect
            ariaLabel={label}
            options={selectOptionsOf(field, resolve)}
            value={typeof value === "string" ? value : ""}
            onChange={(next) => onChange(next)}
            placeholder={placeholder || t("plugin_area.form.select_placeholder")}
            disabled={disabled}
            invalid={invalid || Boolean(error)}
          />
        )}
        <FieldError message={error} />
      </div>
    );
  }

  if (field.type === "multiSelect") {
    return (
      <MultiSelectField
        field={field}
        value={Array.isArray(value) ? value : []}
        error={error}
        disabled={disabled}
        resolve={resolve}
        onChange={(next) => onChange(next)}
      />
    );
  }

  const textValue = typeof value === "string" ? value : "";
  if (field.type === "textarea") {
    return (
      <div className="space-y-1.5" data-slot="plugin-declarative-field" data-field-type="textarea">
        <FieldLabel field={field} resolve={resolve} htmlFor={id} />
        <div className="flex min-w-0 items-start gap-2">
          <TextArea
            id={id}
            value={textValue}
            onChange={(event) => onChange(event.target.value)}
            placeholder={placeholder}
            aria-label={label}
            rows={field.rows ?? 3}
            disabled={disabled}
            className={cn(
              "min-w-0 flex-1 border bg-background text-sm text-foreground",
              invalid || error ? "border-destructive" : "border-border/60",
            )}
          />
          {field.copyable && <CopyFieldButton value={textValue} label={label} />}
        </div>
        <FieldError message={error} />
      </div>
    );
  }

  const inputType = field.type === "number" || field.type === "url" ? field.type : "text";
  return (
    <div className="space-y-1.5" data-slot="plugin-declarative-field" data-field-type={field.type}>
      <FieldLabel field={field} resolve={resolve} htmlFor={id} />
      <div className="flex min-w-0 items-center gap-2">
        <Input
          id={id}
          type={inputType}
          value={textValue}
          onChange={(event) => onChange(event.target.value)}
          placeholder={placeholder}
          aria-label={label}
          disabled={disabled}
          className={cn(inputClass, "min-w-0 flex-1")}
        />
        {field.copyable && <CopyFieldButton value={textValue} label={label} />}
      </div>
      <FieldError message={error} />
    </div>
  );
}

/** 渲染表单字段（由调用方包一层 `useDeclarativeForm` 管状态）。 */
export function DeclarativeFields({
  fields,
  values,
  fieldErrors,
  invalid,
  disabled = false,
  resolve,
  onChange,
}: {
  fields: readonly FormFieldSpec[];
  values: FormValues;
  fieldErrors: Record<string, string>;
  invalid: Set<string>;
  disabled?: boolean;
  resolve: ResolveText;
  onChange: (key: string, value: FormValue) => void;
}) {
  // 每个表单实例独立命名空间：tabs 保挂载或同页多个面板复用 field.key 时，DOM id / label htmlFor 不会撞车。
  const fieldIdPrefix = useId().replace(/[^a-zA-Z0-9_-]/g, "");
  return (
    <div className="space-y-3.5" data-slot="plugin-declarative-fields">
      {fields.map((field) => (
        <FieldControl
          key={field.key}
          field={field}
          value={values[field.key]}
          error={fieldErrors[field.key]}
          invalid={invalid.has(field.key)}
          disabled={disabled}
          resolve={resolve}
          onChange={(value) => onChange(field.key, value)}
          idPrefix={fieldIdPrefix}
        />
      ))}
    </div>
  );
}

/** 行内错误条（可带重试按钮）。表单提交错误与面板刷新/行内动作错误共用。 */
export function HostInlineError({
  message,
  onRetry,
  retryLabel,
  className,
}: {
  message: string;
  onRetry?: () => void;
  retryLabel?: string;
  className?: string;
}) {
  const { t } = useTranslation();
  return (
    <div
      role="alert"
      className={cn(
        "flex flex-wrap items-center gap-x-3 gap-y-2 rounded-lg bg-destructive/10 px-3 py-2.5 text-xs text-destructive",
        className,
      )}
    >
      <TriangleAlert className="size-3.5 shrink-0" aria-hidden="true" />
      <span className="min-w-0 flex-1 break-words leading-relaxed">{message}</span>
      {onRetry && (
        <Button size="sm" variant="outline" className="h-8 shrink-0 px-3 text-xs" onPress={onRetry}>
          <RefreshCw className="size-3.5" aria-hidden="true" />
          {retryLabel || t("plugin_area.retry")}
        </Button>
      )}
    </div>
  );
}

/** 表单提交按钮（带可选图标 / pending 态）。 */
export function DeclarativeSubmitButton({
  label,
  icon,
  style = "primary",
  pending,
  pendingLabel,
  disabled,
  onPress,
}: {
  label: string;
  icon?: string;
  style?: "primary" | "secondary" | "danger";
  pending: boolean;
  pendingLabel?: string;
  disabled?: boolean;
  onPress: () => void;
}) {
  const variant = style === "danger" ? "danger" : style === "secondary" ? "secondary" : "primary";
  return (
    <Button
      size="sm"
      variant={variant}
      className="h-9 shrink-0 px-3.5"
      isDisabled={disabled || pending}
      isPending={pending}
      onPress={onPress}
    >
      {!pending && icon && <PluginIcon name={icon} className="size-3.5" />}
      {pending ? pendingLabel : label}
    </Button>
  );
}

/** 一条宿主渲染的可复制链接：label + 只读 URL + 复制（已复制反馈）+ 可选安全打开（仅 http/https）。 */
export function HostLinkRow({ item, resolve }: { item: LinkItemSpec; resolve: ResolveText }) {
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
  const canOpen = item.open === true && isSafeHttpUrl(item.url);

  const copy = () => {
    void copyToClipboard(item.url, t("plugin_area.links.copied"), t("actions.copy_failed")).then((ok) => {
      if (!ok) return;
      setCopied(true);
      if (timer.current !== undefined) window.clearTimeout(timer.current);
      timer.current = window.setTimeout(() => setCopied(false), 1600);
    });
  };

  return (
    <div className="space-y-1.5" data-slot="plugin-link-row">
      <div className="flex flex-wrap items-baseline justify-between gap-x-2 gap-y-0.5">
        <span className="text-xs font-medium text-muted-foreground">{label}</span>
        {item.hint !== undefined && (
          <span className="text-[11px] text-muted-foreground/70">{resolve(item.hint)}</span>
        )}
      </div>
      <div className="flex min-w-0 items-center gap-2">
        <Input
          readOnly
          value={item.url}
          aria-label={label}
          onClick={(event) => event.currentTarget.select()}
          className="h-9 min-w-0 flex-1 border border-border/60 bg-background font-mono text-xs text-foreground"
        />
        <Button
          size="sm"
          variant="secondary"
          className="h-9 shrink-0 gap-1.5 px-3 text-xs"
          aria-label={item.copyLabel ? resolve(item.copyLabel) : t("plugin_area.links.copy")}
          onPress={copy}
        >
          {copied ? <Check className="size-3.5" aria-hidden="true" /> : <Copy className="size-3.5" aria-hidden="true" />}
          <span>{copied ? t("plugin_area.links.copied_short") : item.copyLabel ? resolve(item.copyLabel) : t("plugin_area.links.copy")}</span>
        </Button>
        {canOpen && (
          <Button
            size="sm"
            variant="ghost"
            className="h-9 shrink-0 gap-1.5 px-3 text-xs"
            aria-label={t("plugin_area.links.open_aria", { label })}
            onPress={() => window.open(item.url, "_blank", "noopener,noreferrer")}
          >
            <ExternalLink className="size-3.5" aria-hidden="true" />
            <span>{t("plugin_area.links.open")}</span>
          </Button>
        )}
      </div>
    </div>
  );
}

/** 供外部构造表单参数（测试里也可直接用 `buildFormParams`）。 */
export type { FormValues, FormSpec } from "./declarative";
