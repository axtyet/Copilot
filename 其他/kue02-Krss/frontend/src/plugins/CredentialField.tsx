import { useId } from "react";
import { cn } from "@/lib/utils";

/**
 * 凭证字段（契约 v2 §3.2 credential 类型）。
 *
 * settings.schema 里的 `credential` 字段不落插件 settings，而是按站点存进宿主的站点凭证库
 * （同一站点被多个插件复用）。取值 / 落库都由 SettingsSchemaForm 统一处理，这里只负责渲染一个
 * 对齐旧组件样式的输入框：`multiline` 时多行 textarea（Cookie 之类长文本），否则单行密码框。
 *
 * 样式刻意沿用旧 `BarkNotifySection` / `PluginSectionForm` 的普通输入框与标签（lead 要求
 * 「截图与旧组件一致」）：HeroUI 的 Input 在这里宽度/边框不自洽，故用同一套 className。
 */
export interface CredentialFieldProps {
  label: string;
  value: string;
  onChange: (value: string) => void;
  placeholder?: string;
  help?: string;
  disabled?: boolean;
  invalid?: boolean;
  /** 多行（Cookie 等长文本）；默认单行密码框 */
  multiline?: boolean;
  /** textarea 行数（multiline 时生效，缺省 3） */
  rows?: number;
}

export function CredentialField({
  label,
  value,
  onChange,
  placeholder,
  help,
  disabled = false,
  invalid = false,
  multiline = false,
  rows = 3,
}: CredentialFieldProps) {
  const fieldId = useId();
  const fieldClass = cn(
    "w-full rounded-field border border-border bg-surface px-3 py-2 text-sm text-foreground outline-none transition-colors duration-200 focus:border-accent disabled:opacity-60",
    invalid && "border-destructive",
  );
  return (
    <div className="space-y-1">
      <label htmlFor={fieldId} className="block text-xs text-muted-foreground">
        {label}
      </label>
      {multiline ? (
        <textarea
          id={fieldId}
          value={value}
          onChange={(event) => onChange(event.target.value)}
          placeholder={placeholder}
          disabled={disabled}
          rows={rows}
          autoComplete="off"
          aria-invalid={invalid || undefined}
          className={cn(fieldClass, "resize-y")}
        />
      ) : (
        <input
          id={fieldId}
          type="password"
          value={value}
          onChange={(event) => onChange(event.target.value)}
          placeholder={placeholder}
          disabled={disabled}
          autoComplete="off"
          aria-invalid={invalid || undefined}
          className={fieldClass}
        />
      )}
      {help && <p className="text-[11px] text-muted-foreground/70">{help}</p>}
    </div>
  );
}
