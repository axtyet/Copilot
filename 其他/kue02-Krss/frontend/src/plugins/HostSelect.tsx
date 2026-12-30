import { useCallback, useEffect, useId, useState, type ReactNode } from "react";
import { Button, Header, ListBox, ListBoxItem, Popover, type ButtonProps } from "@heroui/react";
import { Check, ChevronDown } from "lucide-react";
import { cn } from "@/lib/utils";

/**
 * 宿主声明式 UI 专用下拉选择器：HeroUI 的 Button / Popover / ListBox / ListBox.Section 组合，
 * 视觉与交互同 HeroUI Select（同一套按钮/弹层/选项栅格与选中态），但**不渲染 react-aria
 * Select 自带的隐藏原生 `<select>`**。
 *
 * 为什么不用 `@/components/ui/select`：它包的是 react-aria-components Select，后者无论
 * 是否在表单里都会无条件挂一个 `data-testid="hidden-select-container"` 的原生 `<select>`
 * （做浏览器自动填充/表单提交用，没有 props 可关）。声明式插件界面（表单/面板）不提交原生
 * 表单，验收要求界面内 `document.querySelector("select") === 0`，所以这里用 HeroUI 的
 * 同一套底层组件 + 样式组合出等价控件。其他设置页的下拉仍用既有 Select，不受影响。
 */

export interface HostSelectOption {
  value: string;
  label: string;
  hint?: string;
  depth?: number;
  disabled?: boolean;
}

export interface HostSelectSection {
  id?: string;
  label: string;
  options: HostSelectOption[];
}

type SelectionKeys = "all" | Set<string>;

function keysToArray(keys: SelectionKeys): string[] {
  if (keys === "all") return [];
  return Array.from(keys, (key) => String(key));
}

export function HostSelect({
  ariaLabel,
  multiple = false,
  value,
  onChange,
  values,
  onValuesChange,
  options,
  sections,
  placeholder,
  disabled = false,
  className,
  invalid = false,
  renderTrigger,
  popoverHeader,
  onOpenChange,
}: {
  ariaLabel: string;
  multiple?: boolean;
  value?: string;
  onChange?: (value: string) => void;
  values?: string[];
  onValuesChange?: (values: string[]) => void;
  options?: HostSelectOption[];
  sections?: HostSelectSection[];
  placeholder?: string;
  disabled?: boolean;
  className?: string;
  invalid?: boolean;
  renderTrigger?: (selected: HostSelectOption[]) => ReactNode;
  popoverHeader?: ReactNode;
  onOpenChange?: (open: boolean) => void;
}) {
  const [open, setOpenState] = useState(false);
  const setOpen = useCallback(
    (next: boolean) => {
      setOpenState(next);
      onOpenChange?.(next);
    },
    [onOpenChange],
  );
  useEffect(() => {
    if (!open || disabled) return;
    // 设置页是 Radix Modal，HostSelect 的 Popover 是 React Aria Modal：两套层叠栈互不知情。
    // 在 window 捕获阶段先吞掉 Esc，只关当前下拉，不连带关闭插件弹框/设置抽屉。
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      event.preventDefault();
      event.stopPropagation();
      setOpen(false);
    };
    window.addEventListener("keydown", handleKeyDown, true);
    return () => window.removeEventListener("keydown", handleKeyDown, true);
  }, [disabled, open, setOpen]);
  const listId = useId();
  const allOptions = sections ? sections.flatMap((section) => section.options) : (options ?? []);
  const selectedValues = multiple ? (values ?? []) : value ? [value] : [];
  const selectedOptions = allOptions.filter((option) => selectedValues.includes(option.value));
  const selectedKeys = new Set(selectedValues);

  const handleSelection = (keys: SelectionKeys) => {
    const next = keysToArray(keys);
    if (multiple) {
      onValuesChange?.(next);
      return;
    }
    const picked = next[0] ?? "";
    onChange?.(picked);
    setOpen(false);
  };

  const renderOption = (option: HostSelectOption) => (
    <ListBoxItem
      key={option.value}
      id={option.value}
      textValue={option.label}
      isDisabled={option.disabled}
      className="group"
    >
      <span className="flex w-full items-center justify-between gap-3">
        <span
          className="flex min-w-0 items-center gap-2"
          style={option.depth && option.depth > 0 ? { paddingLeft: option.depth * 14 } : undefined}
        >
          <span className="truncate">{option.label}</span>
        </span>
        {option.hint ? (
          <span className="shrink-0 text-xs text-muted-foreground">{option.hint}</span>
        ) : null}
        <Check className="size-4 shrink-0 text-primary opacity-0 group-data-[selected]:opacity-100" />
      </span>
    </ListBoxItem>
  );

  const defaultTrigger = multiple
    ? selectedOptions.length > 0
      ? selectedOptions.map((option) => option.label).join("、")
      : ""
    : (selectedOptions[0]?.label ?? "");
  const triggerContent = renderTrigger
    ? (renderTrigger(selectedOptions) ?? "")
    : defaultTrigger;

  return (
    <Popover.Root isOpen={open && !disabled} onOpenChange={setOpen}>
      <Popover.Trigger
        render={(triggerProps) => {
          const { className: triggerClassName, ...rest } = triggerProps;
          const buttonProps = rest as unknown as ButtonProps;
          return (
            <Button
              {...buttonProps}
              type="button"
              aria-label={ariaLabel}
              aria-haspopup="listbox"
              aria-expanded={open}
              aria-controls={open ? listId : undefined}
              aria-invalid={invalid || undefined}
              isDisabled={disabled}
              className={cn(
                "flex h-9 w-full items-center justify-between gap-2 rounded-lg border border-border/70 bg-field px-3 text-left text-sm text-foreground shadow-none outline-none transition-colors hover:border-border data-[disabled]:cursor-not-allowed data-[disabled]:opacity-60 data-[focus-visible]:ring-2 data-[focus-visible]:ring-focus",
                invalid && "border-destructive/70 ring-2 ring-destructive/30",
                triggerClassName,
                className,
              )}
            >
              <span
                className={cn(
                  "min-w-0 flex-1 truncate",
                  !triggerContent && "text-muted-foreground",
                )}
              >
                {triggerContent || placeholder}
              </span>
              <ChevronDown className="size-4 shrink-0 text-muted-foreground" aria-hidden="true" />
            </Button>
          );
        }}
      />
      <Popover.Content
        placement="bottom start"
        style={{ position: "fixed" }}
        className="w-[var(--trigger-width)] min-w-56 max-w-[calc(100vw-2rem)] p-1"
      >
        {popoverHeader ? <div className="mb-1">{popoverHeader}</div> : null}
        <ListBox
          id={listId}
          aria-label={ariaLabel}
          selectionMode={multiple ? "multiple" : "single"}
          selectedKeys={selectedKeys}
          onSelectionChange={(keys) => handleSelection(keys as unknown as SelectionKeys)}
          className="max-h-72 overflow-y-auto"
        >
          {sections
            ? sections.map((section) => (
                <ListBox.Section
                  key={section.id ?? section.label}
                  id={section.id ?? section.label}
                >
                  <Header>{section.label}</Header>
                  {section.options.map(renderOption)}
                </ListBox.Section>
              ))
            : (options ?? []).map(renderOption)}
        </ListBox>
      </Popover.Content>
    </Popover.Root>
  );
}
