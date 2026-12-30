import { useMemo } from "react";
import { useUISettingKey } from "@/hooks/useUISettings";
import {
  coversPlacement,
  FEED_BADGE_KEY_VIEW,
  resolveFeedBadgeSettings,
  type FeedBadgePlacement,
} from "@/lib/feed-badges";
import type { FeedIconBadgeOverrides } from "@/types/api";

/**
 * 视图角标是否会收进头像右下角的角标摞：
 * 开启 + 范围覆盖当前摆放位置 + `view` 徽标未被隐藏（订阅覆盖优先于全局）。
 * 为 true 时名称旁的 ContentTypeBadge 文字药丸应隐藏；为 false 时保留药丸（现状）。
 */
export function useFeedBadgeViewInStack(
  overrides: FeedIconBadgeOverrides | null | undefined,
  placement: FeedBadgePlacement,
  enabled = true,
): boolean {
  const badgesEnabled = useUISettingKey("feedIconBadges");
  const badgesScope = useUISettingKey("feedIconBadgeScope");
  const badgesHidden = useUISettingKey("feedIconBadgeHidden");
  return useMemo(() => {
    if (!enabled) return false;
    const settings = resolveFeedBadgeSettings(overrides, {
      enabled: badgesEnabled,
      scope: badgesScope,
      hidden: badgesHidden ?? [],
    });
    return (
      settings.enabled &&
      coversPlacement(settings.scope, placement) &&
      settings.isVisible(FEED_BADGE_KEY_VIEW)
    );
  }, [enabled, overrides, badgesEnabled, badgesScope, badgesHidden, placement]);
}
