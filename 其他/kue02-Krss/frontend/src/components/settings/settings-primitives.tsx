import { useEffect, useState, type ReactNode, type Ref } from "react";
import { CircleHelp } from "lucide-react";
import { useTranslation } from "react-i18next";
import { Button, Popover, Tooltip, TooltipContent, TooltipTrigger } from "@heroui/react";
import { cn } from "@/lib/utils";

/**
 * 设置页的共用视觉原语（与「外观」页同一套语言）。
 *
 * 外观页里这三件套原本是文件内私有组件；数据控制 / AI 页重设计时抽到这里，
 * 让三个设置页共用同一份分区卡片、分组小标题与设置行，避免各写一套、慢慢漂移。
 * 外观页暂时保留自己的私有实现（行为零变化），后续可平滑切到这份。
 */

/**
 * 「长说明」判定按**视觉宽度**而非字符个数。中日韩等全角字符约占两个半角宽：
 * 只数个数时，中文十几个字其实已经很长却被判为「短」内联铺开，英文同样宽度却判为「长」
 * 变成问号，导致中英、页与页之间表现不一致。这里给 CJK/全角字符 ×2 权重，再用统一阈值，
 * 让中英文在相近视觉长度下同样收敛为问号。
 */
export const LONG_HINT_THRESHOLD = 24;

/** 全角 / CJK 字符（各约占两个半角宽，含中文标点与全角标点） */
const CJK_CHAR_RE =
  /[\u1100-\u115F\u2E80-\u303F\u3040-\u9FFF\uA960-\uA97F\uAC00-\uD7A3\uF900-\uFAFF\uFE10-\uFE1F\uFE30-\uFE4F\uFF00-\uFF60\uFFE0-\uFFE6]/;

/** 估算一段文字的视觉宽度（以半角为 1：CJK/全角计 2，其余计 1） */
export function hintVisualLength(text?: string | null): number {
  if (!text) return 0;
  let width = 0;
  for (const ch of text) {
    width += CJK_CHAR_RE.test(ch) ? 2 : 1;
  }
  return width;
}

/** 是否属于「长说明」（视觉宽度超过 {@link LONG_HINT_THRESHOLD}） */
export function isLongHint(text?: string | null): boolean {
  return hintVisualLength(text) > LONG_HINT_THRESHOLD;
}

/**
 * 是否是「触屏 / 无悬停」设备（手机、平板）。
 * 这类设备没有 hover，HeroUI Tooltip 的悬浮不会触发，需改用点击弹出。
 */
function useCoarsePointer(): boolean {
  const [coarse, setCoarse] = useState<boolean>(() => {
    if (typeof window === "undefined" || typeof window.matchMedia !== "function") {
      return false;
    }
    return (
      window.matchMedia("(hover: none)").matches ||
      window.matchMedia("(pointer: coarse)").matches
    );
  });
  useEffect(() => {
    if (typeof window === "undefined" || typeof window.matchMedia !== "function") {
      return;
    }
    const hoverNone = window.matchMedia("(hover: none)");
    const coarsePointer = window.matchMedia("(pointer: coarse)");
    const update = () => setCoarse(hoverNone.matches || coarsePointer.matches);
    hoverNone.addEventListener?.("change", update);
    coarsePointer.addEventListener?.("change", update);
    return () => {
      hoverNone.removeEventListener?.("change", update);
      coarsePointer.removeEventListener?.("change", update);
    };
  }, []);
  return coarse;
}

/**
 * 小问号按钮的共用外观：刻意做小（12px 图标）、降低对比（/50），并略微上移，
 * 让它像标点一样贴着标题/标签，而不抢正文。用 ::before 扩大隐形点击区，
 * 保证移动端也够手指点。
 */
const infoHintButtonClass =
  "relative inline-flex shrink-0 -translate-y-[3px] items-center justify-center rounded-full p-1 -m-1 text-muted-foreground/50 before:absolute before:-inset-1 before:content-[''] transition-colors hover:text-foreground/80 focus-visible:text-foreground/80 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background";

/**
 * 标题 / 标签旁的小问号：桌面端鼠标悬浮（或键盘 focus）用 Tooltip 显示完整说明；
 * 触屏设备（无 hover）改为点击弹出 Popover，保证移动端也能看。
 */
