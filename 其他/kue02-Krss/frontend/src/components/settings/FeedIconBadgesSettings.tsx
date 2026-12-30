import { useMemo, type CSSProperties } from "react";
import { useTranslation } from "react-i18next";
import { FeedIconBadges } from "@/components/feed/FeedIconBadges";
import {
  FeedBadgeCatalogIcon,
  catalogEntryToLayer,
} from "@/components/feed/FeedBadgeCatalogIcon";
import { ContentTypeBadge } from "@/components/ui/content-type-badge";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { useUISettingKey, setUISetting } from "@/hooks/useUISettings";
import { usePluginCatalog } from "@/plugins/usePluginCatalog";
import {
  buildFeedBadgeCatalog,
  coversPlacement,
  FEED_BADGE_KEY_VIEW,
  resolveFeedBadgeSettings,
  type FeedBadgePlacement,
} from "@/lib/feed-badges";
import type { FeedIconBadgeScope } from "@/types/api";

/**
 * 设置 → 外观 → 阅读 → 卡片与列表：订阅图标角标的全局统一设置。
 * - 总开关 / 显示范围（仅订阅栏 / 仅条目 / 都显示）
 * - 统一徽标显隐列表：汇总宿主视图标记 + 图标徽标 + 同步源插件 + 插件 manifest 声明的所有徽标
 * - 效果预览：真实角标组件，悬浮 / 点击可展开查看
 */
