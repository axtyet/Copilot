import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import { contentTypeMeta } from "@/lib/content-type-meta";
import type { Feed } from "@/types/api";

interface ContentTypeBadgeProps {
  type?: Feed["type"];
  className?: string;
  /**
   * 移动端（< sm）只显示图标、不显示文字，桌面端照常显示「图标 + 文字」。
   * 仅推荐视图混排流的条目卡顶行（RecommendSourceRow）开启；原生视图与侧边栏默认关闭、保持原样。
   * 图标态用 aria-label / title 补回文字（role="img"），读屏与悬停都能读出类型。
   */
  iconOnlyOnMobile?: boolean;
}

/**
 * 推荐视图专用：标明这条订阅 / 文件夹 / 条目来自哪个视图（内容类型）。
 * 推荐视图本身不拥有独立的订阅与文件夹，只是把各视图当前参与推荐的条目混排在一起，
 * 所以在第一栏订阅行与第二栏条目卡上补一枚类型标签，避免看不出归属。
 */
export function ContentTypeBadge({
  type = "article",
  className,
  iconOnlyOnMobile = false,
}: ContentTypeBadgeProps) {
  const { t } = useTranslation();
  const meta = contentTypeMeta[type] ?? contentTypeMeta.article;
  const Icon = meta.icon;
  const label = t(meta.labelKey);
  return (
    <span
      data-content-type-badge={type}
      role={iconOnlyOnMobile ? "img" : undefined}
      aria-label={iconOnlyOnMobile ? label : undefined}
      title={iconOnlyOnMobile ? label : undefined}
      className={cn(
        "inline-flex shrink-0 items-center gap-1 whitespace-nowrap rounded-full bg-secondary/70 py-0.5 text-[0.625rem] font-medium leading-none text-muted-foreground",
        iconOnlyOnMobile ? "px-1 sm:px-1.5" : "px-1.5",
        className,
      )}
    >
      {/* 这组图标组件只接收 className；装饰性由外层承担：图标态 span 是 role="img" + aria-label，
          子节点按 ARIA 规范为 presentational，读屏只念一次类型文字 */}
      <Icon
        className={cn("shrink-0", iconOnlyOnMobile ? "size-3 sm:size-2.5" : "size-2.5")}
      />
      {iconOnlyOnMobile ? (
        <span className="hidden sm:inline">{label}</span>
      ) : (
        label
      )}
    </span>
  );
}