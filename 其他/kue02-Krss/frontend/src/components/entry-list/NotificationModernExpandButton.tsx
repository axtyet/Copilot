import { ChevronDown, ChevronUp } from "lucide-react";
import { useTranslation } from "react-i18next";
import { useIsMobile } from "@/hooks/useIsMobile";
import { useUISettingKey } from "@/hooks/useUISettings";
import { cn } from "@/lib/utils";

interface NotificationModernExpandButtonProps {
  entryId: string;
  expanded: boolean;
  onToggle: () => void;
}

/**
 * 通知视图「新样式」的展开/收起控件：
 * - 去掉整条背景、描边、投影与「展开/收起」文字，只保留一个更大的渐隐箭头；
 * - 收起态用整宽向下收束的透明三角渐变盖在内容下沿（上沿透明 → 尖端融进面板底色），
 *   三角上探到一句话摘要的下沿，让上方内容像是被三角的整宽透明覆盖；
 *   遮罩底色必须与面板实际底色一致（移动端/关闭白色面板 = --background，桌面白色面板 = --surface），
 *   否则透明三角会变成一块可见的色块；
 * - 展开态的收起箭头放在正文下方，不遮挡正文。
 */
export function NotificationModernExpandButton({
  entryId,
  expanded,
  onToggle,
}: NotificationModernExpandButtonProps) {
  const { t } = useTranslation();
  const isMobile = useIsMobile();
  const contentPanelBackground =
    useUISettingKey("contentPanelBackground") ?? true;
  const veilColor =
    isMobile || !contentPanelBackground
      ? "var(--background)"
      : "var(--surface)";
  const Arrow = expanded ? ChevronUp : ChevronDown;
  return (
    <button
      type="button"
      data-notification-expand={entryId}
      data-notification-expand-variant="modern"
      aria-expanded={expanded}
      aria-label={expanded ? t("timeline.collapse") : t("timeline.expand_short")}
      onClick={(event) => {
        event.stopPropagation();
        onToggle();
      }}
      className={cn(
        "group/expand relative mx-auto flex w-full items-center justify-center rounded-full bg-transparent p-0",
        "text-foreground/70 transition-colors duration-200 hover:text-foreground/90 active:opacity-80",
        "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40",
        expanded ? "mt-2 h-8" : "-mt-2.5 h-10",
      )}
    >
      {!expanded && (
        <span
          aria-hidden="true"
          data-notification-expand-veil=""
          className="pointer-events-none absolute inset-x-0 -top-4 bottom-0"
          style={{
            clipPath: "polygon(0 0, 100% 0, 50% 100%)",
            background: `linear-gradient(to bottom, transparent 0%, color-mix(in oklab, ${veilColor} 55%, transparent) 52%, color-mix(in oklab, ${veilColor} 96%, transparent) 100%)`,
          }}
        />
      )}
      <span
        aria-hidden="true"
        className="relative inline-flex shrink-0"
        style={{
          maskImage:
            "linear-gradient(to bottom, rgba(0, 0, 0, 0.95) 8%, rgba(0, 0, 0, 0.55) 52%, rgba(0, 0, 0, 0.08) 100%)",
          WebkitMaskImage:
            "linear-gradient(to bottom, rgba(0, 0, 0, 0.95) 8%, rgba(0, 0, 0, 0.55) 52%, rgba(0, 0, 0, 0.08) 100%)",
        }}
      >
        <Arrow className="size-6" strokeWidth={1.75} />
      </span>
    </button>
  );
}
