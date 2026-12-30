import { useEffect, useState } from "react";
import { PluginLogo } from "@/plugins/plugin-icon";
import { contentTypeMeta } from "@/lib/content-type-meta";
import { apiUrl } from "@/lib/server-url";
import { cn } from "@/lib/utils";
import type { FeedBadgeCatalogEntry, FeedBadgeLayer } from "@/lib/feed-badges";

/** 设置列表 / 预览里的一枚徽标图标（视图 / 同步源 / 图片徽标） */
export function FeedBadgeCatalogIcon({
  entry,
  className,
}: {
  entry: FeedBadgeCatalogEntry;
  className?: string;
}) {
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    setFailed(false);
  }, [entry.iconUrl]);

  if (entry.source === "view") {
    const meta = contentTypeMeta[entry.contentType ?? "article"];
    const Icon = meta.icon;
    return <Icon className={cn("size-3", className)} />;
  }
  if (entry.source === "sync") {
    return <PluginLogo icon={entry.pluginIcon} className={cn("size-3", className)} />;
  }
  if (entry.iconUrl && !failed) {
    return (
      <img
        src={apiUrl(entry.iconUrl)}
        alt=""
        aria-hidden="true"
        className={cn("size-full rounded-full object-cover", className)}
        onError={() => setFailed(true)}
      />
    );
  }
  if (entry.pluginIcon) {
    return <PluginLogo icon={entry.pluginIcon} className={cn("size-3", className)} />;
  }
  return <span className={cn("size-1.5 rounded-full bg-muted-foreground/50", className)} />;
}

/** 把设置列表条目转成角标层（预览用） */
export function catalogEntryToLayer(entry: FeedBadgeCatalogEntry, index: number): FeedBadgeLayer {
  return {
    key: entry.key,
    source: entry.source,
    label: entry.label,
    description: entry.description,
    iconUrl: entry.iconUrl,
    pluginIcon: entry.pluginIcon,
    pluginId: entry.pluginId,
    badgeId: entry.badgeId,
    lifecycle: entry.lifecycle,
    contentType:
      entry.source === "view"
        ? (["article", "social", "video", "podcast", "picture", "notification"] as const)[
            index % 6
          ]
        : undefined,
  };
}
