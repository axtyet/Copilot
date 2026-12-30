import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import { useAddFeed, type SubscribeOptions } from "@/hooks/useAddFeed";
import { useFolders } from "@/hooks/useFolders";
import { BackIcon } from "@/components/ui/icons";
import { PluginSidebar } from "@/plugins/PluginSidebar";
import { FeedUrlForm } from "./FeedUrlForm";
import { FeedPreviewCard } from "./FeedPreviewCard";
import type { ContentType } from "@/types/api";

interface AddFeedPageProps {
  onClose: () => void;
  onFeedAdded?: (feedUrl: string) => void;
  contentType?: ContentType;
}

export type { FeedPreview } from "@/types/api";
export type { SubscribeOptions } from "@/hooks/useAddFeed";

export function AddFeedPage({
  onClose,
  onFeedAdded,
  contentType = "article",
}: AddFeedPageProps) {
  const { t } = useTranslation();
  const [selectedType, setSelectedType] = useState<ContentType>(contentType);
  const {
    feedPreview,
    isLoading,
    error,
    rewrittenFrom,
    addPolicy,
    discoverFeed,
    subscribeFeed,
  } = useAddFeed(selectedType);

  const { data: folders = [] } = useFolders();

  // issue #13：预览拿到 feed 后，若后端判断这更像播客（多数条目带音频 enclosure），
  // 默认把视图切到「播客」——用户仍可手动改回别的类型。
  useEffect(() => {
    const suggested = feedPreview?.suggestedType;
    if (suggested === "podcast") {
      setSelectedType("podcast");
    }
  }, [feedPreview]);

  const handleSubscribe = useCallback(
    async (feedUrl: string, options: SubscribeOptions) => {
      const success = await subscribeFeed(feedUrl, options);
      if (success) {
        onFeedAdded?.(feedUrl);
        onClose();
      }
    },
    [subscribeFeed, onFeedAdded, onClose],
  );

  return (
    <div className="relative flex h-full flex-col">
      {/* Back button - top left */}
      <button
        type="button"
        onClick={onClose}
        className={cn(
          "absolute left-4 top-4 z-10",
          "inline-flex items-center gap-1.5",
          "rounded-[var(--radius)] px-3 py-1.5",
          "text-sm text-muted-foreground",
          "hover:bg-secondary/50 hover:text-foreground",
          "transition-colors duration-200",
        )}
      >
        <BackIcon className="size-4" />
        <span>{t("add_feed.back")}</span>
      </button>

      {/* Content */}
      <div className="flex-1 overflow-auto">
        <div className="mx-auto max-w-2xl px-6 pt-16 pb-[calc(6.5rem+env(safe-area-inset-bottom))]">
          {/* Hero Section */}
          <div className="mb-8 text-center">
            <div className="mx-auto mb-4 flex size-16 items-center justify-center rounded-2xl bg-primary/10">
              <svg
                className="size-8 text-primary"
                fill="none"
                stroke="currentColor"
                viewBox="0 0 24 24"
              >
                <path
                  strokeLinecap="round"
                  strokeLinejoin="round"
                  strokeWidth={1.5}
                  d="M6 5c7.18 0 13 5.82 13 13M6 11a7 7 0 017 7m-6 0a1 1 0 11-2 0 1 1 0 012 0z"
                />
              </svg>
            </div>
            <h2 className="text-xl font-semibold">
              {t("add_feed.add_rss_feed")}
            </h2>
            <p className="mt-2 text-sm text-muted-foreground">
              {t("add_feed.feed_description")}
            </p>
          </div>

          {/* URL Form */}
          <FeedUrlForm onSubmit={discoverFeed} isLoading={isLoading} />

          {/* 插件添加来源入口：动作按钮 / 声明式 Modal / 沙箱面板；无贡献时整块不占位 */}
          <PluginSidebar surface="add-feed.source" entry={{ id: "" }} selection={{}} />

          {/* 地址被插件改写提示 */}
          {rewrittenFrom && (
            <p className="mt-2 break-all text-xs text-muted-foreground">
              {t("add_feed.rewritten_hint")}
            </p>
          )}

          {/* 同步源接管新增：提示订阅会先交给对应插件创建；不可用原因原样展示（提交仍由后端兜底报错） */}
          {addPolicy?.active && (
            <div className="mt-4 rounded-lg border border-primary/30 bg-primary/5 px-4 py-3 text-sm text-foreground">
              {t("add_feed.sync_active", { plugin: addPolicy.pluginName ?? "" })}
              {addPolicy.unavailableReason && (
                <p className="mt-1 text-xs text-destructive">
                  {addPolicy.unavailableReason}
                </p>
              )}
            </div>
          )}

          {/* Error Message */}
          {error && (
            <div className="mt-4 rounded-lg border border-destructive/50 bg-destructive/10 px-4 py-3 text-sm text-destructive">
              {error}
            </div>
          )}

          {/* Feed Preview（视图选择与真实效果试看都在卡片底部，紧挨订阅按钮） */}
          {feedPreview && (
            <div className="mt-6">
              <FeedPreviewCard
                feed={feedPreview}
                folders={folders}
                contentType={selectedType}
                addPolicy={addPolicy}
                onContentTypeChange={setSelectedType}
                onSubscribe={handleSubscribe}
                isLoading={isLoading}
              />
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
