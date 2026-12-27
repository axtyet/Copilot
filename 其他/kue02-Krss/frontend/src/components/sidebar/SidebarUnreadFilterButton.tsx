import { ToggleButton } from "@heroui/react";
import { Filter } from "lucide-react";
import { cn } from "@/lib/utils";

interface SidebarUnreadFilterButtonProps {
  active: boolean;
  title: string;
  label: string;
  onToggle: (active: boolean) => void;
}

/**
 * 第一栏「只显示有未读的源」筛选开关。
 * 选中态复用 HeroUI ToggleButton 的柔和强调底 + 实心漏斗，与星标视图里的筛选按钮同款。
 */
export function SidebarUnreadFilterButton({
  active,
  title,
  label,
  onToggle,
}: SidebarUnreadFilterButtonProps) {
  return (
    /* RAC 的 ToggleButton 会过滤掉原生 title 属性，悬浮提示挂在包裹层上 */
    <span className="inline-flex shrink-0" title={title}>
      <ToggleButton
        isIconOnly
        size="sm"
        variant="ghost"
        isSelected={active}
        onChange={onToggle}
        aria-label={label}
        {...{ "data-testid": "sidebar-unread-filter" }}
        className="size-6 min-w-6 shrink-0 rounded-[var(--radius)] text-muted-foreground hover:text-foreground data-[selected=true]:text-foreground"
      >
        <Filter className={cn("size-3.5", active && "fill-current")} />
      </ToggleButton>
    </span>
  );
}
