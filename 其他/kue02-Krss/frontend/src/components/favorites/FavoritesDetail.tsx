import { useState } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button } from "@heroui/react";
import {
  ExternalLink,
  Languages,
  LoaderCircle,
  Sparkles,
  Trash2,
} from "lucide-react";
import { cn } from "@/lib/utils";
import {
  useFavorite,
  useFavoriteAI,
  useRemoveFavorite,
  useUpdateFavoriteKind,
} from "@/hooks/useFavorites";
import { useUISettingKey } from "@/hooks/useUISettings";
import { showToast } from "@/stores/toast-store";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";
import { BackToTopButton } from "@/components/entry-content/BackToTopButton";
import { AiSummaryBox } from "@/components/entry-content/AiSummaryBox";
import { BackIcon, BookmarkIcon } from "@/components/ui/icons";
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip";
import { Select } from "@/components/ui/select";
import type { FavoriteKind } from "@/types/favorites";
import {
  FAVORITE_KIND_ORDER,
  favoriteKindBadgeClass,
  favoriteKindIcons,
  getFavoriteSourceMeta,
  formatFavoriteDate,
} from "./favorites-meta";
import { FavoriteStatsRow } from "./FavoriteStatsRow";
import {
  FavoriteArticleView,
  FavoriteOtherView,
  FavoritePodcastView,
  FavoriteVideoView,
} from "./FavoriteViews";

interface FavoritesDetailProps {
  favoriteId: string | null;
  onClose: () => void;
  onBack?: () => void;
  isMobile?: boolean;
}

function isFavoriteKind(value: string): value is FavoriteKind {
  return (FAVORITE_KIND_ORDER as string[]).includes(value);
}

/**
 * 收藏详情（桌面第三栏 / 移动端滑出页）。
 *
 * 按内容形态（kind）复用现有视图来加载内容本体，不再把用户赶去原站：
 * - 视频 → 视频视图（应用内 B站原生播放器 / 内嵌播放器 / 直链播放器）；
 * - 文章 → 正文阅读视图（按需抓取全文，ArticleProse 排版）；
 * - 播客 → 播客视图（原「音乐」并入，封面 + 播客播放器面板）；
 * - 图片 / 通知 / 社交媒体 / 其他 → 图文卡片式展示（其他兜底）。
 * 各视图底部统一挂 entry.detail.footer 插件面板，评论类插件按原站 URL 命中。
 * 顶栏提供收藏级翻译 / 总结；译文标题、摘要、正文在视图内按 showTranslation 切换。
 */
