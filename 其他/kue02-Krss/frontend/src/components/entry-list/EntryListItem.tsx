import { forwardRef, memo, useEffect, useRef, useState, useMemo } from "react";
import { useTranslation } from "react-i18next";
import { EntryRuleBadge } from "./EntryRuleBadge";
import { EntryReasonChips } from "./EntryReasonChips";
import { RecommendSourceRow } from "@/components/recommend/RecommendSourceRow";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "./EntryFeedbackButtons";
import {
  ChevronDown,
  ChevronsUp,
  Clock,
  ExternalLink,
  Globe,
  Link2,
  Star,
  ThumbsUp,
} from "lucide-react";
import { BellOff, ShieldOff, Sparkles, Wand2 } from "lucide-react";
import { Ripple } from "m3-ripple";
import { cn } from "@/lib/utils";
import { formatRelativeTime } from "@/lib/date-utils";
import { stripHtml } from "@/lib/html-utils";
import { estimateReadingMinutes } from "@/lib/reading-time";
import { getEntryImages } from "@/lib/extract-images";
import { useImagePreviewStore } from "@/stores/image-preview-store";
import { useTranslationStore } from "@/stores/translation-store";
import { FeedIcon } from "@/components/ui/feed-icon";
import { FeedIconBadges } from "@/components/feed/FeedIconBadges";
import { useFeedBadgeViewInStack } from "@/hooks/useFeedBadgeViewInStack";
import { useEntrySourceJump } from "./entry-source-jump";
import { MarqueeText } from "@/components/ui/marquee-text";
import {
  ContextMenu,
  ContextMenuContent,
  ContextMenuItem,
  ContextMenuSeparator,
  ContextMenuTrigger,
} from "@/components/ui/context-menu";
import { useUISettingKey } from "@/hooks/useUISettings";
import { useReadingFontFace } from "@/hooks/useReadingFontFace";

import { EntryCardBlur } from "@/components/entry-card/EntryCardBlur";
import {
  UnreadIndicator,
  unreadRowClass,
} from "@/components/entry-list/unread-indicator";
import {
  useMarkAsRead,
  useMarkAsStarred,
  useMoreLikeEntry,
} from "@/hooks/useEntries";
import { readToggleAction } from "@/components/entry-list/read-toggle-action";
import {
  FeedContextMenuItems,
  type FeedMenuActions,
} from "@/components/feed/FeedContextMenuItems";
import { useFeedMenuActions } from "@/hooks/useFeedMenuActions";
import { useUnmuteEntry, useCreateFilterException } from "@/hooks/useFilters";
import { showToast } from "@/stores/toast-store";
import { useEntryBriefStore } from "@/stores/entry-brief-store";
import { regenerateEntryBriefForEntry } from "@/services/entry-brief-client";
import { EntryBriefLine } from "./EntryBriefLine";
import { PluginSlot } from "@/plugins/PluginSlot";
import { AreaMount } from "@/plugins/AreaHost";
import { EntryListPluginActions } from "./EntryListPluginActions";
import { useTargetOps } from "@/plugins/useTargetOps";
import { openFilterEditorForEntry } from "@/stores/filter-editor-store";
import { useAutoReadable } from "@/hooks/useAutoReadable";
import { stripDuplicatedTitle } from "@/lib/strip-duplicated-title";
import { stripContentImages } from "@/lib/strip-content-images";
import {
  extractContentMedia,
} from "@/lib/extract-content-media";
import { getProxiedImageUrl } from "@/lib/image-proxy";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import { SocialMediaGallery } from "@/components/entry-list/SocialMediaGallery";
import { parseSocialSource } from "@/lib/social-source";
import { removeContentSeparators, splitSocialQuote } from "@/lib/social-content";
import { copyToClipboard } from "@/stores/toast-store";
import {
  isRecoverableProxyUrl,
  renewProxyCookie,
  withProxyCacheBust,
} from "@/lib/proxy-image-recovery";
import { useInView } from "@/hooks/useInView";
import { ArticleContent } from "@/components/ui/article-content";
import { EntryVideoContext } from "@/components/ui/entry-video-context";
import { MachineTranslatedBadge } from "./machine-translated-badge";
import { QualityBadges } from "./quality-badges";
import { ContentTypeBadge } from "@/components/ui/content-type-badge";
import { resolveReadingFontPair } from "@/lib/reading-fonts";
import { useMobileLongPress } from "@/hooks/useMobileLongPress";
import type { Entry, Feed, Folder, ListViewType } from "@/types/api";

const URL_PATTERN = /\bhttps?:\/\/\S+/i;

/**
 * 点击目标是否落在正文视频里（任务 3）。
 *
 * 视频由 videojs 包成 `<div data-slot="article-video">`，里面有大播放按钮和各种控件，
 * 点击子元素时 `event.target` 未必是 `<video>` 本身，所以用 `closest` 判定容器；
 * 同时兜底裸 `<video>`。命中后调用方直接 `return`（不开正文），且不 `preventDefault`，
 * 让 videojs 自己起播 —— 试过在 capture 阶段 `stopPropagation`，会连播放键一起吞掉。
 */
const VIDEO_SLOT_SELECTOR = '[data-slot="article-video"]';
export function isVideoClickTarget(target: EventTarget | null): boolean {
  // 用 Element 而不是 HTMLElement：大播放键的图标是 <svg>/<path>（SVGElement），
  // 点在图标的实心处时 event.target 不是 HTMLElement，用 HTMLElement 判定会漏。
  if (!(target instanceof Element)) return false;
  return (
    target.tagName === "VIDEO" || target.closest(VIDEO_SLOT_SELECTOR) !== null
  );
}

interface EntryListItemProps {
  /** 13-3：该订阅的未读条数（未读角标选「未读数」时用；由 EntryList 从已有查询传下来，叶子组件不自己发请求） */
  feedUnreadCount?: number;
  entry: Entry;
  feed?: Feed;
  isSelected: boolean;
  /**
   * 选中回调。收 entryId 而不是闭包 —— 父级因此能传 `useCallback` 出来的稳定引用，
   * memo 才拦得住列表级状态变化带来的全量重渲染。
   */
  onClick: (entryId: string) => void;
  autoTranslate?: boolean;
  targetLanguage?: string;
  /** 社交媒体视图（第四类内容）：时间线式铺开正文，而不是卡片列表 */
  social?: boolean;
  /** 当前列表所属内容类型（内嵌视频小窗登记会话时作为已读判定视图） */
  contentType?: ListViewType;
  /**
   * 社交媒体视图离屏时是否降级为轻量占位（默认 true）。
   *
   * 非虚拟路径下社交列表整份都在 DOM 里，离屏卡片需要占位来省掉正文解析；
   * 而移动端社交已接入虚拟容器，容器本身只挂可视 + overscan 行，此时不需要
   * 再叠一层固定 600px 占位（会虚高总高度），虚拟分支传 false。
   */
  deferSocialOffscreen?: boolean;
  /** 移动端：长按打开条目操作面板 */
  isMobile?: boolean;
  /** 长按条目回调（由列表统一渲染操作面板；带上触点用于「长按位置浮层」） */
  onLongPress?: (entry: Entry, point: { x: number; y: number }) => void;
  /** 社交媒体视图下：正文过短时自动抓正文（按视图设置） */
  fetchReadable?: boolean;
  /** 社交媒体视图下：长贴默认展开（按视图设置） */
  autoExpandLong?: boolean;
  /** 推荐视图：来源/作者行显示所属视图/类型标签（普通视图不显示） */
  showContentTypeBadge?: boolean;
  /**
   * 推荐视图文章卡：订阅头像独立成左列，全部内容（源名/时间行、标题、摘要、
   * 缩略图等）都排在头像右侧的同一个内容列里，头像左列下方不再压内容。
   * 默认 false —— 普通文章列表保持原有「来源行顶满宽 + 标题摘要/右图」布局不变。
   */
  avatarAside?: boolean;
  /** 24-5：右键「标记上方为已读」（父级按当前列表顺序算上面有哪些） */
  onMarkAboveEntry?: (entryId: string) => void;
  /**
   * 52-4：点「订阅源名称 / 图标」→ 第一栏选中该订阅（行为见 `useEntrySourceJump`）。
   * 不传则来源行保持原样不可点。
   */
  onSelectFeedFromEntry?: (feedId: string) => void;
  /** 推荐视图：是否显示「感兴趣 / 不感兴趣」反馈按钮；默认显示（推荐流外可整体关闭） */
  showFeedback?: boolean;
  style?: React.CSSProperties;
  "data-index"?: number;
  "data-entry-id"?: string;
}

/**
 * 文章列表卡片 —— Nextflux 样式
 *
 * 视觉要点（对齐 Nextflux 的 ArticleCard）：
 *   - 圆角卡片 + 选中时浮起（柔影 shadow-nf），未选中时无边框
 *   - 右侧方形缩略图（无图则整块隐藏，不占位）
 *   - 未读 = 深色粗体标题，已读 = 整体降透明度
 *   - 顶部来源行（favicon + 源名 + 相对时间）、底部阅读时长
 */
