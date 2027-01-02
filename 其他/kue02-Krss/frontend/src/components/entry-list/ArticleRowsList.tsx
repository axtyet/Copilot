import { useMemo } from "react";
import { useTranslation } from "react-i18next";
import { ImageOff } from "lucide-react";
import { AuthedImage } from "@/components/ui/authed-image";
import { FeedIconBadges } from "@/components/feed/FeedIconBadges";
import {
  ContextMenu,
  ContextMenuTrigger,
} from "@/components/ui/context-menu";
import { useFeedMenuActions } from "@/hooks/useFeedMenuActions";
import { useUISettingKey } from "@/hooks/useUISettings";
import { EntryCardBlur } from "@/components/entry-card/EntryCardBlur";
import { useTranslationStore } from "@/stores/translation-store";
import { getEntryImages } from "@/lib/extract-images";
import { formatRelativeTime } from "@/lib/date-utils";
import { cn } from "@/lib/utils";
import type { Entry, Feed } from "@/types/api";
import { EntryContextMenuContent } from "./EntryListItem";
import { EntryListPluginActions } from "./EntryListPluginActions";
import { RowQuickActions } from "./RowQuickActions";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "./EntryFeedbackButtons";
import { UnreadIndicator, unreadRowClass } from "./unread-indicator";
import { MachineTranslatedBadge } from "./machine-translated-badge";
import { EntryBriefLine } from "./EntryBriefLine";

interface ArticleRowsListRowProps {
  entry: Entry;
  feed?: Feed;
  /** 行点击 → 打开正文（第三栏 / 覆盖层） */
  onSelectEntry?: (entryId: string) => void;
  /** 当前选中的条目 id（给行加选中态高亮） */
  selectedEntryId?: string | null;
  /** 右键「标记上方为已读」（父级按当前列表顺序算上面有哪些） */
  onMarkAboveEntry?: (entryId: string) => void;
  /** 手机档：右键菜单在移动端不启用 */
  isMobile?: boolean;
  /** 该订阅未读数（给「未读数」档角标用；圆点档不需要） */
  feedUnreadCount?: number;
  /** 目标翻译语言（由 EntryList 统一算好传入，避免每行各订阅一次 useAISettings） */
  targetLanguage?: string;
}

/**
 * 文章「列表」布局的单行（内部值 rows）。
 *
 * 结构同图片「悬停大图」的行（缩略图 + 标题 + 元信息），但**去掉悬停浮层大图**——
 * 图片悬停行（HoverImg）的行本身其实没有缩略图，故这里单独做一套紧凑行。
 * 每行：左侧 64×64 缩略图（无图退占位），右侧标题（最多两行）+ 来源图标 · 来源名 · 相对时间。
 * 纯展示 + 点击选条目，不放任何 hover 浮层。独立导出以便虚拟列表复用（性能，见 EntryList）。
 */
