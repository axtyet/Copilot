import { useMemo } from "react";
import { useTranslation } from "react-i18next";
import { FeedIconBadges } from "@/components/feed/FeedIconBadges";
import {
  ContextMenu,
  ContextMenuTrigger,
} from "@/components/ui/context-menu";
import { useFeedMenuActions } from "@/hooks/useFeedMenuActions";
import { useMobileLongPress } from "@/hooks/useMobileLongPress";
import { useUISettingKey } from "@/hooks/useUISettings";
import { EntryCardBlur } from "@/components/entry-card/EntryCardBlur";
import { useTranslationStore } from "@/stores/translation-store";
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

interface ArticlePlainListRowProps {
  entry: Entry;
  feed?: Feed;
  /** 行点击 → 打开正文（第三栏 / 合列内联） */
  onSelectEntry?: (entryId: string) => void;
  /** 当前选中的条目 id（给行加选中态高亮） */
  selectedEntryId?: string | null;
  /** 右键「标记上方为已读」（父级按当前列表顺序算上面有哪些） */
  onMarkAboveEntry?: (entryId: string) => void;
  /** 手机档：右键菜单在移动端不启用（与条目卡片一致，走长按操作面板） */
  isMobile?: boolean;
  /** 手机档长按行 → 打开条目操作面板（触点用于「长按位置浮层」） */
  onLongPress?: (
    entry: Entry,
    point: { x: number; y: number },
  ) => void;
  /** 该订阅未读数（给「未读数」档角标用；圆点档不需要） */
  feedUnreadCount?: number;
  /** 目标翻译语言（由 EntryList 统一算好传入，避免每行各订阅一次 useAISettings） */
  targetLanguage?: string;
}

/**
 * 文章「列表」布局的单行（内部值 inoreader，用户命名「Inoreader列表」）。
 *
 * 形态照 Inoreader 的列表：**来源小图标 + 加粗标题 + 右侧「来源 · 时间」**，
 * 无缩略图、无摘要、无悬停浮层 —— 就是图片视图「悬停大图」的行去掉悬停效果。
 * 纯展示 + 点击选条目；右键复用条目卡片同一套菜单（`EntryContextMenuContent`），
 * 独立导出以便虚拟列表复用（同 ArticleRowsListRow）。
 */
export function ArticlePlainListRow({
  entry,
  feed,
  onSelectEntry,
  selectedEntryId,
  onMarkAboveEntry,
  isMobile = false,
  onLongPress,
  feedUnreadCount,
  targetLanguage,
}: ArticlePlainListRowProps) {
  const { t } = useTranslation();
  const longPress = useMobileLongPress(
    isMobile,
    onLongPress ? (point) => onLongPress(entry, point) : undefined,
    { allowButtonRoot: true },
  );
  const unreadStyle = useUISettingKey("unreadStyle");
  const articleListRowHeight = useUISettingKey("articleListRowHeight");
  const articleMobileFullTitle = useUISettingKey("articleMobileFullTitle");
  const comfortable = articleListRowHeight === "comfortable";
  const feedMenu = useFeedMenuActions();
  const feedMenuFolders = useMemo(
    () =>
      feed
        ? (feedMenu.folders ?? []).filter((folder) => folder.type === feed.type)
        : [],
    [feed, feedMenu.folders],
  );
  const time = entry.publishedAt
    ? formatRelativeTime(entry.publishedAt, t)
    : "";
  const selected = entry.id === selectedEntryId;
  const isUnread = !entry.read;
  const feedName = feed?.title ?? "";
  const meta = [feedName, time].filter(Boolean).join(" · ");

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
          data-entry-card
          data-long-press-root
          {...longPress.touchHandlers}
          data-selected={selected ? "true" : undefined}
          aria-current={selected ? "true" : undefined}
          onClick={() => {
            if (longPress.consumeClick()) return;
            onSelectEntry?.(entry.id);
          }}
          onKeyDown={(event) => {
            if (event.target !== event.currentTarget) return;
            if (event.key === "Enter" || event.key === " ") {
              event.preventDefault();
              if (!longPress.consumeClick()) onSelectEntry?.(entry.id);
            }
          }}
          /* 尺度照图片「悬停大图」的行实测值：padding 10px 16px、标题 14.5px/500、
             行高 1.45、图标 16px、右侧元信息 12px 且距标题 12px（gap 8 + ml 4） */
          className={cn(
            "group mx-2 my-0.5 flex w-[calc(100%-1rem)] items-center gap-2 rounded-[10px] border border-transparent px-2 text-left transition-[background-color,border-color,box-shadow] duration-150 hover:bg-item-hover [contain:layout]",
            comfortable ? "py-[10px]" : "py-[4px]",
            selected && "bg-item-hover",
            unreadRowClass(isUnread, !!entry.starred, selected, unreadStyle),
          )}
        >
          <EntryCardBlur
            entryId={entry.id}
            className="flex min-w-0 flex-1 items-center gap-2 p-2"
          >
          {/* 已读/未读 + 星标：固定在来源图标左侧（用户 2026-11-24 要求） */}
          <RowQuickActions entry={entry} />
          {/* 未读标记沿用全站那套（设置 → 外观 → 阅读 →「未读标记」）：
              圆点/角标挂在来源小图标左上角，变灰档整行降透明度 */}
          <UnreadIndicator
            unread={isUnread}
            count={feedUnreadCount}
            className="shrink-0"
          >
            {feed ? (
              <FeedIconBadges
                feed={feed}
                placement="entry"
                size={16}
                className="shrink-0"
              />
            ) : (
              <span className="inline-block size-4 shrink-0" />
            )}
          </UnreadIndicator>

            <div className="min-w-0 flex-1">
            {/* 标题 + 译文徽章：徽章不放进 truncate 的标题块内，否则长标题截断时
                徽章会被一起裁掉；用 flex 让徽章始终可见、贴在标题行右端。 */}
            <div className="flex items-center gap-1">
              <span
                className={cn(
                  "min-w-0 flex-1 text-foreground",
                  articleMobileFullTitle
                    ? "whitespace-normal sm:truncate"
                    : "truncate",
                  comfortable
                    ? "text-[15px] font-normal leading-[1.5]"
                    : "text-[14.5px] font-medium leading-[1.45]",
                )}
              >
                {displayTitle || entry.url || ""}
              </span>
              {translatedTitle && (
                <MachineTranslatedBadge state="done" className="shrink-0" />
              )}
            </div>
            {meta && articleMobileFullTitle && (
              <span className="mt-0.5 block truncate text-xs text-muted-foreground sm:hidden">
                {meta}
              </span>
            )}
            </div>
            {meta && (
              <span
                className={cn(
                  "ml-1 shrink-0 text-xs text-muted-foreground",
                  articleMobileFullTitle ? "hidden sm:block" : "block",
                )}
              >
                {meta}
              </span>
            )}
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