/** 社交媒体视图里长贴折叠高度（对齐 Folo 的 collapsedHeight = 300）。
 * 通知视图的「长贴自动展开」复用同一判据（见 NotificationTimeline），保持语义一致。 */
export const SOCIAL_COLLAPSED_PX = 300;
/** 判定长贴时的容差（Folo 原实现里的 `300 + 8`）。
 *  通知视图的「长贴自动展开」必须连容差一起复用，否则 300~308px 的条目两边结论会相反。 */
export const SOCIAL_CLIPPED_SLACK_PX = 8;
const SOCIAL_COLLAPSED_HEIGHT = `${SOCIAL_COLLAPSED_PX}px`;
/** Folo 的 mask-b-2xl：只在最后 90px 做淡出 */
const SOCIAL_COLLAPSE_MASK =
  "linear-gradient(to bottom, #000 calc(100% - 90px), transparent)";
/**
 * 社交卡片离屏占位的最小高度（约一张卡的高度）。
 *
 * 社交视图没有虚拟化，整列表都在 DOM 里；离屏卡片先渲染这个空占位，等进入
 * 视口再挂真实内容。给足最小高度是为了让滚动条与行位置稳定，进入视口时
 * 不会因为「0 高 → 满高」把可见内容顶得跳动。
 */
const SOCIAL_PLACEHOLDER_MIN_HEIGHT = 600;

/**
 * 条目卡片的右键菜单。
 *
 * 四条（23-2 加了第一条「标为已读 / 标为未读」）：
 *   - 「标为已读 / 标为未读」与正文工具栏、社交条目的悬停操作条**共用一份定义**
 *     （`read-toggle-action.tsx`），图标与行为三处一致；
 *   - 「取消静音」只在条目确实被静音时出现（撤销规则写上去的 muted 标记）；
 *   - 「豁免这类内容」把误伤转成一条例外规则（顺序最前 + 反向动作）并立刻放行这一条；
 *   - 「按此条新建规则」永远可用，用作者/标题片段预填条件（见 filter-editor-store）。
 *
 * 卡 B 再加一组「订阅：<名>」（`entry.feed_menu_group`）：这条所属订阅的那组操作，
 * 与第一栏渲染同一份 `FeedContextMenuItems`（呈现与行为同一份，不照抄）。
 * 拿不到 feed 时（条目没有 feed / feed 已删）整组不渲染。
 *
 * 导出给通知视图的时间线卡片复用（同一套菜单，不写第二份）。
 */
export function EntryContextMenuContent({
  entry,
  feed,
  feedActions,
  feedFolders,
  onMarkAbove,
}: {
  entry: Entry;
  /**
   * 卡 B：这条所属的订阅（调用方从 feedsMap 里拿现成的；时间线卡片同样传）。
   * 拿不到（条目没有 feed / feed 已删）就不渲染订阅组，不崩。
   */
  feed?: Feed;
  /** 订阅操作行为 —— 唯一一份实现（`useFeedMenuActions`），与第一栏同一份 */
  feedActions?: FeedMenuActions;
  /** 「移动到文件夹」子菜单的候选（按 feed.type 过滤好的） */
  feedFolders?: Folder[];
  /** 24-5：把这条之上的未读一次标掉（调用方给，时间线卡片复用同一套菜单） */
  onMarkAbove?: () => void;
}) {
  const { t } = useTranslation();
  const unmute = useUnmuteEntry();
  const exception = useCreateFilterException();
  const { mutate: markAsRead } = useMarkAsRead();
  const { mutate: markAsStarred } = useMarkAsStarred();
  const moreLike = useMoreLikeEntry();
  const readAction = readToggleAction(!entry.read);
  /**
   * 56-16：这个菜单上的可改控件。宿主登记了 `entry.mark_read` 允许**隐藏**
   * （插件自己接管阅读状态时不再需要宿主这颗），不允许替换。
   */
  const targetOps = useTargetOps("entry.contextmenu");
  const briefEnabled = useEntryBriefStore((state) => state.featureEnabled);

  return (
    <ContextMenuContent>
      {!targetOps.isHidden("entry.mark_read") && (
        <ContextMenuItem
          onClick={() => markAsRead({ id: entry.id, read: readAction.nextRead })}
        >
          <readAction.Icon className="size-4 shrink-0 text-muted-foreground" />
          {t(readAction.labelKey)}
        </ContextMenuItem>
      )}
      <ContextMenuItem
        onClick={() =>
          markAsStarred({ id: entry.id, starred: !entry.starred })
        }
      >
        <Star
          className={cn(
            "size-4 shrink-0",
            entry.starred
              ? "fill-amber-500 text-amber-500"
              : "text-muted-foreground",
          )}
        />
        {t(entry.starred ? "entry.unstar" : "entry.star")}
      </ContextMenuItem>
      <ContextMenuItem
        disabled={moreLike.isPending}
        onClick={() =>
          moreLike.mutate(
            { id: entry.id, value: !entry.moreLike },
            {
              onSuccess: () => showToast(t("entry.more_like_success")),
              onError: () => showToast(t("entry.more_like_failed")),
            },
          )
        }
      >
        <ThumbsUp
          className={cn(
            "size-4 shrink-0 text-muted-foreground",
            entry.moreLike ? "fill-amber-500 text-amber-500" : undefined,
          )}
        />
        {t(entry.moreLike ? "entry.more_like_off" : "entry.more_like")}
      </ContextMenuItem>
      {onMarkAbove && (
        <ContextMenuItem onClick={onMarkAbove}>
          <ChevronsUp className="size-4 shrink-0 text-muted-foreground" />
          {t("entry.mark_above_read")}
        </ContextMenuItem>
      )}
      {briefEnabled && (
        <ContextMenuItem
          onClick={() => {
            void regenerateEntryBriefForEntry(entry, { feed }).then((ok) => {
              if (!ok) showToast(t("entry.brief_regenerate_failed"));
            });
          }}
        >
          <Sparkles className="size-4 shrink-0 text-muted-foreground" />
          {t("entry.regenerate_brief")}
        </ContextMenuItem>
      )}
      <ContextMenuSeparator />
      {entry.muted && (
        <>
          <ContextMenuItem
            onClick={() =>
              unmute.mutate(entry.id, {
                onSuccess: () => showToast(t("automation.unmuted")),
              })
            }
          >
            <BellOff className="size-4 shrink-0 text-muted-foreground" />
            {t("automation.unmute_entry")}
          </ContextMenuItem>
          <ContextMenuSeparator />
        </>
      )}
      <ContextMenuItem
        disabled={exception.isPending}
        onClick={() =>
          exception.mutate(entry.id, {
            onSuccess: (rule) =>
              showToast(t("automation.exception_created", { name: rule.name })),
            onError: () => showToast(t("automation.exception_failed")),
          })
        }
      >
        <ShieldOff className="size-4 shrink-0 text-muted-foreground" />
        {t("automation.exception_entry")}
      </ContextMenuItem>
      <ContextMenuItem onClick={() => openFilterEditorForEntry(entry)}>
        <Wand2 className="size-4 shrink-0 text-muted-foreground" />
        {t("automation.rule_from_entry")}
      </ContextMenuItem>
      {/* 卡 B：订阅组 —— 条目操作与订阅操作用分隔线分开，标题行说清这是哪个订阅
          （`t("entry.feed_menu_group", { name })`）；删除是破坏性操作，仍单独分组
          压在最后（共享组件内部处理）。拿不到 feed 时整组不渲染。 */}
      {feed && feedActions && (
        <>
          <ContextMenuSeparator />
          <FeedContextMenuItems
            feed={feed}
            folders={feedFolders}
            label={t("entry.feed_menu_group", { name: feed.title })}
            onRefresh={feedActions.onRefresh}
            onEdit={feedActions.onEdit}
            onDelete={feedActions.onDelete}
            onMoveToFolder={feedActions.onMoveToFolder}
            onChangeType={feedActions.onChangeType}
          />
        </>
      )}
      {/* 56-11：条目右键菜单的插件挂点（`entry.contextmenu`）。**只插这一处** ——
          条目卡片（列表档 / 社交档同一个组件）与通知视图的时间线卡片都复用
          `EntryContextMenuContent`，插在这里两处一起生效，别在别处再插一份。
          选中态只给 entryIds（single 项据此判断「恰好选中 1 条」）。

          `entryIds` 是 `string[]`（后端 `plugin.Selection.EntryIDs` 是 `[]int64`），
          而前端 `Entry.id` 是字符串，所以按 56-13 的同一口径转一次。
          ⚠️ 已知隐患：19 位 snowflake 超出 JS 安全整数（实测库里 200 条 id 只有 4 条
          能原样往返），转完的 id 会让后端 `GetByID` 查不到而**静默跳过**这条条目。
          真修需要契约层改成按字符串传（后端 `json:",string"` 或 Selection 收 string），
          会同时牵动 56-13 的 feedIds，已记进 `docs/dev/todo.md` 待观察，不在本棒私改。 */}
      <PluginSlot
        surface="entry.contextmenu"
        variant="menu"
        selection={{ entryIds: [entry.id] }}
      />
      {/* K0 · F1：统一贡献轨的条目右键菜单挂点；没有贡献时 AreaMount 返回 null */}
      <AreaMount
        area="entry.contextmenu"
        variant="menu"
        selection={{ entryIds: [entry.id] }}
      />
    </ContextMenuContent>
  );
}