export function InfoHint({
  text,
  className,
  contentTestId,
}: {
  text: string;
  className?: string;
  contentTestId?: string;
}) {
  const { t } = useTranslation();
  const coarse = useCoarsePointer();
  const label = t("common.more_info");
  const content = contentTestId ? (
    <span data-testid={contentTestId}>{text}</span>
  ) : (
    text
  );

  if (coarse) {
    return (
      <Popover.Root>
        <Popover.Trigger>
          <Button
            isIconOnly
            variant="ghost"
            size="sm"
            aria-label={label}
            className={cn(
              "h-6 w-6 min-w-0 -translate-y-[3px] rounded-full bg-transparent p-0 text-muted-foreground/50 data-[hover=true]:bg-transparent data-[pressed=true]:bg-transparent",
              className,
            )}
          >
            <CircleHelp className="size-3" aria-hidden="true" />
          </Button>
        </Popover.Trigger>
        <Popover.Content className="max-w-[16rem] whitespace-pre-line break-words rounded-lg px-3 py-2 text-left text-xs leading-relaxed">
          {content}
        </Popover.Content>
      </Popover.Root>
    );
  }

  // 桌面端用 HeroUI v3 Tooltip（React Aria overlay 层 z-index 100000），不能用 Radix 版
  // @/components/ui/tooltip：它默认 z-50、这里原先把 popper 抬到 z-[300]，但设置抽屉
  // （HeroUI Drawer）与弹层是 --z-index-overlay 100000，问号提示会被压在抽屉下面（实测）。
  return (
    <Tooltip delay={300} closeDelay={0}>
      <TooltipTrigger
        aria-label={label}
        tabIndex={0}
        // HeroUI 的 TooltipTrigger 是 <div role="button">，默认 cursor 是 auto；
        // 原来是 <button>（cursor: default），这里补回去保持指针样式不变。
        className={cn(infoHintButtonClass, "cursor-default", className)}
      >
        <CircleHelp className="size-3" aria-hidden="true" />
      </TooltipTrigger>
      <TooltipContent
        offset={4}
        className="max-w-[16rem] overflow-hidden rounded-lg border border-border/60 bg-popover/95 px-3 py-1 text-left text-xs leading-relaxed whitespace-pre-line break-words break-normal text-popover-foreground backdrop-blur-xl shadow-nf-md"
      >
        {content}
      </TooltipContent>
    </Tooltip>
  );
}

/** 分区卡片：图标 + 标题 + 描述 + 右侧操作，下面装设置行（纯展示，无状态） */
export function SectionCard({
  icon,
  title,
  description,
  action,
  children,
  className,
  inlineAction = false,
  descriptionMode = "auto",
}: {
  icon?: ReactNode;
  title: string;
  description?: string;
  action?: ReactNode;
  children: ReactNode;
  className?: string;
  /** 标题、描述与右侧操作强制同一行；描述过长时由调用方自行精简 */
  inlineAction?: boolean;
  /** 描述呈现方式：auto=按长度（长说明转问号 Tooltip），inline=始终内联，tooltip=始终问号 */
  descriptionMode?: "auto" | "inline" | "tooltip";
}) {
  const showDescTooltip =
    !!description &&
    (descriptionMode === "tooltip" ||
      (descriptionMode === "auto" && isLongHint(description)));
  const showDescInline =
    !!description &&
    !showDescTooltip &&
    (descriptionMode === "inline" || descriptionMode === "auto");
  return (
    <section
      className={cn(
        "overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm",
        className,
      )}
    >
      <div
        className={cn(
          "flex justify-between gap-3 border-b border-border/50 px-4 py-3.5",
          inlineAction ? "flex-nowrap items-center" : "flex-wrap",
          showDescInline && !inlineAction ? "items-start" : "items-center",
        )}
      >
        <div
          className={cn(
            "flex min-w-0 gap-3",
            inlineAction && "flex-1",
            showDescInline && !inlineAction ? "items-start" : "items-center",
          )}
        >
          {icon != null && (
            <span
              className={cn(
                "flex size-8 shrink-0 items-center justify-center rounded-[var(--radius)] bg-primary/10 text-primary",
                showDescInline && !inlineAction && "mt-0.5",
              )}
            >
              {icon}
            </span>
          )}
          <div className="min-w-0">
            <h2 className="text-sm font-semibold text-foreground">
              {title}
              {showDescTooltip && (
                <InfoHint className="-ml-0.5 align-middle" text={description!} />
              )}
            </h2>
            {showDescInline && (
              <p className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                {description}
              </p>
            )}
          </div>
        </div>
        {action && <div className="shrink-0">{action}</div>}
      </div>
      {children != null && <div className="px-3 py-1.5">{children}</div>}
    </section>
  );
}