export function ArticleRowsListRow({
  entry,
  feed,
  onSelectEntry,
  selectedEntryId,
  onMarkAboveEntry,
  isMobile = false,
  feedUnreadCount,
  targetLanguage,
}: ArticleRowsListRowProps) {
  const { t } = useTranslation();
  const unreadStyle = useUISettingKey("unreadStyle");
  const feedMenu = useFeedMenuActions();
  const feedMenuFolders = useMemo(
    () =>
      feed
        ? (feedMenu.folders ?? []).filter((folder) => folder.type === feed.type)
        : [],
    [feed, feedMenu.folders],
  );
  const thumbnail = useMemo(() => {
    const images = getEntryImages(entry.thumbnailUrl, entry.content, entry.url);
    return images[0];
  }, [entry.thumbnailUrl, entry.content, entry.url]);
  const time = entry.publishedAt
    ? formatRelativeTime(entry.publishedAt, t)
    : "";
  const selected = entry.id === selectedEntryId;
  const isUnread = !entry.read;
  const feedName = feed?.title ?? "";

  /**
   * 译文标题直接读 store（与 EntryListItem 同口径）：
   * - 正文页手动翻译也会写 store，列表要能立刻看到；
   * - 用户手动关掉的条目 `getTranslation` 因 disabled 返回 undefined，不会误顶译文；
   * - 阅读模式开时正文写的是 `${language}:readability` 槽，这里回退读它。
   */
  const translation = useTranslationStore((state) =>
    targetLanguage
      ? state.getTranslation(entry.id, targetLanguage) ??
        state.getTranslation(entry.id, targetLanguage, true)
      : undefined,
  );
  // 只有真的拿到译文标题才顶替原文 / 显示徽章；紧凑列表不显示「翻译中 / 失败」噪音。
  const translatedTitle = translation?.title;
  const displayTitle = translatedTitle ?? entry.title;

  return (
    <ContextMenu>
      <ContextMenuTrigger asChild disabled={isMobile}>
        <div
          role="button"
          tabIndex={0}
          data-entry-id={entry.id}
          data-selected={selected ? "true" : undefined}
          aria-current={selected ? "true" : undefined}
          onClick={() => onSelectEntry?.(entry.id)}
          onKeyDown={(event) => {
            if (event.target !== event.currentTarget) return;
            if (event.key === "Enter" || event.key === " ") {
              event.preventDefault();
              onSelectEntry?.(entry.id);
            }
          }}
          className={cn(
            "group mx-2 my-0.5 flex w-[calc(100%-1rem)] items-stretch gap-3 rounded-[10px] border border-transparent px-2 py-2.5 text-left transition-[background-color,border-color,box-shadow] duration-150 hover:bg-item-hover [contain:layout]",
            selected && "bg-item-hover",
            unreadRowClass(isUnread, !!entry.starred, selected, unreadStyle),
          )}
        >
      <EntryCardBlur
        entryId={entry.id}
        className="flex min-w-0 flex-1 items-stretch gap-3 p-2"
      >
      <RowQuickActions entry={entry} className="self-center" />
      <UnreadIndicator unread={isUnread} count={feedUnreadCount} className="shrink-0">
      <div className="relative size-16 shrink-0 overflow-hidden rounded-md bg-muted">
        {thumbnail ? (
          <AuthedImage
            src={thumbnail}
            alt=""
            loading="lazy"
            decoding="async"
            className="size-full object-cover"
          />
        ) : (
          <div className="flex size-full items-center justify-center text-muted-foreground">
            <ImageOff className="size-5" />
          </div>
        )}
      </div>
      </UnreadIndicator>
      <div className="flex min-w-0 flex-1 flex-col justify-center gap-1">
        {/* 标题 + 译文徽章：徽章不能放进 line-clamp 的标题块内（长标题占满两行时
            会被裁掉）；用 flex 让它贴标题行右端、始终可见。 */}
        <div className="flex items-start gap-1">
          <div className="line-clamp-2 min-w-0 flex-1 text-sm font-medium leading-snug text-foreground">
            {displayTitle || entry.url || ""}
          </div>
          {translatedTitle && (
            <MachineTranslatedBadge state="done" className="mt-0.5 shrink-0" />
          )}
        </div>
        <EntryBriefLine entryId={entry.id} dimmed={!isUnread} className="mt-0.5" />
        <div className="flex min-w-0 items-center gap-1.5 text-xs text-muted-foreground">
          {feed && (
            <FeedIconBadges
              feed={feed}
              placement="entry"
              size={14}
              className="shrink-0"
            />
          )}
          {feedName && <span className="truncate">{feedName}</span>}
          {feedName && time && <span aria-hidden="true">·</span>}
          {time && <span className="shrink-0">{time}</span>}
        </div>
      </div>
        <EntryFeedbackButtons
          entry={entry}
          className={cn("self-center", entryFeedbackHoverClass)}
        />
        {/* 插件行内动作挂点；无贡献时零残留 */}
        <EntryListPluginActions entry={entry} className="self-center" />
      </EntryCardBlur>
        </div>
      </ContextMenuTrigger>
      <EntryContextMenuContent
        entry={entry}
        feed={feed}
        feedActions={feedMenu}
        feedFolders={feedMenuFolders}
        onMarkAbove={
          onMarkAboveEntry ? () => onMarkAboveEntry(entry.id) : undefined
        }
      />
    </ContextMenu>
  );
}

interface ArticleRowsListProps {
  items: { entry: Entry; feed?: Feed }[];
  /** 行点击 → 打开正文（第三栏 / 覆盖层） */
  onSelectEntry?: (entryId: string) => void;
  /** 当前选中的条目 id（给行加选中态高亮） */
  selectedEntryId?: string | null;
  onMarkAboveEntry?: (entryId: string) => void;
  isMobile?: boolean;
  /** 目标翻译语言（直接透传给行，供单测/非 EntryList 调用方使用） */
  targetLanguage?: string;
}

/** 文章「列表」布局的非虚拟列表容器（小列表 / 单测直接用）。 */
export function ArticleRowsList({
  items,
  onSelectEntry,
  selectedEntryId,
  onMarkAboveEntry,
  isMobile,
  targetLanguage,
}: ArticleRowsListProps) {
  return (
    <ul className="w-full" data-testid="article-rows-list">
      {items.map(({ entry, feed }) => (
        <li key={entry.id}>
          <ArticleRowsListRow
            entry={entry}
            feed={feed}
            onSelectEntry={onSelectEntry}
            selectedEntryId={selectedEntryId}
            onMarkAboveEntry={onMarkAboveEntry}
            isMobile={isMobile}
            targetLanguage={targetLanguage}
          />
        </li>
      ))}
    </ul>
  );
}