export function FavoritesDetail({
  favoriteId,
  onClose,
  onBack,
  isMobile,
}: FavoritesDetailProps) {
  const { t } = useTranslation();
  const { data: item, isLoading, isError } = useFavorite(favoriteId);
  const removeMutation = useRemoveFavorite();
  const kindMutation = useUpdateFavoriteKind();
  const {
    ai,
    isTranslating,
    isSummarizing,
    translateError,
    summaryError,
    translate,
    summarize,
  } = useFavoriteAI(favoriteId);
  const [confirmOpen, setConfirmOpen] = useState(false);
  const [scrollNode, setScrollNode] = useState<HTMLDivElement | null>(null);
  const [showTranslation, setShowTranslation] = useState(false);
  // 切换收藏条目时收起译文展示，避免把上一条的译文套到新条目上。
  const [prevFavoriteId, setPrevFavoriteId] = useState<string | null>(favoriteId);
  if (prevFavoriteId !== favoriteId) {
    setPrevFavoriteId(favoriteId);
    setShowTranslation(false);
  }
  const contentPanelBackground = useUISettingKey("contentPanelBackground") ?? true;
  const sourceNames = useFavoriteFilterStore((state) => state.sourceNames);
  const panelBgClass = contentPanelBackground ? "bg-card" : "bg-background";

  const hasTranslation = Boolean(
    ai?.translatedTitle || ai?.translatedSummary || ai?.translatedContent,
  );

  const handleRemove = async () => {
    if (!item) return;
    setConfirmOpen(false);
    try {
      await removeMutation.mutateAsync(item.id);
      showToast(t("favorites.removed"));
      onClose();
    } catch (error) {
      showToast(
        error instanceof Error ? error.message : t("favorites.remove_failed"),
      );
    }
  };

  const handleKindChange = async (next: string) => {
    if (!item) return;
    const value: FavoriteKind | "auto" =
      next === "auto" ? "auto" : isFavoriteKind(next) ? next : "other";
    try {
      await kindMutation.mutateAsync({ id: item.id, kind: value });
      showToast(t("favorites.kind_updated"));
    } catch (error) {
      showToast(
        error instanceof Error ? error.message : t("favorites.kind_update_failed"),
      );
    }
  };

  const handleTranslate = () => {
    if (!favoriteId) return;
    // 已有译文时再点一次 = 原文 / 译文切换；没有译文才触发生成。
    if (hasTranslation && !isTranslating) {
      setShowTranslation((value) => !value);
      return;
    }
    translate(false, {
      onSuccess: () => setShowTranslation(true),
      onError: (error) =>
        showToast(
          error instanceof Error ? error.message : t("favorites.translate_failed"),
        ),
    });
  };

  const handleSummarize = () => {
    if (!favoriteId) return;
    summarize(false, {
      onError: (error) =>
        showToast(
          error instanceof Error ? error.message : t("favorites.summarize_failed"),
        ),
    });
  };

  if (!favoriteId) {
    return (
      <div className={cn("flex h-full items-center justify-center px-6", panelBgClass)}>
        <div className="flex max-w-xs flex-col items-center gap-3 text-center">
          <div className="flex size-14 items-center justify-center rounded-2xl bg-secondary/60 text-muted-foreground">
            <BookmarkIcon className="size-6" />
          </div>
          <div className="text-sm font-medium">{t("favorites.select_item")}</div>
          <div className="text-xs leading-relaxed text-muted-foreground">
            {t("favorites.select_item_desc")}
          </div>
        </div>
      </div>
    );
  }

  if (isLoading) {
    return (
      <div className={cn("flex h-full items-center justify-center text-muted-foreground", panelBgClass)}>
        <LoaderCircle className="size-5 animate-spin" />
      </div>
    );
  }

  if (isError || !item) {
    return (
      <div className={cn("flex h-full flex-col items-center justify-center gap-3 px-6 text-center", panelBgClass)}>
        <div className="text-sm text-muted-foreground">
          {t("favorites.not_found")}
        </div>
        {onBack ? (
          <Button size="sm" variant="secondary" onPress={onBack}>
            {t("actions.back")}
          </Button>
        ) : (
          <Button size="sm" variant="secondary" onPress={onClose}>
            {t("actions.close")}
          </Button>
        )}
      </div>
    );
  }

  const meta = getFavoriteSourceMeta(item.source, sourceNames[item.source]);
  const savedLabel = formatFavoriteDate(item.savedAt);
  const publishedLabel = formatFavoriteDate(item.publishedAt);
  const kind: FavoriteKind = item.kind ?? "other";
  const kindLabel = t(`favorites.kind_${kind}`);
  const KindBadgeIcon = favoriteKindIcons[kind] ?? favoriteKindIcons.other;
  const kindOptions = [
    {
      value: "auto",
      label: t("favorites.kind_auto"),
      icon: <Sparkles className="size-4" />,
    },
    ...FAVORITE_KIND_ORDER.map((value) => {
      const OptionIcon = favoriteKindIcons[value];
      return {
        value,
        label: t(`favorites.kind_${value}`),
        icon: <OptionIcon className="size-4" />,
      };
    }),
  ];

  const kindView =
    kind === "video" ? (
      <FavoriteVideoView
        item={item}
        scrollNode={scrollNode}
        ai={ai}
        showTranslation={showTranslation}
      />
    ) : kind === "podcast" ? (
      <FavoritePodcastView
        item={item}
        scrollNode={scrollNode}
        ai={ai}
        showTranslation={showTranslation}
      />
    ) : kind === "article" ? (
      <FavoriteArticleView
        item={item}
        scrollNode={scrollNode}
        ai={ai}
        showTranslation={showTranslation}
      />
    ) : (
      <FavoriteOtherView
        item={item}
        scrollNode={scrollNode}
        ai={ai}
        showTranslation={showTranslation}
      />
    );

  const translateTooltip = isTranslating
    ? t("favorites.translating")
    : hasTranslation
      ? showTranslation
        ? t("favorites.view_original")
        : t("favorites.show_translation")
      : t("favorites.translate");

  return (
    <div className={cn("flex h-full min-h-0 flex-col", panelBgClass)}>
      <div
        className={cn(
          "flex h-14 shrink-0 items-center gap-2 border-b border-border/45 px-3 backdrop-blur-xl",
          contentPanelBackground ? "bg-card/88" : "bg-background/88",
          isMobile && "h-auto min-h-14 pt-[env(safe-area-inset-top)]",
        )}
      >
        {onBack && (
          <button
            type="button"
            onClick={onBack}
            aria-label={t("actions.back")}
            className="-ml-1 flex size-10 shrink-0 items-center justify-center rounded-full text-foreground transition-colors hover:bg-item-hover"
          >
            <BackIcon className="size-4" />
          </button>
        )}
        <div className="min-w-0 flex-1 truncate text-sm font-semibold">
          {t("favorites.detail_title")}
        </div>

        <Tooltip>
          <TooltipTrigger asChild>
            <Button
              size="sm"
              variant="ghost"
              isIconOnly
              aria-label={translateTooltip}
              onPress={handleTranslate}
              className="size-8 shrink-0 rounded-full text-foreground hover:bg-item-hover"
            >
              {isTranslating ? (
                <LoaderCircle className="size-4 animate-spin" />
              ) : (
                <Languages className="size-4" />
              )}
            </Button>
          </TooltipTrigger>
          <TooltipContent>{translateTooltip}</TooltipContent>
        </Tooltip>

        <Tooltip>
          <TooltipTrigger asChild>
            <Button
              size="sm"
              variant="ghost"
              isIconOnly
              aria-label={t("favorites.summarize")}
              onPress={handleSummarize}
              className="size-8 shrink-0 rounded-full text-foreground hover:bg-item-hover"
            >
              {isSummarizing ? (
                <LoaderCircle className="size-4 animate-spin" />
              ) : (
                <Sparkles className="size-4" />
              )}
            </Button>
          </TooltipTrigger>
          <TooltipContent>{t("favorites.summarize")}</TooltipContent>
        </Tooltip>

        <a
          href={item.url}
          target="_blank"
          rel="noopener noreferrer"
          aria-label={t("favorites.open_original")}
          title={t("favorites.open_original")}
          className="inline-flex size-8 shrink-0 items-center justify-center rounded-full text-foreground transition-colors hover:bg-item-hover"
        >
          <ExternalLink className="size-4" />
        </a>
        <Button
          size="sm"
          variant="danger-soft"
          isIconOnly
          isDisabled={removeMutation.isPending}
          aria-label={t("favorites.unbookmark")}
          onPress={() => setConfirmOpen(true)}
          className="size-8 shrink-0 rounded-full"
        >
          {removeMutation.isPending ? (
            <LoaderCircle className="size-4 animate-spin" />
          ) : (
            <Trash2 className="size-4" />
          )}
        </Button>
      </div>

      <div ref={setScrollNode} className="min-h-0 flex-1 overflow-y-auto">
        <div className="mx-auto w-full max-w-3xl px-5 pt-5 sm:px-7">
          <div className="flex flex-wrap items-center gap-1.5 text-xs text-muted-foreground">
            <span className={cn("rounded px-1.5 py-0.5 font-medium", meta.badgeClass)}>
              {meta.label}
            </span>
            <span
              className={cn(
                "inline-flex items-center gap-1 rounded px-1.5 py-0.5 font-medium",
                favoriteKindBadgeClass[kind],
              )}
            >
              <KindBadgeIcon className="size-3" />
              {kindLabel}
            </span>
            {item.folder && (
              <span className="rounded bg-secondary/70 px-1.5 py-0.5">
                {t("favorites.folder_label", { name: item.folder })}
              </span>
            )}
            {savedLabel && (
              <span>{t("favorites.saved_at", { date: savedLabel })}</span>
            )}
            {publishedLabel && (
              <span>· {t("favorites.published_at", { date: publishedLabel })}</span>
            )}
          </div>

          <FavoriteStatsRow stats={item.stats} className="mt-1.5" />

          <div className="mt-3 flex flex-wrap items-center gap-2 text-xs text-muted-foreground">
            <span className="shrink-0">{t("favorites.kind_label")}</span>
            <Select
              value={item.kindSource === "manual" ? item.kind : "auto"}
              onChange={(value) => void handleKindChange(value)}
              options={kindOptions}
              disabled={kindMutation.isPending}
              ariaLabel={t("favorites.kind_label")}
              className="w-36"
            />
            <span className="text-[0.6875rem] text-muted-foreground/80">
              {item.kindSource === "manual"
                ? t("favorites.kind_source_manual")
                : t("favorites.kind_source_auto")}
            </span>
          </div>

          {(ai?.summary || isSummarizing || summaryError) && (
            <div className="mt-4">
              <AiSummaryBox
                content={ai?.summary ?? null}
                isLoading={isSummarizing}
                error={summaryError}
                onRegenerate={() => summarize(true)}
              />
            </div>
          )}
          {translateError && (
            <p className="mt-3 text-xs text-destructive">{translateError}</p>
          )}
        </div>

        {kindView}
      </div>

      {scrollNode && <BackToTopButton scrollNode={scrollNode} />}

      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={confirmOpen}
          onOpenChange={(next) => !next && setConfirmOpen(false)}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-md">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("favorites.unbookmark_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm text-muted-foreground">
                  {t("favorites.unbookmark_confirm_desc")}
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setConfirmOpen(false)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  onPress={() => void handleRemove()}
                >
                  {t("favorites.unbookmark")}
                </Button>
              </AlertDialog.Footer>
              <AlertDialog.CloseTrigger />
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </div>
  );
}
