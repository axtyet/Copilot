import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { ArrowLeft } from "lucide-react";
import { EntryContent } from "@/components/entry-content/EntryContent";
import { VideoDetail } from "@/components/video/VideoDetail";
import { resolveDetailSpec } from "./view-plan";
import type { PluginDetailSpec } from "./types";

export type PluginEntryDetailProps = {
  /** 要展示的条目 id（详情组件自己按 id 取数，与本视图列表的缓存同源） */
  entryId: string;
  /** 插件声明的详情规格（契约 v2 §5.3，未知值由 resolveDetailSpec 回退） */
  detail?: PluginDetailSpec;
  /** 返回插件视图列表 */
  onBack: () => void;
};

/**
 * 插件详情页的薄封装（契约 v2 §5.3，P3）。
 *
 * **只做映射，不手写正文**：媒体类型按 `detail.media.type` 选宿主既有详情组件 ——
 * `video` 走 `VideoDetail`（自带播放器），其余走 `EntryContent`（宿主文章阅读器，
 * 含正文/阅读模式/AI/原站等全部既有能力）。`detail.header` / `media.position/aspect`
 * 归一到外层语义属性（`data-detail-*`），供样式与测试断言，不改动全局阅读器内部行为。
 *
 * 有它，插件视图页在选中条目时能就地展示详情；返回按钮回到本视图列表。
 */
export function PluginEntryDetail({
  entryId,
  detail,
  onBack,
}: PluginEntryDetailProps) {
  const { t } = useTranslation();
  const spec = resolveDetailSpec(detail);
  const isVideo = spec.media.type === "video";

  return (
    <div
      className="flex h-full min-h-0 flex-col"
      data-plugin-detail=""
      data-detail-header={spec.header}
      data-detail-media={spec.media.type}
      data-detail-media-position={spec.media.position}
      data-detail-media-aspect={spec.media.aspect}
    >
      <div className="flex h-9 shrink-0 items-center gap-2 border-b border-border/60 px-2">
        <Button size="sm" variant="ghost" className="gap-1" onPress={onBack}>
          <ArrowLeft className="size-4" />
          {t("plugins.plugin_view_back")}
        </Button>
      </div>
      <div className="min-h-0 flex-1 overflow-hidden">
        {isVideo ? (
          <VideoDetail entryId={entryId} onBack={onBack} />
        ) : (
          <EntryContent entryId={entryId} onClose={onBack} />
        )}
      </div>
    </div>
  );
}