export function FeedIconBadgesSettings() {
  const { t } = useTranslation();
  const enabled = useUISettingKey("feedIconBadges");
  const scope = useUISettingKey("feedIconBadgeScope");
  const hidden = useUISettingKey("feedIconBadgeHidden") ?? [];
  const { data: plugins } = usePluginCatalog();

  const catalog = useMemo(
    () => buildFeedBadgeCatalog(plugins, t),
    [plugins, t],
  );
  const hiddenSet = useMemo(() => new Set(hidden), [hidden]);
  const previewLayers = useMemo(
    () =>
      catalog
        .map((entry, index) => ({ entry, index }))
        .filter(({ entry }) => !hiddenSet.has(entry.key))
        .map(({ entry, index }) => catalogEntryToLayer(entry, index)),
    [catalog, hiddenSet],
  );
  const previewGlobal = useMemo(
    () => ({ enabled, scope, hidden: [] as string[] }),
    [enabled, scope],
  );
  const previewSettings = useMemo(
    () => resolveFeedBadgeSettings(undefined, { enabled, scope, hidden }),
    [enabled, scope, hidden],
  );
  const viewBadgeVisibleIn = (placement: FeedBadgePlacement) =>
    previewSettings.enabled &&
    coversPlacement(previewSettings.scope, placement) &&
    previewSettings.isVisible(FEED_BADGE_KEY_VIEW);

  const toggleBadge = (key: string, checked: boolean) => {
    const next = checked
      ? hidden.filter((item) => item !== key)
      : [...hidden.filter((item) => item !== key), key];
    setUISetting("feedIconBadgeHidden", next);
  };

  return (
    <>
      <div className="flex min-h-12 flex-wrap items-center justify-between gap-x-4 gap-y-2 px-1 py-2.5">
        <div className="min-w-0 flex-1">
          <div className="text-sm font-medium">
            {t("appearance_reading.feed_icon_badges")}
          </div>
          <p className="mt-1 max-w-[58ch] text-xs leading-relaxed text-muted-foreground">
            {t("appearance_reading.feed_icon_badges_hint")}
          </p>
        </div>
        <HeroSwitch
          isSelected={enabled}
          onChange={(checked) => setUISetting("feedIconBadges", checked)}
          aria-label={t("appearance_reading.feed_icon_badges")}
        />
      </div>

      {enabled && (
        <div className="flex min-h-12 flex-wrap items-center justify-between gap-x-4 gap-y-2 px-1 py-2.5">
          <div className="min-w-0 flex-1">
            <div className="text-sm font-medium">
              {t("appearance_reading.feed_icon_badge_scope")}
            </div>
            <p className="mt-1 max-w-[58ch] text-xs leading-relaxed text-muted-foreground">
              {t("appearance_reading.feed_icon_badge_scope_hint")}
            </p>
          </div>
          <SegmentedControl
            className="shrink-0"
            value={scope}
            ariaLabel={t("appearance_reading.feed_icon_badge_scope")}
            onValueChange={(value) =>
              setUISetting("feedIconBadgeScope", value as FeedIconBadgeScope)
            }
            options={[
              {
                value: "sidebar",
                label: t("appearance_reading.feed_icon_badge_scope_sidebar"),
              },
              {
                value: "entries",
                label: t("appearance_reading.feed_icon_badge_scope_entries"),
              },
              {
                value: "both",
                label: t("appearance_reading.feed_icon_badge_scope_both"),
              },
            ]}
          />
        </div>
      )}

      <div className="px-1 py-3">
        <div className="text-sm font-medium">
          {t("appearance_reading.feed_icon_badge_list")}
        </div>
        <p className="mt-1 max-w-[70ch] text-xs leading-relaxed text-muted-foreground">
          {t("appearance_reading.feed_icon_badge_list_hint")}
        </p>
        <div
          data-slot="feed-badge-catalog"
          className="mt-3 divide-y divide-border/40 overflow-hidden rounded-xl border border-border/60 bg-background/40"
        >
          {catalog.map((entry) => (
            <div
              key={entry.key}
              data-badge-key={entry.key}
              className="flex items-center gap-3 px-3 py-2"
            >
              <span className="flex size-6 shrink-0 items-center justify-center overflow-hidden rounded-full bg-secondary text-muted-foreground">
                <FeedBadgeCatalogIcon entry={entry} />
              </span>
              <div className="min-w-0 flex-1">
                <div className="truncate text-[13px] font-medium">{entry.label}</div>
                {entry.description && (
                  <div className="truncate text-[11.5px] text-muted-foreground">
                    {entry.description}
                  </div>
                )}
              </div>
              <HeroSwitch
                isSelected={!hiddenSet.has(entry.key)}
                onChange={(checked) => toggleBadge(entry.key, checked)}
                aria-label={entry.label}
              />
            </div>
          ))}
        </div>
      </div>

      <div className="px-1 pb-4 pt-1">
        <div
          data-slot="feed-badge-preview"
          className="rounded-xl border border-border/60 bg-secondary/15 p-3"
        >
          <div className="mb-2 text-[11px] font-semibold uppercase tracking-wider text-muted-foreground/80">
            {t("appearance_reading.feed_icon_badge_preview")}
          </div>
          <div className="grid gap-3 sm:grid-cols-2">
            <div>
              <div className="mb-1.5 text-[11px] text-muted-foreground">
                {t("appearance_reading.feed_icon_badge_preview_sidebar")}
              </div>
              <div className="relative min-h-[104px] rounded-lg border border-border/50 bg-background-secondary/70 px-3 pt-2.5">
                <div className="flex h-8 items-center gap-2 text-sm font-medium">
                  <FeedIconBadges
                    imageSrc="/preview-icons/feed-round.png"
                    placement="sidebar"
                    size={16}
                    rawLayers={previewLayers}
                    globalOverride={previewGlobal}
                    style={
                      {
                        "--fb-ring":
                          "var(--background-secondary, var(--background))",
                      } as CSSProperties
                    }
                  />
                  <span className="min-w-0 truncate">
                    {t("feeds.feed_badge_preview_sample")}
                  </span>
                  {!viewBadgeVisibleIn("sidebar") && (
                    <ContentTypeBadge type="social" />
                  )}
                  <span className="ml-auto shrink-0 text-[0.7rem] tabular-nums text-muted-foreground">
                    5
                  </span>
                </div>
              </div>
            </div>
            <div>
              <div className="mb-1.5 text-[11px] text-muted-foreground">
                {t("appearance_reading.feed_icon_badge_preview_entry")}
              </div>
              <div className="relative min-h-[104px] rounded-lg border border-border/50 bg-background px-3 pt-2.5">
                <div className="flex items-center gap-2">
                  <FeedIconBadges
                    imageSrc="/preview-icons/feed-round.png"
                    placement="entry"
                    size={20}
                    rawLayers={previewLayers}
                    globalOverride={previewGlobal}
                  />
                  <div className="flex min-w-0 flex-1 items-center gap-1.5 text-[11.5px] text-muted-foreground">
                    <span className="truncate font-semibold text-foreground">
                      {t("feeds.feed_badge_preview_entry_sample")}
                    </span>
                    {!viewBadgeVisibleIn("entry") && (
                      <ContentTypeBadge type="notification" iconOnlyOnMobile />
                    )}
                    <span className="ml-auto shrink-0">
                      {t("feeds.feed_badge_preview_time")}
                    </span>
                  </div>
                </div>
              </div>
            </div>
          </div>
          {!enabled && (
            <div className="mt-2 text-xs text-muted-foreground">
              {t("appearance_reading.feed_icon_badges_off_note")}
            </div>
          )}
        </div>
      </div>
    </>
  );
}
