import { useTranslation } from "react-i18next";
import type { ComponentType, ReactNode } from "react";
import {
  Apple,
  Bot,
  Container,
  Globe,
  Grid2x2,
  Monitor,
  Scale,
  Smartphone,
  SquareTerminal,
  Star,
  Terminal,
} from "lucide-react";
import { cn } from "@/lib/utils";
import { formatRelativeTime } from "@/lib/date-utils";
import type { FavoriteStats } from "@/types/favorites";

interface PlatformMeta {
  label: string;
  icon: ComponentType<{ className?: string; "aria-hidden"?: boolean }>;
}

/** 平台标识 → 展示名与图标（与宿主/插件约定的确定性标识对齐）。 */
const PLATFORM_META: Record<string, PlatformMeta> = {
  macos: { label: "macOS", icon: Apple },
  mac: { label: "macOS", icon: Apple },
  windows: { label: "Windows", icon: Grid2x2 },
  win: { label: "Windows", icon: Grid2x2 },
  linux: { label: "Linux", icon: Terminal },
  ios: { label: "iOS", icon: Smartphone },
  android: { label: "Android", icon: Bot },
  docker: { label: "Docker", icon: Container },
  web: { label: "Web", icon: Globe },
  cli: { label: "CLI", icon: SquareTerminal },
};

function platformMeta(platform: string): PlatformMeta {
  const trimmed = platform.trim();
  return PLATFORM_META[trimmed.toLowerCase()] ?? { label: trimmed, icon: Monitor };
}

/** 星标数缩写（1.2k / 3.4k）。 */
const compactNumber = new Intl.NumberFormat("zh-CN", {
  notation: "compact",
  maximumFractionDigits: 1,
});

interface FavoriteStatsProps {
  stats?: FavoriteStats;
  className?: string;
}

/**
 * 上排主属性单行：语言 / 星标 / 更新时间 / 最新版本。
 * 没有上排字段时不渲染。
 */
export function FavoriteStatsMeta({ stats, className }: FavoriteStatsProps) {
  const { t } = useTranslation();
  if (!stats) return null;

  const items: ReactNode[] = [];

  if (stats.language?.trim()) {
    items.push(
      <span key="language" className="inline-flex min-w-0 items-center gap-1">
        <span
          className="size-1.5 shrink-0 rounded-full"
          style={{
            backgroundColor: stats.languageColor?.trim()
              ? stats.languageColor
              : "currentColor",
            opacity: stats.languageColor?.trim() ? 1 : 0.6,
          }}
        />
        <span className="truncate">{stats.language}</span>
      </span>,
    );
  }

  if (stats.hasStars) {
    items.push(
      <span key="stars" className="inline-flex shrink-0 items-center gap-1 tabular-nums">
        <Star className="size-3 shrink-0 fill-current" aria-hidden />
        {compactNumber.format(stats.stars ?? 0)}
      </span>,
    );
  }

  if (stats.updatedAt) {
    items.push(
      <span
        key="updated"
        className="inline-flex shrink-0 items-center gap-1"
        title={new Date(stats.updatedAt).toLocaleString()}
      >
        {t("favorites.stats_updated", {
          time: formatRelativeTime(stats.updatedAt, t),
        })}
      </span>,
    );
  }

  if (stats.latestRelease?.trim()) {
    const releaseNode = (
      <span className="truncate">{stats.latestRelease}</span>
    );
    items.push(
      <span key="release" className="min-w-0 shrink">
        {stats.latestReleaseUrl ? (
          <a
            href={stats.latestReleaseUrl}
            target="_blank"
            rel="noopener noreferrer"
            onClick={(event) => event.stopPropagation()}
            className="inline-flex min-w-0 items-center gap-1 underline-offset-2 hover:underline"
          >
            {releaseNode}
          </a>
        ) : (
          releaseNode
        )}
      </span>,
    );
  }

  if (items.length === 0) return null;
  return (
    <div
      className={cn(
        "flex items-center gap-x-2.5 overflow-hidden whitespace-nowrap text-[11px] leading-[1.45] text-muted-foreground",
        className,
      )}
    >
      {items}
    </div>
  );
}

/**
 * 下排标签：协议（带天平图标与浅底）+ 支持平台（带平台图标与浅底）。
 * 标签多时只在本排内部换行；没有协议与平台时不渲染。
 */
export function FavoriteStatsTags({ stats, className }: FavoriteStatsProps) {
  if (!stats) return null;

  const items: ReactNode[] = [];

  if (stats.license?.trim()) {
    items.push(
      <span
        key="license"
        data-license={stats.license.trim()}
        className="inline-flex items-center gap-1 rounded bg-foreground/[0.06] px-1.5 py-px text-[10px] font-medium leading-[1.4] text-foreground/75"
      >
        <Scale className="size-2.5 shrink-0" aria-hidden />
        {stats.license.trim()}
      </span>,
    );
  }

  const platforms = Array.from(
    new Set(
      (stats.platforms ?? [])
        .map((platform) => platformMeta(platform))
        .filter((meta) => meta.label),
    ),
  );
  for (const meta of platforms) {
    const Icon = meta.icon;
    items.push(
      <span
        key={`platform:${meta.label}`}
        data-platform={meta.label}
        className="inline-flex items-center gap-1 rounded bg-foreground/[0.055] px-1.5 py-px text-[10px] leading-[1.4] text-muted-foreground"
      >
        <Icon className="size-2.5 shrink-0" aria-hidden />
        {meta.label}
      </span>,
    );
  }

  if (items.length === 0) return null;
  return (
    <div
      className={cn(
        "flex flex-wrap items-center gap-1.5 text-[11px] leading-[1.45] text-muted-foreground",
        className,
      )}
    >
      {items}
    </div>
  );
}

/**
 * 组合形态（详情页使用）：上排主属性 + 下排协议/平台标签。
 */
export function FavoriteStatsRow({ stats, className }: FavoriteStatsProps) {
  if (!stats) return null;
  const hasMeta = Boolean(
    stats.language?.trim() ||
      stats.hasStars ||
      stats.updatedAt ||
      stats.latestRelease?.trim(),
  );
  const hasTags = Boolean(
    stats.license?.trim() || (stats.platforms ?? []).some((p) => p.trim()),
  );
  if (!hasMeta && !hasTags) return null;
  return (
    <div className={cn("space-y-1", className)}>
      <FavoriteStatsMeta stats={stats} />
      <FavoriteStatsTags stats={stats} />
    </div>
  );
}
