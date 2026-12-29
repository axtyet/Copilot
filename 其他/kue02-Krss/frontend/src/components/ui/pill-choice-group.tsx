import { cn } from "@/lib/utils";

export interface PillChoiceOption<T extends string> {
  value: T;
  label: string;
}

/**
 * 多档药丸选择组：与 TriStateControl 同一套视觉（外圈 full 药丸 + 内项 full 药丸），
 * 支持任意档位，并允许窄屏换行不横向溢出。用 `aria-pressed` 表达选中态。
 */
export function PillChoiceGroup<T extends string>({
  value,
  options,
  onChange,
  ariaLabel,
  disabled = false,
}: {
  value: T;
  options: PillChoiceOption<T>[];
  onChange: (value: T) => void;
  ariaLabel?: string;
  disabled?: boolean;
}) {
  return (
    <div
      role="group"
      aria-label={ariaLabel}
      className="flex min-w-0 max-w-full flex-wrap items-center gap-1 rounded-full border border-border p-0.5"
    >
      {options.map((option) => {
        const active = option.value === value;
        return (
          <button
            key={option.value}
            type="button"
            aria-pressed={active}
            disabled={disabled}
            onClick={() => onChange(option.value)}
            className={cn(
              "whitespace-nowrap rounded-full px-2.5 py-0.5 text-xs transition-colors duration-200",
              "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-foreground/20 focus-visible:ring-offset-1 focus-visible:ring-offset-background",
              "disabled:cursor-not-allowed disabled:opacity-60",
              active
                ? "bg-item-active text-foreground"
                : "text-muted-foreground hover:text-foreground",
            )}
          >
            {option.label}
          </button>
        );
      })}
    </div>
  );
}
