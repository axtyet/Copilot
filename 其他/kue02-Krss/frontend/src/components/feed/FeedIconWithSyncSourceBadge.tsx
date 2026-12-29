import { useState } from "react";
import { useTranslation } from "react-i18next";
import { Puzzle } from "lucide-react";
import { cn } from "@/lib/utils";
import { apiUrl } from "@/lib/server-url";
import { PLUGIN_ICONS, isPluginIconName } from "@/plugins/icon-names";
import { RssIcon } from "@/components/ui/icons";
import type { FeedSyncSource } from "@/types/api";

interface FeedIconWithSyncSourceBadgeProps {
  /** 订阅 favicon 路径（后端 `/icons/:iconPath`）；为空或加载失败时渲染 RSS 占位 */
  iconPath?: string;
  /** 同步源标记；存在时在图标右下角叠小图标角标 */
  syncSource?: FeedSyncSource;
  /** 外层图标容器类名（尺寸 / 对齐由调用方给） */
  className?: string;
  /** favicon 图片类名 */
  imageClassName?: string;
  /** 无 favicon 时占位图标类名 */
  placeholderClassName?: string;
}

/**
 * 订阅图标 + 同步源小角标（侧栏 / 设置表共用，避免三处重复）。
 *
 * 角标叠在 feed 图标右下角（10px 级别），浅色与深色主题都靠 `border-background` +
 * `bg-secondary` 与主图标分开；悬浮 / 读屏都显示「同步源：{{name}}」。
 * 角标图标走宿主插件图标映射，缺失 / 未知时回落 Puzzle。
 */
export function FeedIconWithSyncSourceBadge({
  iconPath,
  syncSource,
  className,
  imageClassName,
  placeholderClassName,
}: FeedIconWithSyncSourceBadgeProps) {
  const { t } = useTranslation();
  const [iconError, setIconError] = useState(false);
  const showImage = Boolean(iconPath) && !iconError;

  const badgeName =
    syncSource?.label || syncSource?.pluginId || t("feeds.sync_source_badge");
  const tooltip = t("feeds.sync_source_tooltip", { name: badgeName });

  const BadgeIcon =
    syncSource?.icon && isPluginIconName(syncSource.icon)
      ? PLUGIN_ICONS[syncSource.icon]
      : Puzzle;

  return (
    <span className={cn("relative shrink-0", className)}>
      {showImage ? (
        <img
          src={apiUrl(`/icons/${iconPath}`)}
          alt=""
          className={imageClassName}
          onError={() => setIconError(true)}
        />
      ) : (
        <RssIcon className={placeholderClassName} />
      )}
      {syncSource && (
        <span
          data-slot="sync-source-badge"
          title={tooltip}
          aria-label={tooltip}
          className="absolute -bottom-0.5 -right-0.5 flex size-2.5 items-center justify-center rounded-full border border-background bg-secondary text-muted-foreground"
        >
          <BadgeIcon className="size-2" aria-hidden="true" />
        </span>
      )}
    </span>
  );
}
