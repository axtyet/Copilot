import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import { contentTypeMeta } from "@/lib/content-type-meta";
import type { Feed } from "@/types/api";

interface ContentTypeBadgeProps {
  type?: Feed["type"];
  className?: string;
}

/**
 * 推荐视图专用：标明这条订阅 / 文件夹 / 条目来自哪个视图（内容类型）。
 * 推荐视图本身不拥有独立的订阅与文件夹，只是把各视图当前参与推荐的条目混排在一起，
 * 所以在第一栏订阅行与第二栏条目卡上补一枚类型标签，避免看不出归属。
 */
export function ContentTypeBadge({ type = "article", className }: ContentTypeBadgeProps) {
  const { t } = useTranslation();
  const meta = contentTypeMeta[type] ?? contentTypeMeta.article;
  const Icon = meta.icon;
  return (
    <span
      data-content-type-badge={type}
      className={cn(
        "inline-flex shrink-0 items-center gap-1 whitespace-nowrap rounded-full bg-secondary/70 px-1.5 py-0.5 text-[0.625rem] font-medium leading-none text-muted-foreground",
        className,
      )}
    >
      <Icon className="size-2.5 shrink-0" aria-hidden="true" />
      {t(meta.labelKey)}
    </span>
  );
}