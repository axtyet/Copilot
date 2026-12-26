import * as React from "react";
import { motion } from "framer-motion";
import { cn } from "@/lib/utils";

interface SegmentedControlProps<T extends string> {
  value: T;
  onValueChange: (value: T) => void;
  options: { value: T; label: React.ReactNode }[];
  className?: string;
  /** 个别选项禁用（如「只保留匹配」开着时不能选「静音」——那等于全静音） */
  disabledValues?: T[];
  /** 撑满容器宽度，各选项等分（设置页子标签 / 视图分段条） */
  fullWidth?: boolean;
  /** 分段条的无障碍名（屏幕阅读器读 tablist 用） */
  ariaLabel?: string;
}

export function SegmentedControl<T extends string>({
  value,
  onValueChange,
  options,
  className,
  disabledValues,
  fullWidth = false,
  ariaLabel,
}: SegmentedControlProps<T>) {
  const id = React.useId();
  const buttonRefs = React.useRef<Array<HTMLButtonElement | null>>([]);
  const isDisabledOption = (optionValue: T) =>
    Boolean(disabledValues?.includes(optionValue));
  const activeIndex = options.findIndex((option) => option.value === value);
  const firstEnabledIndex = options.findIndex(
    (option) => !isDisabledOption(option.value),
  );

  const focusOption = (index: number) => {
    const target = options[index];
    if (!target || isDisabledOption(target.value)) return;
    onValueChange(target.value);
    buttonRefs.current[index]?.focus();
  };

  const handleKeyDown = (event: React.KeyboardEvent<HTMLButtonElement>, index: number) => {
    let nextIndex: number | null = null;
    if (event.key === "Home") {
      nextIndex = options.findIndex((option) => !isDisabledOption(option.value));
    } else if (event.key === "End") {
      for (let i = options.length - 1; i >= 0; i -= 1) {
        if (!isDisabledOption(options[i]!.value)) {
          nextIndex = i;
          break;
        }
      }
    } else if (event.key === "ArrowRight" || event.key === "ArrowLeft") {
      const step = event.key === "ArrowRight" ? 1 : -1;
      for (let offset = 1; offset <= options.length; offset += 1) {
        const candidate = (index + step * offset + options.length) % options.length;
        if (!isDisabledOption(options[candidate]!.value)) {
          nextIndex = candidate;
          break;
        }
      }
    }
    if (nextIndex === null || nextIndex < 0) return;
    event.preventDefault();
    focusOption(nextIndex);
  };

  return (
    <div
      role="tablist"
      aria-label={ariaLabel}
      className={cn(
        // 容器与滑块的取值对齐 Nextflux 的 segment 令牌（亮色为白、暗色为其指定的蓝灰）
        "flex h-8 items-center rounded-full border border-border/60 bg-secondary/40 p-1",
        fullWidth && "h-10 w-full",
        className,
      )}
    >
      {options.map((option, index) => {
        const isActive = value === option.value;
        const isDisabled = isDisabledOption(option.value);
        return (
          <button
            key={option.value}
            ref={(node) => {
              buttonRefs.current[index] = node;
            }}
            type="button"
            role="tab"
            aria-selected={isActive}
            aria-disabled={isDisabled || undefined}
            tabIndex={
              index === activeIndex ||
              (activeIndex < 0 && index === firstEnabledIndex)
                ? 0
                : -1
            }
            disabled={isDisabled}
            onKeyDown={(event) => handleKeyDown(event, index)}
            onClick={() => {
              if (isDisabled) return;
              onValueChange(option.value);
            }}
            className={cn(
              "relative flex h-6 items-center gap-1.5 whitespace-nowrap rounded-full px-3 text-sm font-medium transition-colors",
              isActive
                ? "text-foreground"
                : "text-muted-foreground hover:text-foreground",
              isDisabled &&
                "cursor-not-allowed text-muted-foreground/50 hover:text-muted-foreground/50",
              fullWidth && "h-8 min-w-0 flex-1 justify-center px-2",
            )}
            data-state={isActive ? "active" : "inactive"}
          >
            <span className="z-[1] flex items-center gap-1.5 whitespace-nowrap">
              {option.label}
            </span>
            {isActive && (
              <motion.span
                layoutId={id}
                className="absolute inset-0 z-0 rounded-full bg-[var(--segment)] shadow-nf-sm"
                transition={{
                  // Nextflux 的分段滑块是短促的位移，不用慢弹簧
                  type: "spring",
                  stiffness: 520,
                  damping: 40,
                  mass: 0.7,
                }}
              />
            )}
          </button>
        );
      })}
    </div>
  );
}
