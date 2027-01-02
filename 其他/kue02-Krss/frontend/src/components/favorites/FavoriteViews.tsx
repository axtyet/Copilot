import { Fragment, useEffect, useMemo, useRef, useState } from "react";
import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { CalendarIcon, LoaderCircle, VideoIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { useFavoriteContent } from "@/hooks/useFavorites";
import { useUISettingKey } from "@/hooks/useUISettings";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import { getProxiedImageUrl, toAbsoluteUrl } from "@/lib/image-proxy";
import { isDirectVideoUrl } from "@/lib/video-embed";
import { ArticleIframe, resolveIframeSrc } from "@/components/ui/article-iframe";
import type { BilibiliPlayerMode } from "@/components/ui/article-iframe";
import { ArticleVideo } from "@/components/ui/article-video";
import { EntryVideoContext, type EntryVideoHost } from "@/components/ui/entry-video-context";
import { BiliNativePlayer } from "@/components/video/BiliNativePlayer";
import { ArticleProse } from "@/components/entry-content/ArticleProse";
import { PodcastPlayerPanel } from "@/components/podcast/PodcastPlayerPanel";
import { HeadphonesIcon } from "@/components/ui/icons";
import { WideIcon } from "@/components/ui/video-control-extras";
import type {
  FavoriteAIState,
  FavoriteItem,
} from "@/types/favorites";
import { PluginSidebar } from "@/plugins/PluginSidebar";
import { EntryCommentSlot } from "@/components/comments/EntryComments";
import type { Entry } from "@/types/api";
import { getFavoriteSourceMeta, formatFavoriteDate } from "./favorites-meta";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";

interface FavoriteViewProps {
  item: FavoriteItem;
  /** 详情页滚动容器（供评论分页哨兵与回到顶部按钮绑定） */
  scrollNode?: HTMLElement | null;
  /** AI 缓存状态（翻译 / 总结），由详情页统一注入。 */
  ai?: FavoriteAIState | null;
  /** 是否展示译文（false 时回退原文标题 / 摘要 / 正文）。 */
  showTranslation?: boolean;
}

function isBilibiliUrl(url: string): boolean {
  try {
    const host = new URL(url, window.location.origin).hostname.toLowerCase();
    return (
      host === "player.bilibili.com" ||
      host === "bilibili.com" ||
      host.endsWith(".bilibili.com") ||
      host === "b23.tv"
    );
  } catch {
    return false;
  }
}

function favoritePluginEntry(item: FavoriteItem) {
  return {
    id: `favorite:${item.id}`,
    title: item.title,
    url: item.url,
  };
}

/** 收藏条目合成一条 Entry，供内嵌视频小窗登记会话（收藏不是订阅源抓来的条目）。 */
function favoriteEntry(item: FavoriteItem): Entry {
  return {
    id: `favorite:${item.id}`,
    feedId: "",
    title: item.title || item.url,
    url: item.url,
    thumbnailUrl: item.coverUrl,
    author: item.author,
    publishedAt: item.publishedAt,
    read: true,
    starred: false,
    muted: false,
    createdAt: item.savedAt,
    updatedAt: item.savedAt,
  };
}

/** 收藏视图的内嵌视频小窗宿主：点回 `/favorites/:id`。 */
function favoriteVideoHost(item: FavoriteItem): EntryVideoHost {
  return {
    entry: favoriteEntry(item),
    feed: null,
    returnHref: `/favorites/${item.id}`,
  };
}

/** 与现有正文/视频/播客详情一致的署名行：来源徽标 · 作者 · 发布日期。 */
function FavoriteByline({ item }: { item: FavoriteItem }) {
  const sourceNames = useFavoriteFilterStore((state) => state.sourceNames);
  const meta = getFavoriteSourceMeta(item.source, sourceNames[item.source]);
  const publishedLabel = formatFavoriteDate(item.publishedAt);
  const fields: { key: string; node: ReactNode }[] = [
    {
      key: "source",
      node: (
        <span className={cn("rounded px-1.5 py-0.5 text-xs font-medium", meta.badgeClass)}>
          {meta.label}
        </span>
      ),
    },
  ];
  if (item.author) {
    fields.push({
      key: "author",
      node: item.authorUrl ? (
        <a
          href={item.authorUrl}
          target="_blank"
          rel="noopener noreferrer"
          className="min-w-0 truncate hover:text-foreground hover:underline"
        >
          {item.author}
        </a>
      ) : (
        <span className="min-w-0 truncate">{item.author}</span>
      ),
    });
  }
  if (publishedLabel) {
    fields.push({
      key: "date",
      node: (
        <span className="inline-flex items-center gap-1">
          <CalendarIcon className="size-3.5 shrink-0 opacity-60" />
          <span className="tabular-nums">{publishedLabel}</span>
        </span>
      ),
    });
  }
  return (
    <div className="mt-4 flex flex-wrap items-center gap-x-2.5 gap-y-2 text-[13px] leading-5 text-foreground/80">
      {fields.map((field, index) => (
        <Fragment key={field.key}>
          {index > 0 && <span className="text-muted-foreground/40">·</span>}
          {field.node}
        </Fragment>
      ))}
    </div>
  );
}

function FavoriteHeading({
  item,
  ai,
  showTranslation = false,
}: {
  item: FavoriteItem;
  ai?: FavoriteAIState | null;
  showTranslation?: boolean;
}) {
  const translatedTitle = showTranslation ? ai?.translatedTitle?.trim() : undefined;
  const title = translatedTitle || item.title || item.url;
  const repoAvatar = item.stats && item.coverUrl?.trim() ? item.coverUrl.trim() : "";
  return (
    <header>
      <div className="flex items-start gap-2.5">
        {repoAvatar && (
          <img
            src={repoAvatar}
            alt=""
            loading="lazy"
            referrerPolicy="no-referrer"
            className="mt-1 size-7 shrink-0 rounded-md object-cover"
            onError={(event) => {
              event.currentTarget.style.display = "none";
            }}
          />
        )}
        <h1
          title={translatedTitle ? item.title : undefined}
          className="min-w-0 text-[24px] font-semibold leading-[1.22] tracking-[-0.02em] text-foreground wrap-anywhere sm:text-[28px] sm:leading-[1.2]"
        >
          {title}
        </h1>
      </div>
      <FavoriteByline item={item} />
      <div aria-hidden="true" className="relative mt-5 h-px w-full bg-border/50">
        <span className="absolute left-0 top-1/2 h-[2px] w-10 -translate-y-1/2 rounded-full bg-primary" />
      </div>
    </header>
  );
}

/** 译文摘要优先、否则原文摘要；showTranslation 关闭时始终回退原文。 */
function favoriteSummary(
  item: FavoriteItem,
  ai: FavoriteAIState | null | undefined,
  showTranslation?: boolean,
): string | undefined {
  if (showTranslation) {
    const translated = ai?.translatedSummary?.trim();
    if (translated) return translated;
  }
  return item.summary;
}

/** 视频详情：复用视频视图的播放器切换（应用内播放 / 官方播放器 / 移动播放器）与直链播放器。 */
export function FavoriteVideoView({ item, scrollNode, ai, showTranslation }: FavoriteViewProps) {
  const { t } = useTranslation();
  const extraHosts = useUISettingKey("iframeVideoHosts") ?? [];
  const [biliPlayer, setBiliPlayer] = useState<BilibiliPlayerMode | "native">("native");
  const [isWide, setIsWide] = useState(false);
  const frameLoadedRef = useRef(false);
  useEffect(() => {
    setBiliPlayer("native");
    setIsWide(false);
  }, [item.id]);

  const isBilibili = isBilibiliUrl(item.url);
  const isDirect = isDirectVideoUrl(item.url);
  const directSrc = isDirect ? toAbsoluteUrl(item.url, item.url) ?? undefined : undefined;
  const poster = useAuthedImageUrl(
    item.coverUrl ? getProxiedImageUrl(item.coverUrl, item.url) : undefined,
  );
  const iframeSrc = !isDirect
    ? resolveIframeSrc(item.url, extraHosts, {
        bilibiliPlayer: biliPlayer === "mobile" ? "mobile" : "external",
      })
    : null;

  // 官方播放器被拒嵌/白屏时自动切移动播放页（与 VideoDetail 一致）。
  useEffect(() => {
    if (!isBilibili || biliPlayer !== "external" || !iframeSrc) return;
    frameLoadedRef.current = false;
    const timer = window.setTimeout(() => {
      if (!frameLoadedRef.current) setBiliPlayer("mobile");
    }, 10000);
    return () => window.clearTimeout(timer);
  }, [isBilibili, biliPlayer, iframeSrc]);

  const description = favoriteSummary(item, ai, showTranslation)?.trim() ?? "";

  return (
    <div
      className={cn(
        "mx-auto w-full px-4 py-4 sm:px-6",
        isWide ? "max-w-none" : "max-w-3xl",
      )}
    >
      {!isDirect && !(isBilibili && biliPlayer === "native") ? (
        <div className="mb-2 flex items-center justify-end">
          <button
            type="button"
            onClick={() => setIsWide((value) => !value)}
            aria-label={isWide ? t("video.exit_wide") : t("video.wide")}
            aria-pressed={isWide}
            title={isWide ? t("video.exit_wide") : t("video.wide")}
            className={cn(
              "inline-flex size-8 items-center justify-center rounded-full border border-border/60 bg-card/60 transition-colors hover:bg-secondary focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
              isWide
                ? "bg-item-active text-foreground"
                : "text-muted-foreground hover:text-foreground",
            )}
          >
            <WideIcon active={isWide} />
          </button>
        </div>
      ) : null}

      <EntryVideoContext.Provider value={favoriteVideoHost(item)}>
      <div className="group/player relative">
        {isDirect && directSrc ? (
          <ArticleVideo
            src={directSrc}
            poster={poster}
            showSource={false}
            wide={isWide}
            onToggleWide={() => setIsWide((value) => !value)}
            wideLabel={t("video.wide")}
            exitWideLabel={t("video.exit_wide")}
            className="my-0"
          />
        ) : isBilibili && biliPlayer === "native" ? (
          <BiliNativePlayer
            entryUrl={item.url}
            poster={poster}
            wide={isWide}
            onToggleWide={() => setIsWide((value) => !value)}
            className="my-0"
          />
        ) : iframeSrc ? (
          <ArticleIframe
            src={item.url}
            bilibiliPlayer={biliPlayer === "mobile" ? "mobile" : "external"}
            allowPopups={!isBilibili}
            onLoad={() => {
              frameLoadedRef.current = true;
            }}
            className="my-0"
          />
        ) : (
          <div className="relative flex aspect-video w-full flex-col items-center justify-center gap-2 overflow-hidden rounded-xl bg-black text-muted-foreground">
            {poster && (
              <img
                src={poster}
                alt=""
                className="absolute inset-0 size-full object-cover opacity-40"
              />
            )}
            <VideoIcon className="relative size-10" />
            <span className="relative text-xs">{t("video.no_thumbnail")}</span>
          </div>
        )}
      </div>
      </EntryVideoContext.Provider>

      <div className="mt-5">
        <FavoriteHeading item={item} ai={ai} showTranslation={showTranslation} />
      </div>

      {description ? (
        <p className="mt-3 whitespace-pre-line text-sm leading-relaxed text-foreground/80">
          {description}
        </p>
      ) : (
        <p className="mt-3 text-sm text-muted-foreground">{t("favorites.no_summary")}</p>
      )}

      {isBilibili && !isDirect ? (
        <div className="mt-4 flex flex-wrap gap-2">
          <div className="inline-flex items-center gap-1 rounded-full border border-border/60 bg-card/50 p-0.5">
            {(["native", "external", "mobile"] as const).map((mode) => (
              <Button
                key={mode}
                variant={biliPlayer === mode ? "secondary" : "ghost"}
                size="sm"
                onPress={() => setBiliPlayer(mode)}
              >
                {t(`video.player_mode_${mode}`)}
              </Button>
            ))}
          </div>
        </div>
      ) : null}

      <PluginSidebar
        surface="entry.detail.sidebar"
        entry={favoritePluginEntry(item)}
        selection={{ entryIds: [`favorite:${item.id}`] }}
      />
      <EntryCommentSlot key={`favorite:${item.id}`} entry={favoritePluginEntry(item)} scrollNode={scrollNode} />
    </div>
  );
}

/** 播客详情：走播客视图（封面 + 节目信息 + 播客播放器面板 + 简介）；原「音乐」形态已并入这里。 */
export function FavoritePodcastView({ item, scrollNode, ai, showTranslation }: FavoriteViewProps) {
  const { t } = useTranslation();
  const { data: content, isLoading, isError, error, refetch } =
    useFavoriteContent(item.id, true);
  const contentErrorText =
    error instanceof Error && error.message.trim()
      ? error.message.trim()
      : t("favorites.content_load_failed");
  const cover = useAuthedImageUrl(
    item.coverUrl ? getProxiedImageUrl(item.coverUrl, item.url) : undefined,
  );
  const audioUrl = content?.audioUrl?.trim() ?? "";
  const syntheticEntry = useMemo<Entry>(
    () => ({
      id: `favorite:${item.id}`,
      feedId: "",
      title: item.title || item.url,
      url: content?.audioReferer || item.url,
      thumbnailUrl: item.coverUrl,
      durationSeconds:
        content?.durationSeconds && content.durationSeconds > 0
          ? Math.round(content.durationSeconds)
          : undefined,
      enclosureUrl: audioUrl || undefined,
      enclosureType: audioUrl ? "audio/mpeg" : undefined,
      author: item.author,
      publishedAt: item.publishedAt,
      read: true,
      starred: false,
      muted: false,
      createdAt: item.savedAt,
      updatedAt: item.savedAt,
    }),
    [item, content?.audioReferer, content?.durationSeconds, audioUrl],
  );

  return (
    <div className="mx-auto w-full max-w-2xl px-4 py-5 sm:px-6">
      <header className="flex flex-col items-center gap-5 text-center sm:flex-row sm:items-end sm:text-left">
        <div className="relative size-36 shrink-0 overflow-hidden rounded-2xl bg-secondary/70 shadow-sm">
          {cover ? (
            <img
              src={cover}
              alt=""
              referrerPolicy="no-referrer"
              className="size-full object-cover"
            />
          ) : (
            <div className="flex size-full items-center justify-center text-emerald-600 dark:text-emerald-300">
              <HeadphonesIcon className="size-12" />
            </div>
          )}
        </div>
        <div className="min-w-0 flex-1">
          <div className="text-xs font-medium text-muted-foreground">
            {t("favorites.podcast_card_label")}
          </div>
          <FavoriteHeading item={item} ai={ai} showTranslation={showTranslation} />
        </div>
      </header>

      <div className="mt-6">
        {isLoading ? (
          <div className="flex items-center justify-center gap-2 rounded-2xl border border-border bg-card p-6 text-sm text-muted-foreground">
            <LoaderCircle className="size-4 animate-spin" />
            {t("favorites.content_loading")}
          </div>
        ) : (
          <>
            {!audioUrl ? (
              <div className="mb-3 flex flex-wrap items-center gap-2 rounded-xl border border-border/60 bg-secondary/30 px-3 py-2 text-xs text-muted-foreground">
                <span className="min-w-0 flex-1 break-words">
                  {isError
                    ? contentErrorText
                    : t("favorites.audio_unavailable")}
                </span>
                <Button
                  size="sm"
                  variant="ghost"
                  className="h-7 rounded-lg px-2 text-xs"
                  onPress={() => void refetch()}
                >
                  {t("favorites.article_retry")}
                </Button>
              </div>
            ) : null}
            <PodcastPlayerPanel entry={syntheticEntry} />
          </>
        )}
      </div>

      <section className="mt-7 border-t border-border/40 pt-6">
        <h2 className="text-sm font-semibold text-foreground">
          {t("podcast.show_notes")}
        </h2>
        {favoriteSummary(item, ai, showTranslation) ? (
          <div className="mt-2 whitespace-pre-line text-[14px] leading-7 text-foreground/85">
            {favoriteSummary(item, ai, showTranslation)}
          </div>
        ) : (
          <p className="mt-2 text-sm text-muted-foreground">
            {t("podcast.no_notes")}
          </p>
        )}
      </section>

      <PluginSidebar
        surface="entry.detail.sidebar"
        entry={favoritePluginEntry(item)}
        selection={{ entryIds: [`favorite:${item.id}`] }}
      />
      <EntryCommentSlot key={`favorite:${item.id}`} entry={favoritePluginEntry(item)} scrollNode={scrollNode} />
    </div>
  );
}

/** 文章详情：按需抓取原文，复用正文阅读排版（ArticleProse）加载全文。 */
export function FavoriteArticleView({ item, scrollNode, ai, showTranslation }: FavoriteViewProps) {
  const { t } = useTranslation();
  const { data: content, isLoading, isError, error, refetch } =
    useFavoriteContent(item.id, true);
  const contentErrorText =
    error instanceof Error && error.message.trim()
      ? error.message.trim()
      : t("favorites.content_load_failed");
  const translatedContent = showTranslation ? ai?.translatedContent?.trim() : undefined;
  const html = translatedContent || (content?.content?.trim() ?? "");

  return (
    <div className="entry-content mx-auto w-full max-w-[clamp(45ch,60vw,65ch)] px-4 py-5 sm:px-5">
      <div className="mb-6">
        <FavoriteHeading item={item} ai={ai} showTranslation={showTranslation} />
      </div>

      {isLoading ? (
        <div className="flex items-center justify-center gap-2 py-12 text-sm text-muted-foreground">
          <LoaderCircle className="size-4 animate-spin" />
          {t("favorites.content_loading")}
        </div>
      ) : html ? (
        <ArticleProse
          content={html}
          articleUrl={item.url}
          host={favoriteVideoHost(item)}
        />
      ) : (
        <>
          <div className="mb-4 flex flex-wrap items-center gap-2 rounded-xl border border-border/60 bg-secondary/30 px-3 py-2 text-xs text-muted-foreground">
            <span className="min-w-0 flex-1 break-words">
              {isError
                ? contentErrorText
                : t("favorites.article_load_failed")}
            </span>
            <Button
              size="sm"
              variant="ghost"
              className="h-7 rounded-lg px-2 text-xs"
              onPress={() => void refetch()}
            >
              {t("favorites.article_retry")}
            </Button>
          </div>
          {favoriteSummary(item, ai, showTranslation) ? (
            <p className="whitespace-pre-wrap break-words text-[15px] leading-7 text-foreground/85">
              {favoriteSummary(item, ai, showTranslation)}
            </p>
          ) : (
            <p className="text-sm text-muted-foreground">
              {t("favorites.no_summary")}
            </p>
          )}
        </>
      )}

      <div className="mt-8">
        <PluginSidebar
          surface="entry.detail.sidebar"
          entry={favoritePluginEntry(item)}
          selection={{ entryIds: [`favorite:${item.id}`] }}
        />
        <EntryCommentSlot key={`favorite:${item.id}`} entry={favoritePluginEntry(item)} scrollNode={scrollNode} />
      </div>
    </div>
  );
}

/** 其他形态：社交/图文卡片式展示，不强制跳原站。 */
export function FavoriteOtherView({ item, scrollNode, ai, showTranslation }: FavoriteViewProps) {
  const { t } = useTranslation();
  const cover = useAuthedImageUrl(
    item.coverUrl ? getProxiedImageUrl(item.coverUrl, item.url) : undefined,
  );
  return (
    <div className="mx-auto w-full max-w-3xl px-4 py-5 sm:px-6">
      {cover ? (
        <div className="mb-5 overflow-hidden rounded-2xl bg-secondary/60">
          <img
            src={cover}
            alt=""
            referrerPolicy="no-referrer"
            className="max-h-[420px] w-full object-cover"
          />
        </div>
      ) : null}
      <FavoriteHeading item={item} ai={ai} showTranslation={showTranslation} />
      {favoriteSummary(item, ai, showTranslation) ? (
        <p className="mt-4 whitespace-pre-wrap break-words text-[15px] leading-7 text-foreground/85">
          {favoriteSummary(item, ai, showTranslation)}
        </p>
      ) : (
        <p className="mt-4 text-sm text-muted-foreground">
          {t("favorites.no_summary")}
        </p>
      )}
      <div className="mt-8">
        <PluginSidebar
          surface="entry.detail.sidebar"
          entry={favoritePluginEntry(item)}
          selection={{ entryIds: [`favorite:${item.id}`] }}
        />
        <EntryCommentSlot key={`favorite:${item.id}`} entry={favoritePluginEntry(item)} scrollNode={scrollNode} />
      </div>
    </div>
  );
}