/**
 * 草图 B 的分组：小标题（无图标、无描边头部）+ 一张 `.sheet` 卡片。
 * 与 {@link SectionCard} 的区别：后者是带图标/描述头部的独立卡片；
 * 这里是「分组标题 + 紧凑行卡片」的轻量组合，多个分组纵向排列。
 */
export function SectionGroup({
  title,
  children,
  className,
}: {
  title: string;
  children: ReactNode;
  className?: string;
}) {
  return (
    <section className={cn("space-y-2", className)}>
      <h2 className="px-1 text-[13.5px] font-semibold tracking-[-.005em] text-foreground">
        {title}
      </h2>
      {children}
    </section>
  );
}

/** 草图 B 的 `.sheet`：一张描边圆角卡片，内部按行分隔。 */
export function Sheet({
  children,
  className,
}: {
  children: ReactNode;
  className?: string;
}) {
  return (
    <div
      className={cn(
        "divide-y divide-border/50 overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm",
        className,
      )}
    >
      {children}
    </div>
  );
}

/** 分区里的子分组小标题 */
export function GroupLabel({ children }: { children: ReactNode }) {
  return (
    <div className="px-1 pb-1 pt-4 text-[11px] font-semibold uppercase tracking-wider text-muted-foreground/80">
      {children}
    </div>
  );
}

/** 设置行：左侧说明 + 右侧控件（DOM 契约：label 与控件同为根节点子元素） */
export function SettingRow({
  label,
  children,
  disabled = false,
  hint,
  hintMode = "auto",
  info,
}: {
  label: string;
  children: ReactNode;
  /** 该行当前不生效（如「滚动标已读」关了之后的「已读判定」）：整行变淡且不可交互 */
  disabled?: boolean;
  hint?: string;
  /** hint 呈现方式：auto=按长度（长说明转问号 Tooltip），inline=始终内联，tooltip=始终问号 */
  hintMode?: "auto" | "inline" | "tooltip";
  /** 行内已有短提示时，额外的长说明走标签旁问号（不挤占行内提示的位置） */
  info?: string;
}) {
  const showHintTooltip =
    !!hint &&
    (hintMode === "tooltip" || (hintMode === "auto" && isLongHint(hint)));
  const showHintInline =
    !!hint && !showHintTooltip && (hintMode === "inline" || hintMode === "auto");
  return (
    <div
      className={cn(
        "flex min-h-12 flex-wrap items-center justify-between gap-x-4 gap-y-2 px-1 py-2.5",
        disabled && "opacity-60",
      )}
      aria-disabled={disabled || undefined}
    >
      <div className="text-sm text-foreground">
        {label}
        {info && <InfoHint className="-ml-0.5 align-middle" text={info} />}
        {showHintTooltip && (
          <InfoHint className="-ml-0.5 align-middle" text={hint!} />
        )}
        {showHintInline && (
          <div className="mt-0.5 text-xs text-muted-foreground">{hint}</div>
        )}
      </div>
      <div
        className={cn(
          "flex items-center gap-2",
          disabled && "pointer-events-none",
        )}
      >
        {children}
      </div>
    </div>
  );
}

/**
 * 带子标签的设置页骨架（草图 B：`.subtabs-wrap` + `.s-body`）。
 *
 * 子标签条固定在内容区顶部、不参与滚动；下面独立滚动，避免 sticky 条压住首张设置卡，
 * 也避免滚动时内容从条底下透出来。`SettingsModal` 会给这类页签一个 `overflow-hidden`
 * 的满高容器，让本组件自己分配「固定子标签 / 滚动正文」两段高度。
 */
export function SettingsSubTabsLayout({
  tabs,
  children,
  tabsTestId,
  bodyTestId,
  bodyClassName,
  bodyRef,
}: {
  tabs: ReactNode;
  children: ReactNode;
  tabsTestId?: string;
  bodyTestId?: string;
  bodyClassName?: string;
  bodyRef?: Ref<HTMLDivElement>;
}) {
  return (
    <div className="flex min-h-0 flex-1 flex-col">
      <div
        className="shrink-0 px-6 pt-4 max-sm:px-4 max-sm:pt-3"
        data-testid={tabsTestId}
      >
        {tabs}
      </div>
      <div
        ref={bodyRef}
        className={cn(
          "min-h-0 flex-1 overflow-y-auto px-6 pb-4 pt-5 max-sm:px-4 max-sm:pb-4 max-sm:pt-3",
          bodyClassName,
        )}
        data-testid={bodyTestId}
      >
        {children}
      </div>
    </div>
  );
}