export const EntryListItemBase = forwardRef<HTMLDivElement, EntryListItemProps>(
  function EntryListItem(
    {
      entry,
      feed,
      feedUnreadCount,
      isSelected,
      onClick,
      targetLanguage,
      social = false,
      contentType,
      deferSocialOffscreen = true,
      fetchReadable = false,
      autoExpandLong = false,
      showContentTypeBadge = false,
      avatarAside = false,
      isMobile = false,
      onLongPress,
      onMarkAboveEntry,
      onSelectFeedFromEntry,
      showFeedback = true,
      style,
      "data-index": dataIndex,
      "data-entry-id": dataEntryId,
    },
    ref,
  ) {
    const { t } = useTranslation();
    // 内嵌视频小窗宿主：正文里的 `<video>` 据此登记会话、滚出视口切小窗。
    const videoHost = {
      entry,
      feed: feed ?? null,
      view: (contentType ?? "article") as ListViewType,
    };
    const publishedAt = entry.publishedAt
      ? formatRelativeTime(entry.publishedAt, t)
      : null;
    const [imageError, setImageError] = useState(false);
    const [isThumbLoaded, setIsThumbLoaded] = useState(false);
    // 24-4：代理图 401 先续期再重载一次（cookie 自愈），不行才隐藏
    const [thumbRecovered, setThumbRecovered] = useState(false);
    // 社交媒体视图：长贴是否已手动展开（Folo 的「显示更多」）
    const [bodyExpanded, setBodyExpanded] = useState(false);
    // 展开时先动画到实测高度，动画结束后再交回 auto（对齐 Folo 的 AutoResizeHeight）
    const [expandTarget, setExpandTarget] = useState<number | null>(null);
    const { mutate: markAsRead } = useMarkAsRead();
    const { mutate: markAsStarred } = useMarkAsStarred();
    /**
     * 卡 B：订阅组行为 —— 唯一一份实现（`useFeedMenuActions`），与第一栏同一份。
     * folders 按这条订阅的类型过滤（与第一栏 `folders` 同口径：`Sidebar` 里按当前
     * 内容类型过滤，这里按 `feed.type` 过滤 —— 同一条订阅类型固定，等价）。
     */
    const feedMenu = useFeedMenuActions();
    const longPress = useMobileLongPress(
      isMobile,
      onLongPress ? (point) => onLongPress(entry, point) : undefined,
    );
    const feedMenuFolders = useMemo(
      () =>
        feed
          ? (feedMenu.folders ?? []).filter(
              (folder) => folder.type === feed.type,
            )
          : [],
      [feed, feedMenu.folders],
    );
    const fallbackTitle = t("entry.untitled");
    const fallbackFeedName = t("entry.unknown_feed");
    const cardImageSize = useUISettingKey("cardImageSize");
    const cardPreviewLines = useUISettingKey("cardPreviewLines");
    const entryFontFamily = useUISettingKey("entryFontFamily");
    const readingStyleBody = (
      useUISettingKey("readingStyle") as
        | { body?: { fontFamily?: string; fontFamilyCjk?: string } }
        | undefined
    )?.body;
    const entryFontSize = useUISettingKey("entryFontSize");
    const entryLineHeight = useUISettingKey("entryLineHeight");

    /**
     * 54-7（用户 2026-10-20 报「设置了订阅翻译，列表里还是英文」）：
     * REQ2 之后这里改成**直接读 store**，不再按 `autoTranslate` 现算门：
     * - 正文页手动翻译也会写进 store，列表要能立刻看到（否则「翻译了列表没更新」）；
     * - 关掉订阅自动翻译时，`getTranslation` 会因 `disabled` 返回 undefined（见 store），
     *   所以不会把用户不想要的译文顶上来。
     */
    const translation = useTranslationStore((state) =>
      targetLanguage
        ? state.getTranslation(entry.id, targetLanguage) ??
          // 阅读模式开时正文页把译文写到 `${language}:readability` 槽；
          // 列表卡片默认读 `language` 槽会读不到（reviewer P2-1）。这里回退到可读槽，
          // 保证「正文里翻完、退出列表仍能看到译文」在各种阅读模式下都成立。
          state.getTranslation(entry.id, targetLanguage, true)
        : undefined,
    );
    const translationStatus = useTranslationStore((state) =>
      targetLanguage ? state.getStatus?.(entry.id, targetLanguage) : undefined,
    );
    // AI 摘要状态（与「正文翻译」独立）：有条目需摘要且有状态时才显示摘要徽章。
    const aiSummaryStatus = useTranslationStore((state) =>
      targetLanguage
        ? state.getSummaryStatus?.(entry.id, targetLanguage)
        : undefined,
    );

    const isSocialView = social;
    /**
     * 进入视口前多久挂载正文 / 解析正文。
     *
     * 社交视图的正文、图片与缩略图都要 `DOMParser` 全文解析，而社交 tab **没有虚拟化**，
     * 整列表几十条都在 DOM 里 —— 无条件解析会把切换 tab 卡住。这里用 `inView` 门控：
     * 离屏只渲染轻量占位，进入视口附近才算正文。
     *
     * 为什么上方留 2400px、下方只留 1200px（非对称）：
     *   - 向下滚时，新卡片在**下方**挂载，撑开不影响可见内容；
     *   - 向上滚时，卡片是在**上方**挂载的 —— 上方撑开会把可见内容整体往下推，表现为
     *     「条目跳动」（用户报的 BUG-2）。所以上方要留得足够远，让用户往回滚之前它早就挂载好了。
     * 非社交视图（文章 / 普通列表）本来就有虚拟化或行高很小，保持 600px 即可。
     */
    const socialRootMargin = isSocialView
      ? "2400px 0px 1200px 0px"
      : "600px";
    const { ref: inViewRef, inView } = useInView<HTMLDivElement>(socialRootMargin);
    /**
     * 社交卡片离屏：跳过 `plainContent` / `thumbnail`（无 thumbnailUrl 时）/
     * `socialBody` / `socialMedia` 的重解析，也不挂 `SocialMediaGallery`。
     * 进入视口（inView=true）后恢复全量计算。非社交视图恒为 false，行为不变。
     */
    const deferSocialContent =
      isSocialView && deferSocialOffscreen && !inView;

    /**
     * 第四十三批（移动端性能）：每行只解析一次正文。
     *
     * 原来 `strippedContent` / `titleIsBodyPrefix` 各 `stripHtml` 一次、`readingTime`
     * 又对全文跑一遍正则 —— 切 tab / 回滚重挂载时同一段长文被 `DOMParser` 解析多次。
     * 这里算一份 `plainContent` 供三处复用（`stripHtml` 内部已带 LRU 缓存，这里再
     * 省掉重复的切片/正则）。
     */
    const plainContent = useMemo(
      () =>
        deferSocialContent
          ? null
          : entry.content
            ? stripHtml(entry.content)
            : null,
      [deferSocialContent, entry.content],
    );

    const strippedContent = useMemo(
      () => (plainContent === null ? null : plainContent.slice(0, 150)),
      [plainContent],
    );

    /**
     * 缩略图：优先 thumbnailUrl，其次正文首图（都走图片代理）。
     *
     * 有 `thumbnailUrl` 时直接拼代理 URL，**不再解析正文**（`getEntryImages` 内部
     * 会 `DOMParser` 全文找图，纯属浪费）；只有没有 thumbnailUrl 才退回正文首图。
     */
    const thumbnail = useMemo(() => {
      if (deferSocialContent && !entry.thumbnailUrl) {
        // 社交卡片离屏且没有现成缩略图：不解析正文找首图（离屏也用不到）
        return null;
      }
      if (entry.thumbnailUrl) {
        return getProxiedImageUrl(entry.thumbnailUrl, entry.url);
      }
      const images = getEntryImages(undefined, entry.content, entry.url);
      return images[0] ?? null;
    }, [deferSocialContent, entry.thumbnailUrl, entry.content, entry.url]);
    const thumbnailSrc = thumbRecovered && thumbnail ? withProxyCacheBust(thumbnail) : thumbnail;
    const authedThumbnail = useAuthedImageUrl(thumbnailSrc ?? undefined);

    /**
     * 阅读时长：按订阅原文(entry.content)估算；详情页按实际显示正文（含阅读模式/译文）估算，
     * 二者口径可能不同（列表为性能不对全文/译文重算，每行只解析一次正文）。
     */
    const readingTime = useMemo(() => {
      const mins = estimateReadingMinutes(plainContent);
      return mins ? t("entry.min_read", { mins }) : null;
    }, [plainContent, t]);

    const displayTitle = translation?.title ?? entry.title;
    const displaySummary = translation?.summary ?? strippedContent;
    const displayFeedName = feed?.title || fallbackFeedName;
    /* 52-4：来源行的「图标 + 源名」可点 → 第一栏选中该订阅（行为一份，见 useEntrySourceJump） */
    const { sourceProps } = useEntrySourceJump(feed, onSelectFeedFromEntry);
    const titleContainsUrl = URL_PATTERN.test(displayTitle ?? "");
    const summaryContainsUrl = URL_PATTERN.test(displaySummary ?? "");
    // 只在进入视口时按需抓正文，避免一次并发抓取整屏。
    // 社交虚拟分支（deferSocialOffscreen=false）里容器已只挂可视行，直接按需抓。
    const autoReadable = useAutoReadable(
      entry,
      fetchReadable && (isSocialView ? !deferSocialContent : inView),
    );
    const expandedBodyRef = useRef<HTMLDivElement | null>(null);
    const [isContentClipped, setIsContentClipped] = useState(false);
    // 从正文返回后该条目已"看过"：即使视图开了「长贴自动展开」，也收回 300px 折叠态
    const [collapsedAfterReturn, setCollapsedAfterReturn] = useState(false);

    // 展开的正文超过上限高度时，给出渐隐 + 提示（卡片整体可点，点开进阅读区）
    useEffect(() => {
      const node = expandedBodyRef.current;
      if (!node) return;

      // 社交媒体视图用固定折叠高度判定（Folo: collapsedHeight = 300）
      const measure = () => {
        setIsContentClipped(
          node.scrollHeight > SOCIAL_COLLAPSED_PX + SOCIAL_CLIPPED_SLACK_PX,
        );
      };

      measure();
      // 正文里的图片是异步加载的：加载完高度才定，必须复测
      const retry = setTimeout(measure, 400);
      node.addEventListener("load", measure, true);
      return () => {
        clearTimeout(retry);
        node.removeEventListener("load", measure, true);
      };
    }, [inView, entry.id, cardImageSize]);

    // 社交视图：点开正文（选中）再返回（取消选中）后，条目视为已看过、收回 300px
    // 折叠态并恢复「显示更多」——无论是手动展开（bodyExpanded）还是「长贴自动展开」
    // （autoExpandLong）展开都收。条目在桌面端列表里不卸载，返回后本地展开态还留着，
    // 所以按选中态的 true → false 边沿复位；返回后再手动点「显示更多」仍可展开，
    // 下次再进正文返回仍会收起。非社交视图不受影响。
    const prevSelectedRef = useRef(isSelected);
    useEffect(() => {
      const prevSelected = prevSelectedRef.current;
      prevSelectedRef.current = isSelected;
      if (!isSocialView) return;
      if (prevSelected && !isSelected && (bodyExpanded || autoExpandLong)) {
        setBodyExpanded(false);
        setExpandTarget(null);
        setCollapsedAfterReturn(true);
      }
    }, [isSelected, isSocialView, bodyExpanded, autoExpandLong]);
    const readingFontLatin = readingStyleBody?.fontFamily ?? entryFontFamily;
    const readingFontCjk = readingStyleBody?.fontFamilyCjk;
    useReadingFontFace(readingFontLatin, readingFontCjk);
    const readingFontStack = resolveReadingFontPair(
      readingFontLatin,
      readingFontCjk,
    )?.fontFamily;
    const expandedContent = autoReadable ?? entry.content ?? null;
    /**
     * 54-3：卡片里的正文用**译文**（用户 2026-10-20 拍板「译文顶替原文」）。
     *
     * 取的是 `translation-store` 里那份整篇译文 —— 由 `useListTranslations` 批量
     * 从后端缓存读回来（只读，不发翻译请求），或由正文页流式翻译后写入。
     * 没有译文就照旧用原文：卡片立刻可读，等预载落库后自然补上。
     *
     * 注意这里**只换文字来源**，下面那条管线（摘图 → 去重复标题 → 拆引文 →
     * 300px 折叠 → 图片画廊）一行不动：译文 HTML 与原文同构（后端按块回填、
     * 标签属性一个不改），所以图片、引文、折叠行为都保持原样。
     */
    const translatedBody = translation?.content ?? null;
    const displayContent = translatedBody ?? expandedContent;
    const isExpanded = isSocialView && Boolean(displayContent);

    /**
     * REQ3 三态标记：
     * - 有译文（content）= done；
     * - 否则看 store 里 `useListTranslations` 落的过程状态：translating / failed；
     * - 摘要同理：`translation?.summary` 有值就是 done，否则看 summary 状态。
     */
    const contentStatus = translationStatus?.content;
    // 只有真的拿到译文才显示 done；后端 status 为 done 但内容还没进 store 时不显示，
    // 避免卡片原文却挂「机器翻译」；失败/翻译中不需要内容也能提示。
    const contentBadgeState = translatedBody
      ? "done"
      : contentStatus?.state === "failed" || contentStatus?.state === "translating"
        ? contentStatus.state
        : null;
    const summaryStatus = translationStatus?.summary;
    const summaryBadgeState = translation?.summary
      ? "done"
      : summaryStatus?.state ?? null;

    // 源常在正文开头重复标题，时间线里标题已单独渲染，去掉重复的首段；
    // 图片也从正文摘掉，交给下面的缩略图行（对齐 Folo 的 noMedia + MediaGallery）
    // 社交帖常把正文开头当成标题：这时不单独渲染标题，避免同一句话出现两次
    const titleIsBodyPrefix = useMemo(() => {
      // 只有社交视图渲染标题重复判定；文章 / 普通列表视图直接 false，省掉一次比较
      if (!isSocialView) return false;
      // 源的标题往往是「正文掐掉换行后的版本」：两边都去掉全部空白再比前缀，
      // 免得 stripHtml 不给 <br> 补空格导致比对失败
      const squash = (value: string) => value.replace(/\s+/g, "");
      /**
       * 54-10（用户 2026-10-20 报「社交媒体视图多出来一行标题」）：
       * 这一比必须用**同一语言的原文对原文**，不能用译文正文去比原文标题。
       *
       * 「标题是不是正文开头」是**源站的事实**，与翻不翻译无关。原来（54-3）改成拿
       * `displayContent`（可能是中文译文）去比 `displayTitle`（标题译文没回来时是英文
       * 原文）—— 中英永远比不中 ⇒ 恒为 false ⇒ 标题被当成「另一句话」多渲染一行，
       * 于是卡片变成「英文标题 + 中文正文」，正是用户看到的样子。
       *
       * 现在固定用 `entry.title` 比 `entry.content`（源数据），结论稳定、与译文无关；
       * 标题要不要显示译文由 `displayTitle` 自己负责（有译文标题就用译文）。
       */
      const title = squash(
        (entry.title ?? "").replace(/(?:\.{2,}|…)\s*$/, ""),
      );
      const raw = squash(plainContent ?? "");
      if (title.length < 6 || !raw) return false;
      return raw.startsWith(title);
    }, [isSocialView, entry.title, plainContent]);
    /**
     * 正文正文：标题重复的开头只在「标题另渲染一份」时才剥掉。
     * 反之（标题就是正文开头、标题不渲染）必须留全文 —— 否则正文被剥掉一半，
     * 引用推文那种条目就只剩底下的引文了（用户报的「只显示引文内容」）。
     */
    const socialBody = useMemo(() => {
      // 非社交视图不渲染这段正文管线，直接空串省掉 stripContentImages 等解析。
      // 社交视图离屏时同样跳过：这些解析都是 DOMParser 全文，离屏用不到。
      if (!isSocialView || deferSocialContent) return "";
      const base = stripContentImages(displayContent);
      const withoutDuplicate = titleIsBodyPrefix
        ? base
        : stripDuplicatedTitle(base, displayTitle);
      return removeContentSeparators(withoutDuplicate);
    }, [
      isSocialView,
      deferSocialContent,
      displayContent,
      displayTitle,
      titleIsBodyPrefix,
    ]);

    /**
     * 47-5（用户 2026-10-12）：正文与引文是**两段**，顺序照来源 —— 卡片渲染顺序是
     * 「正文（受 300px 折叠）→ 正文图片画廊 → 引文」，引文不再被夹在图片前面。
     * 没有引文块时 `quote` 为空串，卡片与改动前逐像素一致。
     */
    const { body: socialBodyText, quote: socialQuote } = useMemo(
      () => splitSocialQuote(socialBody),
      [socialBody],
    );

    // 社交平台与作者（从条目链接解析，用于显示 @handle）
    const socialSource = useMemo(
      () => (isSocialView ? parseSocialSource(entry.url) : null),
      [isSocialView, entry.url],
    );

    // 社交媒体视图的图片区（第四十二批）：按原图比例排版，替代旧的 112px 正方形横排。
    // `extractContentMedia` 返回原始 URL + HTML 里的 width/height；store 缓存与
    // onLoad 实测在 SocialMediaGallery 内部补（key 与图片视图同为原始 URL）。
    //
    // 只在社交视图才算：这函数会对每行 HTML 跑一次 DOMParser，article / 普通列表
    // 根本不用这份清单 —— 原来无条件执行，是文章 tab 切换时 `parseFromString`
    // 长任务的主因（每行一次全量解析）。非社交视图给空数组，社交视图行为不变。
    const socialMedia = useMemo(
      () =>
        isSocialView && !deferSocialContent
          ? extractContentMedia(expandedContent, entry.url, entry.thumbnailUrl)
          : [],
      [
        isSocialView,
        deferSocialContent,
        expandedContent,
        entry.url,
        entry.thumbnailUrl,
      ],
    );
    // 大图查看器要的是**代理后**的 URL 列表（点缩略图传的下标要对得上）
    const openImagePreview = useImagePreviewStore((state) => state.open);
    // 代理 URL 含 btoa，改成「点图那一刻」才算：卡片渲染阶段不再为每张图预先构造
    // （社交列表几十条 × 多图时这是纯浪费，绝大多数图用户不会点）
    // 「长贴自动展开」开启时默认不折叠；但从正文返回已看过的条目（collapsedAfterReturn）例外
    const bodyClamped =
      isContentClipped && !bodyExpanded && (!autoExpandLong || collapsedAfterReturn);
    const isUnread = !entry.read;
    /** 23-2：三处入口共用同一份「标为已读 / 标为未读」定义 */
    const readAction = readToggleAction(isUnread);
    const unreadStyle = useUISettingKey("unreadStyle");
    const isLargeImage = cardImageSize === "large";
    const showThumbnail =
      cardImageSize !== "none" && Boolean(thumbnail) && !imageError;

    /**
     * 推荐流统一左列用的 20px 订阅图标（文章卡 / 社媒推荐态共用；原生社媒视图仍是 32px 圆头像）。
     * 未读标记压在图标上（`UnreadIndicator`）；点图标 = 跳去这个订阅（52-4）。
     */
    const avatarJump =
      feed && onSelectFeedFromEntry
        ? () => onSelectFeedFromEntry(feed.id)
        : undefined;
    const viewBadgeInEntryStack = useFeedBadgeViewInStack(
      feed?.iconBadgeOverrides,
      "entry",
      showContentTypeBadge && Boolean(feed),
    );
    const asideSourceIcon = (
      <UnreadIndicator unread={isUnread} count={feedUnreadCount}>
        <FeedIconBadges
          feed={feed}
          placement="entry"
          size={20}
          contentType={feed?.type ?? "article"}
          showViewBadge={showContentTypeBadge}
          avatarTitle={sourceProps?.title}
          onAvatarClick={avatarJump}
          className={sourceProps?.className}
        />
      </UnreadIndicator>
    );

    // ── 社交媒体视图（对齐 Folo 的 SocialMediaItem）──────────────────────
    // 头像在左、作者行在右；正文纯文字（图片抽到下面的缩略图行）；
    // 正文超过 300px 折叠 + 遮罩淡出 + 「显示更多」；未读点在最左侧。
    if (isSocialView) {
      /**
       * 离屏轻量占位：不渲染标题 / 正文 / 图片，也不触发任何正文解析。
       *
       * 保留 `data-*`，让滚动已读的 IntersectionObserver 能继续观察这张卡；
       * 进入视口（inView=true 后保持 true）再换成下面的真实内容。
       * 注意：真实内容外层是 `ContextMenu`，切换时 React 会卸载占位节点并挂一个
       * 新节点（两者不是同一个 DOM）。`useScrollMarkRead` 已忽略脱离文档旧节点的
       * 零尺寸回调（否则会被误判成「滚出顶部」直接标已读），MutationObserver
       * 会给新挂上的真实卡片补 observe。
       *
       * 没有 IntersectionObserver 时 `useInView` 首帧即 true，直接走真实内容 ——
       * 不会出现空白列表。
       */
      if (deferSocialContent) {
        return (
          <div
            ref={(node) => {
              if (typeof ref === "function") ref(node);
              else if (ref) ref.current = node;
              inViewRef.current = node;
            }}
            className={cn(
              "group relative mx-auto mb-1 flex w-full max-w-[clamp(45ch,60vw,65ch)] cursor-pointer rounded-xl border border-transparent px-3 py-4 transition-colors duration-200",
              isSelected ? "border-border/60" : "hover:bg-item-hover",
              unreadRowClass(isUnread, !!entry.starred, isSelected, unreadStyle),
            )}
            style={{ ...style, minHeight: SOCIAL_PLACEHOLDER_MIN_HEIGHT }}
            data-index={dataIndex}
            data-entry-id={dataEntryId}
            data-entry-card=""
            data-entry-placeholder=""
            {...longPress.touchHandlers}
            onClick={() => {
              if (longPress.consumeClick()) return;
              onClick(entry.id);
            }}
          />
        );
      }

      /**
       * 社媒卡右上角悬停操作图标（星标 / 已读切换 / 打开原文 / 复制链接）。
       * 原生社媒视图：浮在卡片右上角的半透明操作条里（下方 `!avatarAside` 分支）；
       * 推荐流（avatarAside）：顶行右上角让给了反馈按钮与时间，同几颗图标内联到底部元信息行
       * （桌面悬停浮现），不遮挡顶行。
       */
      const socialActionButtons = (
        <>
          <button
            type="button"
            title={entry.starred ? t("entry.remove_from_starred") : t("entry.add_to_starred")}
            onClick={() => markAsStarred({ id: entry.id, starred: !entry.starred })}
            className="flex size-7 items-center justify-center rounded-[var(--radius)] text-muted-foreground transition-colors duration-200 hover:bg-item-hover hover:text-foreground"
          >
            <Star className={cn("size-4", entry.starred && "fill-amber-500 text-amber-500")} />
          </button>
          <button
            type="button"
            title={t(readAction.labelKey)}
            onClick={() =>
              markAsRead({ id: entry.id, read: readAction.nextRead })
            }
            className="flex size-7 items-center justify-center rounded-[var(--radius)] text-muted-foreground transition-colors duration-200 hover:bg-item-hover hover:text-foreground"
          >
            {/* 23-2：与右键菜单 / 正文工具栏同一份图标定义（描边圆 = 标未读、对勾圆 = 标已读） */}
            <readAction.Icon className="size-4" />
          </button>
          {entry.url && (
            <>
              <a
                href={entry.url}
                target="_blank"
                rel="noopener noreferrer"
                title={t("entry.open_original")}
                className="flex size-7 items-center justify-center rounded-[var(--radius)] text-muted-foreground transition-colors duration-200 hover:bg-item-hover hover:text-foreground"
              >
                <ExternalLink className="size-4" />
              </a>
              <button
                type="button"
                title={t("entry.copy_link")}
                onClick={() =>
                  void copyToClipboard(entry.url!, t("entry.copied_link"), t("actions.copy_failed"))
                }
                className="flex size-7 items-center justify-center rounded-[var(--radius)] text-muted-foreground transition-colors duration-200 hover:bg-item-hover hover:text-foreground"
              >
                <Link2 className="size-4" />
              </button>
            </>
          )}
          {/* K0 · F1：行内动作挂点（图标按钮）；没有贡献时不渲染 */}
          <EntryListPluginActions entry={entry} />
        </>
      );

      return (
        <ContextMenu>
          <ContextMenuTrigger asChild disabled={isMobile}>
            <div
              ref={(node) => {
                if (typeof ref === "function") ref(node);
                else if (ref) ref.current = node;
                inViewRef.current = node;
              }}
              className={cn(
                avatarAside
                  ? // 推荐流（avatarAside）：外壳与文章 / 视频 / 播客 / 通知 / 图片卡同一套（移动纸面行 + 桌面圆角卡）
                    "group relative flex cursor-pointer flex-row items-start overflow-hidden [contain:layout] border-0 border-b border-border/45 px-4 py-3.5 sm:mx-2 sm:mb-1.5 sm:rounded-[10px] sm:border sm:p-2 transition-[background-color,border-color,box-shadow,opacity] duration-200"
                  : // 原生社媒视图：Folo 的社交时间线是「居中可读宽度」而不是通栏；
                    // contain:layout 隔离内部布局（卡片自带绝对定位未读点/悬停操作条），
                    // 但不用 paint：paint 会裁掉卡片自绘阴影与 -left-0.5 溢出的未读圆点
                    "group relative mx-auto mb-1 flex w-full max-w-[clamp(45ch,60vw,65ch)] cursor-pointer rounded-xl border border-transparent px-3 py-4 transition-colors duration-200 [contain:layout]",
                avatarAside
                  ? isSelected
                    ? "bg-item-hover/60 sm:border-border/60 sm:bg-transparent"
                    : "hover:bg-item-hover/50 sm:border-transparent sm:hover:bg-item-hover"
                  : isSelected
                    ? "border-border/60"
                    : "hover:bg-item-hover",
                unreadRowClass(isUnread, !!entry.starred, isSelected, unreadStyle),
              )}
              style={style}
              data-index={dataIndex}
              data-entry-id={dataEntryId}
              data-entry-card=""
              {...longPress.touchHandlers}
              onClick={(event) => {
                if (longPress.consumeClick()) return;
                // 任务 3：视频控件（含大播放键）的点击交给 videojs 就地播放，不打开正文。
                if (isVideoClickTarget(event.target)) return;
                onClick(entry.id);
              }}
            >
              {/* 任务 6a：滑动残留的按压高亮由 MobileSwipeEntryRow 在拖动起点清掉，
                  所以这里恢复移动端正常按压反馈，不再用 pressedOpacity=0 硬关 */}
              <Ripple hoverOpacity={0} pressedOpacity={0.05} duration={100} />

              {/* 未读点：原来是 Folo 那样画在条目最左侧的绝对定位小圆点，
                  现在只在「小圆点」样式下出现（角标 / 变灰两种样式下不出点） */}
              {!avatarAside && unreadStyle === "dot" && isUnread && (
                <span
                  aria-hidden="true"
                  data-unread-marker="dot-abs"
                  className="absolute -left-0.5 top-8 size-2 rounded-full bg-primary"
                />
              )}

              <EntryCardBlur
                entryId={entry.id}
                className="flex min-w-0 flex-1 flex-row items-start p-3"
              >
              {avatarAside ? (
                /* 推荐流（avatarAside）：左列 20px 订阅图标，与其余五类卡同骨架 */
                <div data-entry-avatar-col="" className="shrink-0">
                  {asideSourceIcon}
                </div>
              ) : (
                /* 原生社媒视图：头像式 favicon（Folo 用 32px 的源图标当作者头像）；
                   未读标记（用户 12-2）用 HeroUI Badge 挂在它左上角 */
                <UnreadIndicator unread={isUnread} count={feedUnreadCount} className="mt-1">
                  <FeedIconBadges
                    feed={feed}
                    placement="entry"
                    size={32}
                    rounded="circle"
                    contentType={feed?.type ?? "social"}
                    showViewBadge={showContentTypeBadge}
                    avatarTitle={sourceProps?.title}
                    onAvatarClick={avatarJump}
                    className={sourceProps?.className}
                    fallback={
                      socialSource?.platform === "x" ? (
                        <span className="flex size-full items-center justify-center rounded-full bg-secondary text-muted-foreground/70">
                          <svg
                            className="size-3.5"
                            viewBox="0 0 24 24"
                            fill="none"
                            stroke="currentColor"
                            strokeWidth={2.5}
                            strokeLinecap="round"
                          >
                            <path d="M5 5l14 14M19 5L5 19" />
                          </svg>
                        </span>
                      ) : socialSource ? (
                        <span className="flex size-full items-center justify-center rounded-full bg-secondary text-muted-foreground/70">
                          <Globe className="size-4" />
                        </span>
                      ) : (
                        <span className="flex size-full items-center justify-center rounded-full bg-secondary text-muted-foreground/70">
                          <FeedIcon className="size-4" />
                        </span>
                      )
                    }
                  />
                </UnreadIndicator>
              )}

              <div
                data-entry-content-col={avatarAside ? "" : undefined}
                className="ml-2 min-w-0 flex-1"
              >
                {avatarAside && (
                  <RecommendSourceRow
                    entry={entry}
                    feed={feed}
                    isUnread={isUnread}
                    timeLabel={publishedAt}
                    showContentTypeBadge={showContentTypeBadge}
                    showReasonChips
                    showFeedback={showFeedback}
                    onSelectFeedFromEntry={onSelectFeedFromEntry}
                  />
                )}
                {/* 一句话摘要：推荐流放在订阅名那一行下面（不再放到标题下面）；原生社媒视图仍在标题下 */}
                {avatarAside && (
                  <EntryBriefLine entryId={entry.id} dimmed={!isUnread} />
                )}
                {/* 作者行：源名 · @handle · 时间（Folo 这里 select-none，拖选只作用于正文）；
                    推荐流（avatarAside）改用上面的统一顶行（订阅名 → 视图标签 → 理由 → 反馈 → 时间贴右），
                    原生社媒视图保持原样 */}
                {!avatarAside && (
                <div className="flex select-none flex-wrap items-center gap-x-1 leading-6">
                  <span
                    {...sourceProps}
                    className={cn(
                      "truncate text-base font-semibold text-foreground",
                      sourceProps?.className,
                    )}
                  >
                    {displayFeedName}
                  </span>
                  {/* Folo 会在源名后面挂 @handle（可点进作者主页）；
                      源名里已经带同一 handle 时不重复显示 */}
                  {socialSource &&
                    !displayFeedName.toLowerCase().includes(
                      socialSource.handle.toLowerCase(),
                    ) && (
                      <a
                        href={socialSource.profileUrl}
                        target="_blank"
                        rel="noopener noreferrer"
                        className="truncate text-muted-foreground transition-colors duration-200 hover:text-foreground"
                        onClick={(event) => event.stopPropagation()}
                      >
                        @{socialSource.handle}
                      </a>
                    )}
                  {publishedAt && (
                    <>
                      <span className="text-muted-foreground">·</span>
                      <span className="text-muted-foreground">{publishedAt}</span>
                    </>
                  )}
                  {entry.starred && (
                    /* 与 Web 端星标一致：描边五角星（不填充） */
                    <Star
                      className="ml-1 size-3.5 shrink-0 text-amber-500"
                      aria-hidden="true"
                      data-entry-starred-badge=""
                    />
                  )}
                  {/* REQ3：正文三态标记（有译文 / 翻译中 / 失败） */}
                  {contentBadgeState && (
                    <MachineTranslatedBadge
                      state={contentBadgeState}
                      error={contentStatus?.error}
                      service={contentStatus?.service}
                      provider={contentStatus?.provider}
                      model={contentStatus?.model}
                      className="ml-1"
                    />
                  )}
                  {/* 需求（第三轮）：有条目需要 AI 摘要时，列表也显示摘要徽章；
                      完成态悬浮显示摘要所用模型提供商。灯泡图标与翻译语言图标区分。 */}
                  {aiSummaryStatus && (
                    <MachineTranslatedBadge
                      state={aiSummaryStatus.state}
                      error={aiSummaryStatus.error}
                      provider={aiSummaryStatus.provider}
                      model={aiSummaryStatus.model}
                      variant="ai-summary"
                      className="ml-1"
                    />
                  )}
                  {/* issue #12 阶段二：已打分才显示质量分 / 分类 / 推广 / 标题党标记 */}
                  <QualityBadges entryId={entry.id} className="ml-1" />
                  {entry.muted && <EntryRuleBadge kind="muted" filterId={entry.filterId} />}
                </div>
                )}

                {/* 标题：只有不是「正文开头」时才单独显示（对齐 Folo：社交条目以正文为主） */}
                {displayTitle && !titleIsBodyPrefix && (
                  <div className="mt-1 line-clamp-2 text-[15px] font-semibold leading-snug text-foreground wrap-anywhere">
                    {displayTitle}
                  </div>
                )}

                {/* 条目页「一句话摘要」：只在列表卡片出现，正文页不挂；推荐流已上移到订阅名下面 */}
                {!avatarAside && (
                  <EntryBriefLine entryId={entry.id} dimmed={!isUnread} />
                )}
                {!avatarAside &&
                  (showContentTypeBadge ||
                    (entry.reasons && entry.reasons.length > 0)) && (
                    <div className="mt-1 flex flex-wrap items-center gap-1.5">
                      {showContentTypeBadge && !viewBadgeInEntryStack && (
                        <ContentTypeBadge type={feed?.type ?? "social"} />
                      )}
                      <EntryReasonChips reasons={entry.reasons} />
                    </div>
                  )}

                {/* 正文：纯文字 + 300px 折叠（Folo 的 CollapsedSocialMediaItem）。
                    47-5：这里只放「正文段」，引文段在下面的图片画廊之后再渲染。 */}
                <div className="relative mt-1">
                  {!deferSocialContent ? (
                    <>
                      {socialBodyText && (
                      <div
                        ref={expandedBodyRef}
                        // 卡片正文里的图片（含引文块内的）点开大图查看器。
                        // 用捕获阶段：卡片根节点自己有点击（选中条目），子元素的处理在卡片里没生效
                        onClickCapture={(event) => {
                          const target = event.target as HTMLElement;
                          if (target.tagName === "IMG") {
                            event.preventDefault();
                            event.stopPropagation();
                            const src = target.getAttribute("src") ?? "";
                            const urls = socialMedia.map((m) =>
                              getProxiedImageUrl(m.src, entry.url),
                            );
                            const index = urls.findIndex((url) => url === src);
                            openImagePreview(urls, index >= 0 ? index : 0);
                            return;
                          }
                          /**
                           * 正文里的链接（47-2，用户 2026-10-12 报）：
                           * 只挡冒泡，不 preventDefault —— 链接照常新开标签，
                           * 但不要让点击回到卡片根的 `onClick → onClick(entry.id)`，
                           * 否则点一下链接会连带把「正文」推进第三栏（与 §2.43-③ 图片那条同一口径）。
                           * 用 `closest` 而不是 `tagName`：链接里常包着 `<span>` / `<b>` / `<img>`，
                           * 直接点进去时 event.target 不是 `<a>` 本身。
                           */
                          if (target.closest("a")) event.stopPropagation();
                        }}
                        className={cn(
                          "entry-card entry-content prose prose-sm dark:prose-invert max-w-none break-words [&_img]:cursor-zoom-in",
                          bodyClamped && "overflow-hidden",
                        )}
                        style={{
                          fontSize: `${Math.max(14, entryFontSize - 2)}px`,
                          lineHeight: entryLineHeight,
                          ...(readingFontStack
                            ? { fontFamily: readingFontStack }
                            : {}),
                          ...(bodyClamped
                            ? {
                                maxHeight: SOCIAL_COLLAPSED_HEIGHT,
                                overflow: "hidden",
                                maskImage: SOCIAL_COLLAPSE_MASK,
                                WebkitMaskImage: SOCIAL_COLLAPSE_MASK,
                              }
                            : {}),
                          ...(expandTarget !== null
                            ? {
                                maxHeight: `${expandTarget}px`,
                                overflow: "hidden",
                                transition:
                                  "max-height 220ms cubic-bezier(0.22, 0.61, 0.36, 1)",
                              }
                            : {}),
                        }}
                        onTransitionEnd={() => setExpandTarget(null)}
                      >
                        <EntryVideoContext.Provider value={videoHost}>
                          <ArticleContent
                            content={socialBodyText}
                            articleUrl={entry.url}
                            fitImages
                          />
                        </EntryVideoContext.Provider>
                      </div>
                      )}

                      {/* 显示更多：Folo 是「纯文字 + 下箭头」压在正文底部，不是一颗胶囊按钮 */}
                      {bodyClamped && (
                        <div className="absolute inset-x-0 -bottom-2 flex select-none justify-center py-2">
                          <button
                            type="button"
                            onClick={(event) => {
                              event.stopPropagation();
                              const node = expandedBodyRef.current;
                              setExpandTarget(node ? node.scrollHeight : null);
                              setBodyExpanded(true);
                            }}
                            className="flex items-center justify-center text-xs text-muted-foreground transition-colors duration-200 hover:text-foreground"
                          >
                            <ChevronDown className="size-3.5" />
                            <span className="ml-2">{t("entry.show_more")}</span>
                          </button>
                        </div>
                      )}
                    </>
                  ) : (
                    <div className="h-20 animate-pulse rounded-lg bg-secondary/40" />
                  )}
                </div>

                {/* 图片区：按原图比例排版（第四十二批，取代旧的 112px 正方形横排）。
                    折叠 300px +「显示更多」只作用在上面的正文，图片区在折叠容器外面
                    —— 与 Folo 同构（social-media-item.tsx:132/148），所以高图不会被裁。 */}
                <SocialMediaGallery
                  media={socialMedia}
                  articleUrl={entry.url}
                  onOpenImage={openImagePreview}
                />

                {/* 47-5（用户 2026-10-12）：引文段排在**正文图片之后**。
                    用户原话「这两段的排序是根据来源顺序决定的」—— 原帖是
                    「正文 → 正文图片 → 引文」，引文不再因为图片被抽成画廊而跑到图片上面。
                    引文不跟着 300px 折叠（它已经在正文折叠区之外），排版与正文同一套字号/行高。 */}
                {socialQuote && (
                  <div
                    data-social-quote=""
                    className="entry-card entry-content prose prose-sm dark:prose-invert mt-3 max-w-none break-words [&_img]:cursor-zoom-in"
                    style={{
                      fontSize: `${Math.max(14, entryFontSize - 2)}px`,
                      lineHeight: entryLineHeight,
                      ...(readingFontStack
                        ? { fontFamily: readingFontStack }
                        : {}),
                    }}
                  >
                    <EntryVideoContext.Provider value={videoHost}>
                      <ArticleContent
                        content={socialQuote}
                        articleUrl={entry.url}
                        fitImages
                      />
                    </EntryVideoContext.Provider>
                  </div>
                )}

                {/* 悬停操作条（对齐 Folo 的 ActionBar）：默认透明，悬停/选中时浮出。
                    仅原生社媒视图：推荐流（avatarAside）顶行右上角是时间与反馈按钮，
                    浮条压上去会遮住它们，改为在底部元信息行内联（桌面悬停浮现）。 */}
                {!avatarAside && (
                  <div
                    className={cn(
                      "absolute right-2 top-2 z-10 flex items-center gap-0.5 rounded-lg border border-border/60 bg-overlay/90 p-1 shadow-nf backdrop-blur-sm transition-opacity duration-200",
                      isSelected
                        ? "opacity-100"
                        : "pointer-events-none opacity-0 group-hover:pointer-events-auto group-hover:opacity-100",
                    )}
                    onClick={(event) => event.stopPropagation()}
                  >
                    {socialActionButtons}
                  </div>
                )}

                {/* 底部元信息：阅读时长 +（推荐流：译文/摘要/质量徽章 + 内联操作图标）+ 原文/复制；
                    原生社媒视图另含感兴趣 / 不感兴趣（推荐流里反馈已收到顶行，不重复） */}
                <div
                  className={cn(
                    "mt-2 flex items-center gap-3 text-[11px] text-muted-foreground",
                    avatarAside && "flex-wrap gap-x-3 gap-y-1",
                  )}
                >
                  {readingTime && (
                    <span className="flex items-center gap-1">
                      <Clock className="size-3 shrink-0" />
                      {readingTime}
                    </span>
                  )}
                  {avatarAside && (
                    <>
                      {contentBadgeState && (
                        <MachineTranslatedBadge
                          state={contentBadgeState}
                          error={contentStatus?.error}
                          service={contentStatus?.service}
                          provider={contentStatus?.provider}
                          model={contentStatus?.model}
                        />
                      )}
                      {aiSummaryStatus && (
                        <MachineTranslatedBadge
                          state={aiSummaryStatus.state}
                          error={aiSummaryStatus.error}
                          provider={aiSummaryStatus.provider}
                          model={aiSummaryStatus.model}
                          variant="ai-summary"
                        />
                      )}
                      <QualityBadges entryId={entry.id} />
                    </>
                  )}
                  <span className="ml-auto flex items-center gap-2">
                    {avatarAside ? (
                      <span
                        className={cn(
                          "hidden items-center gap-0.5 sm:flex",
                          entryFeedbackHoverClass,
                        )}
                        onClick={(event) => event.stopPropagation()}
                      >
                        {socialActionButtons}
                      </span>
                    ) : (
                      <EntryFeedbackButtons
                        entry={entry}
                        className={entryFeedbackHoverClass}
                      />
                    )}
                    {entry.url && (
                      <>
                        <a
                          href={entry.url}
                          target="_blank"
                          rel="noopener noreferrer"
                          className="transition-colors duration-200 hover:text-foreground"
                          onClick={(event) => event.stopPropagation()}
                        >
                          {t("entry.open_original")}
                        </a>
                        <button
                          type="button"
                          onClick={(event) => {
                            event.stopPropagation();
                            void copyToClipboard(entry.url!, t("entry.copied_link"), t("actions.copy_failed"));
                          }}
                          className="transition-colors duration-200 hover:text-foreground"
                        >
                          {t("entry.copy_link")}
                        </button>
                      </>
                    )}
                  </span>
                </div>
              </div>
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

    // 来源行：源名 + 星标 + 时间 + 静音徽标；avatarAside（推荐视图）时改用统一顶行
    // `RecommendSourceRow`（订阅名 → 视图标签 → 理由 + 反馈 → 时间贴右，反馈与移动端一致放时间左边）。
    const articleSourceRow = avatarAside ? (
      <RecommendSourceRow
        entry={entry}
        feed={feed}
        isUnread={isUnread}
        timeLabel={publishedAt}
        showContentTypeBadge={showContentTypeBadge}
        showReasonChips
        showFeedback={showFeedback}
        onSelectFeedFromEntry={onSelectFeedFromEntry}
      />
    ) : (
      <div
        data-entry-source-row=""
        className={cn(
          // ⚠️ 这一行**不要**加 `overflow-hidden`：行高（20px）正好等于图标高、左缘与图标左缘重合，
          // 而角标（`UnreadIndicator`）按设计要压在图标左上角、有 2px 露在行外 ——
          // 加了 `overflow-hidden` 会把外露那 2px 切掉，表现成「角标被限制在订阅图标范围内、缺一角」
          // （用户 2026-09-23 报的就是这个）。文字溢出由 `MarqueeText` 自己的 `overflow-hidden` 兜住，
          // 卡片根节点还有一层 `overflow-hidden` 兜底，这里不需要重复裁切。
          "flex min-w-0 items-center gap-1.5 text-[11.5px] sm:text-xs",
          isUnread ? "text-muted-foreground" : "text-muted-foreground/70",
        )}
      >
        {asideSourceIcon}
        <MarqueeText
          text={displayFeedName}
          // 52-4：点源名 = 跳去这个订阅（MarqueeText 已透传事件到外层容器）
          {...sourceProps}
          className={cn("min-w-0 flex-1 font-bold", sourceProps?.className)}
        />
        {/* 星标徽标：所有列表行（文章 + 移动端，经 MobileSwipeEntryRow 复用）都显示，
            纯展示、不影响跑马灯截断与时间贴右缘（MarqueeText flex-1 会把它推向右）。 */}
        {entry.starred && (
          /* 与 Web 端星标一致：描边五角星（不填充） */
          <Star
            className="size-3.5 shrink-0 text-amber-500"
            aria-hidden="true"
            data-entry-starred-badge=""
          />
        )}
        {publishedAt && (
          <span
            data-entry-time=""
            className="ml-auto shrink-0 whitespace-nowrap pl-2"
          >
            {publishedAt}
          </span>
        )}
        {entry.muted && <EntryRuleBadge kind="muted" filterId={entry.filterId} />}
      </div>
    );

    // 第二块：标题摘要 + 缩略图（小图 76×76 居文字右侧；大图档整宽在文字下方）
    const articleBody = (
      <>
        <div
          className={cn(
            isLargeImage ? "mt-3 flex flex-col gap-3" : "mt-1.5 flex items-center gap-3",
          )}
        >
          <div className="min-w-0 flex-1">
            {/* 标题 + 译文徽章同一行（用户 2026-12-03：徽章放标题栏后面，
                不要塞在摘要行里）。徽章不放进 line-clamp 的标题块内，
                否则标题占满两行时会被裁掉；用 flex 让它贴标题行右端。 */}
            <div className="flex items-start gap-1">
              <div
                className={cn(
                  // 已读/未读的粗细与 Web 端保持一致：字重恒为 font-semibold，只用颜色区分。
                  // （Web 端就是这套：改字重会让同一条标题的换行变化，进而卡片高度跳动 —— 旧 BUG-2。
                  //   移动端直接复用 Web 端的这套写法，不再单独切字重。）
                  "min-w-0 flex-1 text-[16px] font-semibold leading-[23px] wrap-anywhere sm:text-base sm:leading-6",
                  titleContainsUrl ? "line-clamp-3" : "line-clamp-2",
                  isUnread ? "text-foreground" : "text-muted-foreground",
                )}
              >
                {displayTitle || fallbackTitle}
              </div>
              {/* REQ3：摘要是机器翻译时挂三态标记（位置跟标题同行，见上） */}
              {summaryBadgeState && (
                <MachineTranslatedBadge
                  state={summaryBadgeState}
                  error={summaryStatus?.error}
                  service={summaryStatus?.service}
                  provider={summaryStatus?.provider}
                  model={summaryStatus?.model}
                  variant="summary"
                  className="mt-1 shrink-0"
                />
              )}
            </div>

          {/* 条目页「一句话摘要」：标题下、正文摘要上，只在列表卡片出现；推荐流已上移到订阅名下面 */}
          {!avatarAside && (
            <EntryBriefLine entryId={entry.id} dimmed={!isUnread} />
          )}
          {/* 推荐理由标签 + 视图标签（画像行）：仅非推荐布局（原生视图）沿用；推荐流统一顶行已收走 */}
          {!avatarAside &&
            (showContentTypeBadge ||
              (entry.reasons && entry.reasons.length > 0)) && (
              <div className="mt-1 flex flex-wrap items-center gap-1.5">
                {showContentTypeBadge && !viewBadgeInEntryStack && (
                  <ContentTypeBadge type={feed?.type ?? "article"} />
                )}
                <EntryReasonChips reasons={entry.reasons} />
              </div>
            )}

          {/* 摘要（行数可在 设置 → 外观 里调，0 = 不显示） */}
          {displaySummary && cardPreviewLines > 0 && !isExpanded && (
            <div className="mt-1 flex items-start gap-1">
              <div
                className={cn(
                  "min-w-0 flex-1 text-[13.5px] leading-[20px] text-muted-foreground wrap-anywhere sm:text-sm sm:leading-relaxed",
                  !isUnread && "text-muted-foreground/70",
                )}
                style={{
                  display: "-webkit-box",
                  WebkitBoxOrient: "vertical",
                  WebkitLineClamp:
                    cardPreviewLines + (summaryContainsUrl ? 1 : 0),
                  overflow: "hidden",
                }}
              >
                {displaySummary}
              </div>
            </div>
          )}

          {/* 阅读时长 + 感兴趣 / 不感兴趣（桌面悬停浮现、移动端常显） */}
          <div className="mt-1 flex min-h-7 items-center gap-1 pt-1 text-xs text-muted-foreground/80">
            {readingTime && (
              <>
                <Clock className="size-3 shrink-0" />
                <span className="line-clamp-1">{readingTime}</span>
              </>
            )}
            {!avatarAside && (
              <EntryFeedbackButtons
                entry={entry}
                className={cn("ml-auto", entryFeedbackHoverClass)}
              />
            )}
          </div>
          {/* issue #12 阶段二：已打分才显示质量标记 */}
          <QualityBadges entryId={entry.id} className="mt-1" />
          </div>

          {/* 缩略图：小图贴右（固定 76×76、垂直居中），大图铺在正文下方 */}
          {showThumbnail && (
            <div
              data-entry-thumb=""
              className={cn(
                "overflow-hidden rounded-lg bg-secondary",
                !isThumbLoaded && "animate-pulse",
                isLargeImage
                  ? "h-[168px] w-full shrink-0"
                  : "size-[76px] shrink-0 self-center",
              )}
            >
              <img
                src={authedThumbnail}
                alt=""
                loading="lazy"
                decoding="async"
                className={cn(
                  "size-full object-cover transition-[transform,opacity] duration-300 group-hover:scale-[1.03]",
                  isThumbLoaded ? "opacity-100" : "opacity-0",
                )}
                onLoad={() => setIsThumbLoaded(true)}
                onError={() => {
                  // 24-4：先续期 cookie 再重载一次，不行才隐藏
                  if (
                    !thumbRecovered &&
                    thumbnail &&
                    isRecoverableProxyUrl(thumbnail)
                  ) {
                    void renewProxyCookie().finally(() =>
                      setThumbRecovered(true),
                    );
                    return;
                  }
                  setImageError(true);
                }}
              />
            </div>
          )}
        </div>
      </>
    );

    return (
      <ContextMenu>
        <ContextMenuTrigger asChild disabled={isMobile}>
          <div
            ref={(node) => {
              if (typeof ref === "function") ref(node);
              else if (ref) ref.current = node;
              inViewRef.current = node;
            }}
            className={cn(
              // 只过渡真正会变的属性：transition-all 会让几百张卡片为「任何」属性变化做检查
              // 移动端改成「纸面列表」：整宽、无卡片边框、行间细线，给文字更多呼吸；
              // 桌面端（sm 起）保持原来的圆角卡片。
              "group relative cursor-pointer overflow-hidden border-0 border-b border-border/45 px-4 py-3.5 [contain:layout]",
              "sm:mx-2 sm:mb-1.5 sm:rounded-[10px] sm:border sm:p-2",
              "transition-[background-color,border-color,box-shadow,opacity] duration-200",
              // 24-7：上下结构（来源行顶满 + 标题摘要/右图行），大图档保持纵向；
              // avatarAside（推荐视图文章卡）：头像独立左列，其余内容在右侧内容列
              avatarAside
                ? "flex flex-row"
                : isLargeImage
                  ? "flex flex-col gap-3"
                  : "block",
              isSelected
                ? "bg-item-hover/60 sm:border-border/60 sm:bg-transparent"
                : "hover:bg-item-hover/50 sm:border-transparent sm:hover:bg-item-hover",
              // 对齐 Nextflux：已读且未加星标的卡片整体降透明度（只在「变灰」样式下；其余样式由 UnreadIndicator 表达）
              unreadRowClass(isUnread, !!entry.starred, isSelected, unreadStyle),
            )}
            style={style}
            data-index={dataIndex}
            data-entry-id={dataEntryId}
            data-entry-card=""
            {...longPress.touchHandlers}
            onClick={(event) => {
              if (longPress.consumeClick()) return;
              // 任务 3：视频控件的点击交给 videojs 就地播放，不打开正文。
              if (isVideoClickTarget(event.target)) return;
              onClick(entry.id);
            }}
          >
            {/* Material 3 涟漪 —— 与 Nextflux 的 ArticleCard 同库同参数；
                任务 6a：移动端按压反馈保留，滑动残留由 MobileSwipeEntryRow 拖动起点清除 */}
            <Ripple hoverOpacity={0} pressedOpacity={0.05} duration={100} />

            {/* 24-7：第一行来源栏（头像 20px + 源名 + 时间贴右缘；源名超长截断跑马灯）。
                avatarAside（推荐视图文章卡）：头像独立成左列，全部内容排在右侧内容列里。 */}
            <EntryCardBlur
              entryId={entry.id}
              className={cn(
                "p-3",
                avatarAside
                  ? "flex min-w-0 flex-1 flex-row items-start"
                  : isLargeImage
                    ? "flex flex-col gap-3"
                    : "block",
              )}
            >
            {avatarAside && (
              <div data-entry-avatar-col="" className="shrink-0 self-start">
                {asideSourceIcon}
              </div>
            )}

            {avatarAside ? (
              <div data-entry-content-col="" className="ml-2 min-w-0 flex-1">
                {articleSourceRow}
                {/* 一句话摘要放在订阅名那一行下面，而不是标题下面 */}
                <EntryBriefLine entryId={entry.id} dimmed={!isUnread} />
                {articleBody}
              </div>
            ) : (
              <>
                {articleSourceRow}
                {articleBody}
              </>
            )}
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
  },
);

/**
 * 用 memo 包一层。
 *
 * 列表里动辄几百张卡片，每张卡都挂着若干 hook、图片与动效。此前父级每次状态变化
 * （选中条目、切筛选、翻译进度）都会重渲染**所有**卡片。父级已把选中回调
 * （handleSelectEntry，useCallback）与 feedsMap 查表结果做成稳定引用，
 * 卡片自己的内部状态（图片加载、展开）不受影响，所以浅比较就够。
 */
export const EntryListItem = memo(EntryListItemBase);
