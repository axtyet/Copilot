import { Select } from "@/components/ui/select";
import type { SyncFeedField } from "@/plugins/types";
import { cn } from "@/lib/utils";

const controlClass =
  "h-10 w-full rounded-[10px] border border-border bg-card px-3 text-[13.5px] text-foreground " +
  "outline-none transition-[border-color,box-shadow] placeholder:text-muted-foreground/60 " +
  "focus:border-foreground/25 focus:ring-[3px] focus:ring-foreground/10";

const disabledClass = "cursor-not-allowed bg-secondary/50 text-muted-foreground";

interface SyncFeedFieldControlProps {
  field: SyncFeedField;
  value: string;
  onChange: (next: string) => void;
  /** select 变更回调（编辑订阅弹层用它在选中后立即提交）；缺省回落到 onChange */
  onSelectChange?: (next: string) => void;
  /** 失焦提交（编辑弹层即时保存用）；批量设置只改本地草稿时不传 */
  onBlur?: () => void;
  disabled?: boolean;
  inputId?: string;
  /** 批量设置的 select 必须能显式选中空串（清空目标值），编辑弹层不传保持原行为 */
  allowEmptyOption?: boolean;
  emptyOptionLabel?: string;
}

/**
 * 同步源额外字段控件：类型由插件声明决定，宿主只透传原始文本（不解析 / 不执行内容）。
 * 编辑订阅弹层与文件夹批量设置共用同一套控件，保证 textarea / text / select / password 外观一致。
 */
export function SyncFeedFieldControl({
  field,
  value,
  onChange,
  onSelectChange,
  onBlur,
  disabled = false,
  inputId,
  allowEmptyOption = false,
  emptyOptionLabel,
}: SyncFeedFieldControlProps) {
  if (field.type === "textarea") {
    return (
      <textarea
        id={inputId}
        value={value}
        onChange={(event) => onChange(event.target.value)}
        onBlur={onBlur}
        placeholder={field.placeholder}
        disabled={disabled}
        rows={3}
        className={cn(
          controlClass,
          "h-auto min-h-[84px] resize-y py-2.5 leading-[1.65]",
          disabled && disabledClass,
        )}
      />
    );
  }
  if (field.type === "select") {
    const options = (field.options ?? []).map((option) => ({
      value: option.value,
      label: option.label,
    }));
    if (allowEmptyOption && !options.some((option) => option.value === "")) {
      options.unshift({ value: "", label: emptyOptionLabel ?? "" });
    }
    return (
      <Select
        ariaLabel={field.label}
        value={value}
        onChange={(next) => {
          if (disabled) return;
          (onSelectChange ?? onChange)(next);
        }}
        options={options}
        placeholder={field.placeholder}
        disabled={disabled}
      />
    );
  }
  return (
    <input
      id={inputId}
      type={field.type === "password" ? "password" : "text"}
      value={value}
      onChange={(event) => onChange(event.target.value)}
      onBlur={onBlur}
      onKeyDown={(event) => {
        if (event.key === "Enter" && onBlur) {
          event.preventDefault();
          (event.currentTarget as HTMLInputElement).blur();
        }
      }}
      placeholder={field.placeholder}
      disabled={disabled}
      autoComplete="off"
      className={cn(controlClass, disabled && disabledClass)}
    />
  );
}