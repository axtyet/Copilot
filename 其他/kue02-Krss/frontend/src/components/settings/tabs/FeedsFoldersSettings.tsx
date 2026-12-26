import { useRef, type ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Folder, Rss } from "lucide-react";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { useFeeds } from "@/hooks/useFeeds";
import { useFolders } from "@/hooks/useFolders";
import { SettingsSubTabsLayout } from "@/components/settings/settings-primitives";
import { FeedsSettings } from "./FeedsSettings";
import { FoldersSettings } from "./FoldersSettings";
import type { FeedsFoldersSegment } from "../SettingsModal";

/**
 * 分段标签：图标 + 名称 + 真实数量（`订阅源 76` / `文件夹 12`）；
 * 首次加载中显示省略号，加载失败且无缓存时只显示名称，绝不显示 undefined / NaN。
 */
function formatSegmentLabel(
  icon: ReactNode,
  label: string,
  items: unknown[] | undefined,
  isPending: boolean | undefined,
): ReactNode {
  const text = Array.isArray(items)
    ? `${label} ${items.length}`
    : isPending
      ? `${label} …`
      : label;
  return (
    <span className="flex items-center gap-1.5">
      {icon}
      <span>{text}</span>
    </span>
  );
}

/**
 * 「订阅与文件夹」合并页（2026-12-25 设置页精简第一批）。
 *
 * 顶部按草图 B（`.subtabs-wrap`）做通栏分段：主标签用真实订阅源 / 文件夹数量；
 * 下方按 `.s-body` 独立滚动，保留原 `FeedsSettings` / `FoldersSettings` 全部功能。
 * 旧的 `feeds` / `folders` 深链入口由 `resolveSettingsTabDeepLink` 落到本页并切到对应分段。
 */
export function FeedsFoldersSettings({
  segment,
  onSegmentChange,
}: {
  segment: FeedsFoldersSegment;
  onSegmentChange: (segment: FeedsFoldersSegment) => void;
}) {
  const { t } = useTranslation();
  // 与 FeedsSettings / FoldersSettings 共用同一批 queryKey，缓存自动去重、增删后数量同步刷新。
  const feedsQuery = useFeeds();
  const foldersQuery = useFolders();
  const bodyRef = useRef<HTMLDivElement>(null);

  return (
    <SettingsSubTabsLayout
      tabsTestId="feeds-folders-switch"
      bodyTestId="feeds-folders-body"
      bodyClassName="space-y-4"
      bodyRef={bodyRef}
      tabs={
        <SegmentedControl
          fullWidth
          value={segment}
          onValueChange={(value) => {
            onSegmentChange(value);
            // 换分段回到顶部，避免一个分段滚到底后切过去直接落在底部。
            if (bodyRef.current) bodyRef.current.scrollTop = 0;
          }}
          options={[
            {
              value: "feeds",
              label: formatSegmentLabel(
                <Rss className="size-3.5" aria-hidden="true" />,
                t("settings.subscriptions"),
                feedsQuery.data,
                feedsQuery.isPending,
              ),
            },
            {
              value: "folders",
              label: formatSegmentLabel(
                <Folder className="size-3.5" aria-hidden="true" />,
                t("settings.folders"),
                foldersQuery.data,
                foldersQuery.isPending,
              ),
            },
          ]}
        />
      }
    >
      {segment === "feeds" ? <FeedsSettings /> : <FoldersSettings />}
    </SettingsSubTabsLayout>
  );
}
