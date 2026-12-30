import { useCallback, useSyncExternalStore } from "react";
import { notifySettingsSaved } from "@/lib/settings-saved";
import { LS_KEYS, readLocalValue, writeLocalValue } from "@/lib/settings-storage";
import {
  currentDeviceClass,
  markManyUiSettingsChanged,
  markUiSettingsChanged,
  registerSettingsGroup,
  scheduleSettingsFlush,
  type SettingsDeviceClass,
} from "@/lib/settings-sync";
import type { ContentType, FeedIconBadgeScope, ListViewType } from "@/types/api";
import type { ScrollMarkReadTiming } from "@/components/entry-list/useScrollMarkRead";
import type { ReadDecision } from "@/lib/read-decision";
import type {
  TimelineGranularity,
  TimelineTimeBasis,
} from "@/lib/timeline-model";
import {
  defaultEntryToolbar,
  type EntryToolbarItem,
} from "@/lib/entry-toolbar";
import type { ArticlePaneFrame } from "@/lib/article-pane-style";
import { normalizeIframeVideoHost } from "@/lib/video-embed";
import {
  VIDEO_COLUMNS_OPTIONS,
  type VideoColumns,
  type VideoLayout,
} from "@/lib/video-grid-layout";
import {
  resolveReadingStyle,
  sanitizeReadingStyle,
  type ReadingStyleSettings,
} from "@/lib/reading-style";
import { resolveReadingFontPair } from "@/lib/reading-fonts";
import {
  normalizeScreenEffect,
  SCREEN_EFFECT_DEFAULT,
  type ScreenEffectState,
} from "@/screen-effect/model";

export type CardImageSize = "none" | "small" | "large";
export type ScrollReadOverride = "inherit" | "on" | "off";
export type ScrollReadMode = "off" | "on" | "perView";
export type ViewFlags = Record<ContentType, boolean>;
export type ViewScrollRead = Record<ContentType, ScrollReadOverride>;
/** 第十五批：通知视图时间线的按视图设置（粒度） */
export type ViewTimelineGranularity = Record<ContentType, TimelineGranularity>;
/** 26-2：通知视图时间线的时间基准（发布时间 / 抓取时间），默认发布时间 = 现状 */
export type ViewTimelineTimeBasis = Record<ContentType, TimelineTimeBasis>;
export type QuoteStyle = "block" | "divider" | "card";
/**
 * 文章视图第二栏的排布（reader-transition 批新增；实验布局批增 rows）：
 *   list      = 传统三栏（原「卡片列表」，默认，行为零变化）
 *   inoreader = 列表（图片悬停大图去掉悬停，静态行）
 *   rows      = 缩略图列表：第二栏渲染为紧凑行列表（缩略图 + 标题 + 元信息，无悬停浮层大图），
 *               默认从底部推入正文并覆盖第二栏（仿 Inoreader 列表模式，实验）
 */
export type ArticleLayout = "list" | "inoreader" | "rows";

/**
 * 通知视图的排布档：
 *   timeline = 时间轴（中轴 + 左右交替 + 时间戳贴节点，原形态，默认）
 *   cards    = 卡片流（日期分组 + 单列/宽屏两列轻卡片）
 */
export type NotificationLayout = "timeline" | "cards";

/**
 * 文章视图正文面板的推入方向（对所有文章布局生效）：
 *   right  = 从右往左推入（默认，= 原 Nextflux 式 x:'100vw'→0）
 *   bottom = 从下往上推入（translateY 100%→0，列表行模式默认）
 */
export type ArticlePushDirection = "right" | "bottom" | "down" | "none";
/**
 * 29-4（用户 2026-09-25）：「悬停大图」档下一篇文章多图时的切换触发方式。
 * 三个独立开关，可任意组合（用户原话：「3 个都做成可配置项」）：
 *  - rowWheel   鼠标停在那一行上滚轮 = 切图（这一下不吃列表滚动）
 *  - floatWheel 鼠标移进浮块后滚轮 = 切图（行上的滚轮仍滚列表）
 *  - hSwipe     鼠标横向滑动 = 上一张 / 下一张
 */
export type HoverMultiImageConfig = {
  rowWheel: boolean;
  floatWheel: boolean;
  hSwipe: boolean;
};
/**
 * 已读/未读的全局统一标记（用户 11-14）：
 *   badge = HeroUI `Badge` 角标（**用户拍板的默认**）
 *   dot   = 小圆点（原来只有社交媒体视图有）
 *   dim   = 已读变灰（原来只有其它视图有）
 * 三种都同时作用于所有视图 —— 用户原话：「需要做成可切换的全局统一样式」。
 */
/**
 * 形状 · 圆角基准（第五批 J 项三合一重做：一个 0–24px 连续滑杆，默认 8px）。
 * 持久化只存数值 px；HeroUI 原生比例保留：
 *   Button = calc(var(--radius) * 3)（8px → 24px，旧版默认观感；12 → 36；24 → 72 胶囊）
 *   表单 `--field-radius` = calc(var(--radius) * 1.5)（8 → 12；12 → 18；16 → 24；24 → 36）
 *   订阅图标 `--ui-icon-radius` 跟随基准（= v px；默认 8px）
 *   大容器派生圆角（`--radius-2xl/3xl`、`.rounded-2xl/3xl`）在 index.css 统一封顶 32px。
 */
export const COMPONENT_RADIUS_MIN = 0;
export const COMPONENT_RADIUS_MAX = 24;
export const COMPONENT_RADIUS_DEFAULT = 8;

/** 旧预设 / 旧键字符串 → 对应数值 px；不在表内的旧值 / 脏值回落默认 8。 */
const LEGACY_COMPONENT_RADIUS_MAP = new Map<string, number>([
  ["default", 8],
  ["soft", 12],
  ["xl", 12],
  ["large", 16],
  ["full", 24],
  ["none", 0],
  ["xs", 2],
  ["sm", 4],
  ["lg", 10],
]);

/**
 * 归一圆角基准为 0–24 的整数 px：
 *   数字 → 四舍五入后钳制到 0–24；NaN / Infinity → 默认 8；
 *   旧预设字符串：default→8、soft / xl→12、large→16、full→24、none→0、xs→2、sm→4、lg→10；
 *   数字字符串按数字处理；其余未知脏值 → 默认 8。
 */
export function normalizeComponentRadius(raw: unknown): number {
  if (typeof raw === "number") {
    if (!Number.isFinite(raw)) return COMPONENT_RADIUS_DEFAULT;
    return Math.min(
      COMPONENT_RADIUS_MAX,
      Math.max(COMPONENT_RADIUS_MIN, Math.round(raw)),
    );
  }
  if (typeof raw === "string") {
    const key = raw.trim().toLowerCase();
    const legacy = LEGACY_COMPONENT_RADIUS_MAP.get(key);
    if (legacy !== undefined) return legacy;
    if (key !== "") {
      const parsed = Number(key);
      if (Number.isFinite(parsed)) return normalizeComponentRadius(parsed);
    }
  }
  return COMPONENT_RADIUS_DEFAULT;
}

/**
 * 13-3：未读角标的可自定义项 —— **每一项都直接对应 HeroUI `Badge` 的一个官方 prop**，不自己造。
 * 取值域从 HeroUI 的样式产物里点清：placement 四档 / color 五档（accent·danger·success·warning·default）
 * / size sm·md·lg / variant primary·secondary·soft。
 *
 * 用户 2026-09-18 的裁定：「小圆点那个和角标合并，但是小圆角是设置成默认的，是一个单独的样式，不变的」
 * —— 所以 `content: "dot"` 就是**默认档**，且它保持今天这套固定外观（8px、跟随主题色、压边 2px），
 * 不吃面板里的位置/大小/颜色/外观（那几项只作用于「未读数 / 图标」两档，选圆点时置灰并给出提示）。
 */
export interface UnreadBadgeConfig {
  /** 内容：圆点（默认，固定外观）/ 未读数 / 图标 */
  content: "dot" | "count" | "icon";
  /** 位置（HeroUI `placement` 四档） */
  placement: "top-left" | "top-right" | "bottom-left" | "bottom-right";
  /** 大小（px，6–16） */
  size: number;
  /** 颜色是否跟随主题色（`--accent`）；关掉才用 color / customColor */
  followAccent: boolean;
  /** HeroUI 官方色档 */
  color: "accent" | "danger" | "success" | "warning" | "default";
  /** 自定义颜色（写入 `--accent` 那种做法，仅 followAccent=false 时生效） */
  customColor: string | null;
  /** 外观（HeroUI `variant`） */
  variant: "primary" | "secondary" | "soft";
  /** 压住图标边缘的额外偏移（px，0–12；HeroUI 自带 4px，这里是叠加值） */
  offset: number;
}

/**
 * 「压住边缘」滑杆的上限（23-5：用户要更激进，原上限 6px 太保守）。
 * 12px 时角标已经能整块压进图标里（默认档圆点只有 8px），再大就没有可表达的差别了。
 */
export const MAX_UNREAD_BADGE_OFFSET = 12;

/** 默认 = 今天的样子（12-14 定的那套：左上角、8px 小圆点、跟随主题色、压边 2px） */
export const DEFAULT_UNREAD_BADGE: UnreadBadgeConfig = {
  content: "dot",
  placement: "top-left",
  size: 8,
  followAccent: true,
  color: "accent",
  customColor: null,
  variant: "primary",
  // 「压住边缘」= 角标压进图标里多少 px。21-1：默认 2 → 4（8px 圆点对半压边，
  // 之前 6px 悬空在外、看着像被切掉一半，保证完整显示；面板里可调回去）
  offset: 4,
};

export type UnreadStyle = "badge" | "dot" | "dim";
/**
 * 第一栏（侧栏）订阅行的外观（用户 11-12）：
 *   default       = 现在这样，只有订阅名
 *   name_and_site = 名称 + @源站（悬浮源站可点，直接开主页）
 */
export type SidebarFeedAppearance = "default" | "name_and_site";
/**
 * 视图切换器样式（2026-12-24 用户需求，默认 classic = 经典）：
 *   classic = 经典：桌面侧栏分段胶囊 + 移动端贴底通栏
 *   panel   = 面板：桌面「当前视图条 + 视图面板」+ 移动端悬浮胶囊
 * 桌面与移动端共用这一个共享设置。
 */
export type ViewSwitcherStyle = "classic" | "panel";

/**
 * 视图切换放不下时的排布方式（2026-12-24）：
 *   scroll  = 单行横向滑动（两侧有非交互箭头提示；桌面端可按住鼠标左右拖动）
 *   squeeze = 挤压：不滑动、不换行，全部视图挤在同一行内按宽度等分（原经典样式）
 *   wrap    = 自动换行多行，所有可见项完整显示
 * 仅作用于桌面侧栏的经典样式；移动端底栏始终横向滑动。
 */
export type ViewSwitcherOverflow = "scroll" | "squeeze" | "wrap";

interface UISettings {
  feedColWidth: number;
  entryColWidth: number;
  sidebarVisible: boolean;
  /**
   * 内容区白色背景（2026-12-23 用户需求，默认开 = 现状）：
   * 开 = 内容面板是一张 bg-card 白色圆角卡片（带阴影，浮在页面底色上）；
   * 关 = 内容面板背景透明，阴影保留，透出页面底色。
   * 对所有桌面视图生效：经典三栏、两栏（hideList）、覆盖（coverList）与内联（inlineContent）。
   */
  contentPanelBackground: boolean;
  /**
   * 文章阅读进度条（issue #31，默认开 = 现状）：
   * 关掉后正文工具栏下方不再渲染进度条。
   */
  readingProgressBar: boolean;
  /** 视图切换器样式（见 ViewSwitcherStyle）：桌面侧栏与移动端底栏共用。 */
  viewSwitcherStyle: ViewSwitcherStyle;
  /** 视图切换放不下时的排布方式（见 ViewSwitcherOverflow）：横滑、挤压或换行（仅桌面经典样式）。 */
  viewSwitcherOverflow: ViewSwitcherOverflow;
  /**
   * R18 保护（跨设备同步的全局开关，默认开）：
   * 开启时，属于 R18 订阅的条目在【所有列表视图 + 悬停/长按预览】里整卡模糊
   * （缩略图/标题/摘要都看不清），点开详情正文与图片灯箱仍然清晰。
   * 关闭时一律不模糊。判定见 `hooks/useIsR18.ts`。
   */
  r18Protection: boolean;
  /**
   * 图片视图的排布：
   *  - grid = 网格（按原图比例排；原先的「正方格」样式已按用户要求删除）
   *  - hover = 悬停大图（实验）
   * 历史遗留值（老数据里的 "wall" / "masonry" 等）读取时按 `resolvePictureLayout()` 归一为 grid。
   */
  pictureLayout: "grid" | "hover";
  /**
   * 图片视图「多图叠加」（默认开）：
   *  - true：多条图片的条目在瀑布流里叠成一摞（照片叠层 + 张数角标），
   *    点击进灯箱左右切换查看该条目的全部图片；
   *  - false：条目的所有图片逐张单独占一个格子铺进瀑布流。
   * 只作用于图片视图的网格档（按原图比例的瀑布流）。
   */
  pictureMultiStack: boolean;
  /**
   * 视频视图（issue #11）：每行显示几列。
   * - auto（默认）= 原版按宽度断点自适应（sm 2 / lg 3 / xl 4），卡片铺满列宽；
   * - 2/3/4/5/6 = 直选固定列数，单卡最大 360px、少列居中，避免两张巨卡。
   */
  videoColumns: VideoColumns;
  /** 视频视图布局形态：grid（多列缩略图墙） / list（横向列表，每行一个）。 */
  videoLayout: VideoLayout;
  /**
   * 推荐视图混排里的播客 / 视频卡片头部排布：
   *  - false（默认）：头像左列 + 订阅栏与一句话摘要在内容列上方（图左文右，标题在摘要下）；
   *  - true：头像 + 订阅栏 + 一句话摘要全部移到封面/缩略图右侧，整卡变成图左、右侧全部文字。
   */
  recommendMediaInlineHeader: boolean;
  /** @deprecated 旧键，仅用于迁移读取（视频默认「播完自动标已读」） */
  videoMarkReadOnFinish: boolean;
  /** @deprecated 旧键，仅用于迁移读取（播客默认「播完自动标已读」） */
  podcastMarkReadOnFinish: boolean;
  /**
   * 28-7a：图片视图「悬停大图」档的尺寸自定义（用户 2026-09-25）。
   * 两个维度各自二选一，互不绑定，可混搭：
   *  - hoverRowHeight：行高尺度。compact = 5179 现值（padding 10px/标题 14.5px·500）；
   *    comfortable = 5175（longpost 树）那套（13px / 15px·400）。
   *  - hoverImageSize：悬停浮块尺寸。small = 5179 现值（上游 400×250）；
   *    large = 5175 那套（min(560px, 42vw)）。
   * 默认 compact + small（= 用户说的「5179 的设置，这是默认设置」）。
   */
  hoverRowHeight: "compact" | "comfortable";
  /** 文章「Inoreader列表」的行高尺度；与图片悬停大图分开，默认紧凑 */
  articleListRowHeight: "compact" | "comfortable";
  /** Inoreader 列表：行左侧快捷按钮的显示方式（滑出/悬浮显示/常显） */
  articleQuickActionMode: "expand" | "hover" | "always";
  /** Inoreader 列表：移动端优先完整标题（true=标题可换行、来源时间在第二行；false=旧样式单行截断） */
  articleMobileFullTitle: boolean;
  /** 「Inoreader列表」首次打开时是否已问过「文章视图是否也隐藏分界限」 */
  inoreaderSplitterPromptShown: boolean;
  /**
   * 11-24（用户第 3 条）：首次提示里点了「文章也关闭」→ true。
   * 作用是让「切走 Inoreader 布局时自动恢复文章分界限」只恢复**这条提示替用户关的**，
   * 不碰用户在设置里自己手动关掉的情况（防止误伤）。恢复后立即置回 false。
   */
  inoreaderSplitterAutoOff: boolean;
  /** 「Inoreader列表」正文栏外框：subtle = 淡边框（默认），none = 卡片档无边框，full = 原样（无边框全宽） */
  articlePaneFrame: ArticlePaneFrame;
  hoverImageSize: "small" | "large";
  /** 29-4：悬停大图档「多图切换」的三个触发开关（默认只开行上滚轮） */
  hoverMultiImage: HoverMultiImageConfig;
  /**
   * 29-1（用户 2026-09-25，2026-12-25 并入新样式）：通知视图的正文放哪儿。
   *  false（默认）= 卡片内：点展开箭头就地展开正文；
   *  true = 悬停浮块：卡片只留「来源行 + 标题」，正文改成鼠标悬浮时弹浮块显示
   *  （触屏 / coarse pointer 仍按卡片内展开兜底）。
   * 两种档的时间线/卡片流骨架完全相同。
   */
  notificationBodyOnHover: boolean;
  /** 通知视图排布：timeline = 时间轴（默认）；cards = 卡片流。 */
  notificationLayout: NotificationLayout;
  /**
   * 文章视图第二栏的排布：
   *  list = 传统三栏（默认）；inoreader = 列表（图片悬停大图去掉悬停，静态行）；
   *  rows = 缩略图列表（实验）。
   * reader-transition 批新增（用户 2026-09-25）；实验布局批增 rows；m00883 批增 inoreader。
   */
  articleLayout: ArticleLayout;
  /**
   * 文章视图正文面板的推入方向（对所有文章布局生效）。
   * 预设随 articleLayout 切换自动套（setArticleLayout 内统一处理，之后可手改）。
   */
  articlePushDirection: ArticlePushDirection;
  /**
   * 文章视图正文栏是否覆盖第二栏条目栏（默认 false）。
   * true：已选中时正文浮在第二栏之上覆盖它；未选中时第三栏不占位（仿 Inoreader 列表）。
   */
  articleCoverList: boolean;
  /**
   * 实验性/不稳定设置（默认全关）：
   *  - experimentalFeaturesEnabled 总开关：关闭 = 下列两项实验布局入口全部隐藏
   *  - experimentalPictureHover  图片视图 · 悬停大图布局入口
   *  - experimentalArticleRows   文章视图 · 缩略图列表入口
   * 语义：只控制这些实验布局在「选择器 / 顶栏」里的可见性，不影响已选中布局的渲染。
   */
  experimentalFeaturesEnabled: boolean;
  experimentalPictureHover: boolean;
  experimentalArticleRows: boolean;
  /** 列表卡片的缩略图档位（对齐 Nextflux 的卡片图尺寸） */
  cardImageSize: CardImageSize;
  /** 卡片摘要显示行数，0 = 不显示摘要 */
  cardPreviewLines: number;
  /**
   * 47-1（用户 2026-10-12）：第二栏「只显示未读」那一档。
   * 默认 `true`（打开就是未读优先）；用户手动切到「显示全部」时写回这里，
   * 下次打开仍是他上次那档（地址栏没带 `?unread` 时按它兜底，见 `lib/router.ts`）。
   */
  unreadOnly: boolean;
  /** 正文排版（本地偏好，不进后端设置） */
  entryFontFamily: string;
  entryFontSize: number;
  entryLineHeight: number;
  /** 正文字体颜色（hex 或空串；空 = 沿用 `.reading-prose` 默认的 68% 前景色混合） */
  entryFontColor: string;
  /** 正文加粗字体颜色（hex 或空串；空 = 沿用 `var(--foreground)`） */
  entryBoldFontColor: string;
  /** 正文字体粗细（300–700；默认 400 = 沿用现状，不改外观） */
  entryFontWeight: number;
  /**
   * ② 按角色（内容类型）的样式覆盖表：标题/元信息/正文/小标题/引用/代码/表格/图片/链接/加粗。
   * 未设置的属性 = 沿用默认渲染（空对象 = 与改造前逐像素一致）。随 UISettings 整包存本地 +
   * 走 `GET/PUT /api/settings/ui` 跨设备同步（shared 区）。旧的扁平 entry* 键作为迁移来源，
   * 由 `resolveReadingStyle()` 回填到 body / strong 角色，见 lib/reading-style.ts。
   */
  readingStyle: ReadingStyleSettings;
  /**
   * 移动端：侧栏是否展示视图切换（内置四类 + 插件视图）。
   * 默认关 —— 底部内容轨才是手机上的主入口，侧栏再放一份只会重复。
   * 关闭时只隐藏切换器，不改变底栏读取的视图列表/顺序。
   */
  mobileSidebarShowViews: boolean;
  /**
   * 移动端条目长按菜单的位置：
   *  - sheet = 底部面板（默认，单手可达）
   *  - anchor = 在长按位置附近弹出浮层（V1 的形态）
   */
  mobileEntryMenuPlacement: "sheet" | "anchor";
  /**
   * 移动端条目左滑露出的动作按钮样式：
   *  - flat = 旧版扁平方块（默认）
   *  - circle = 独立圆形按钮（描边 + 卡片底 + 阴影）
   */
  mobileSwipeActionStyle: "flat" | "circle";
  /**
   * 移动端正文页滑动切篇的手势模式（所有视图正文生效）：
   *  - horizontal = 左右滑动（默认）：左滑下一篇、右滑上一篇
   *  - vertical   = 上下滑动：在页边下拉上一篇、上拉下一篇
   */
  mobileEntrySwipeMode: "horizontal" | "vertical";
  /** 社交媒体视图里，条目正文过短（只给摘要）时是否自动抓正文 */
  fetchReadableByView: ViewFlags;
  /**
   * @deprecated 2026-12-24 设置项已移除：进视口预载恒开。保留键仅用于旧包同步兼容。
   */
  entryPrefetch: boolean;
  /**
   * 正文 iframe 视频的额外白名单站点（域名或完整 URL）。
   * 内置 bilibili / YouTube / Wistia 已在代码里，这里只放用户自己加的小站。
   */
  iframeVideoHosts: string[];
  /**
   * 未知站点的 iframe 视频是否显示「点击加载」占位（默认开）。
   * 关掉 = 回到「域名 + ↗」外链药丸，完全不加载第三方 iframe。
   */
  iframeUnknownClickToLoad: boolean;
  /** 社交媒体视图里，长贴是否默认展开（不折叠）；通知视图已固定为新样式（无长贴自动展开） */
  expandLongByView: Partial<ViewFlags>;
  /**
   * 第一栏（订阅栏）与第二栏之间那条分界限，在哪些视图里显示。
   * 用户 2026-09-18 要求：可以按视图关掉（例如图片/社交媒体视图里不显示）。
   * 默认全开 = 与改之前完全一致。
   */
  splitterVisibleByView: ViewFlags;
  /**
   * 双栏（订阅侧栏 + 内容）分界限的「自动隐藏」（用户 11-24 第 3 条）。
   *   开  = 第一栏那条线平时不画，鼠标悬浮到分界处（或拖拽）时才出现 → PanelSplitter 用 "hover" 档；
   *   关（默认）= 平时也画这条线 = 改之前的样子 → "always"。
   * 与 `splitterVisibleByView` **正交**：那条管「这个视图画不画」（=false 时完全不画，优先级更高），
   * 这条管「画的时候平时画不画」。第二栏（条目 ↔ 正文）那条不受这条影响，仍保持 hover 原逻辑。
   */
  splitterAutoHide: boolean;
  /** 减少动态效果：涟漪、过渡、折叠动画一律压到最短（系统 prefers-reduced-motion 也会自动生效） */
  reduceMotion: boolean;
  /**
   * 引文（引用推文）的呈现：
   *   block   = 强调色竖线 + 淡底（默认，我们原来的样子）
   *   divider = Folo 那样一条很浅的分割线
   *   card    = 卡片（描边 + 圆角 + 淡底 + 轻阴影，用户 2026-09-18 要求新增）
   */
  quoteStyle: QuoteStyle;
  /** 订阅图标角标总开关（默认开）；关闭后所有角标隐藏，推荐视图恢复名称旁文字标签 */
  feedIconBadges: boolean;
  /** 图标角标显示范围：仅订阅栏 / 仅条目 / 都显示 */
  feedIconBadgeScope: FeedIconBadgeScope;
  /** 全局隐藏的徽标键列表（缺省显示） */
  feedIconBadgeHidden: string[];
  /**
   * 形状 · 圆角基准（唯一持久化键，数值 px，0–24，默认 8）：
   * 落 `--radius = {v}px`（HeroUI 原生按钮 ×3、表单 `--field-radius` ×1.5）与 `--ui-icon-radius = {v}px`；
   * 订阅图标跟随基准；大容器派生圆角在 index.css 统一封顶 32px。
   */
  componentRadius: number;
  /** 已读/未读的标记样式（全局统一，见 UnreadStyle） */
  unreadStyle: UnreadStyle;
  /** 13-3：未读角标的外观配置（选「角标」档时生效） */
  unreadBadge: UnreadBadgeConfig;
  /** 第一栏订阅行的外观（默认只有名称；可切成「名称 + @源站」） */
  sidebarFeedAppearance: SidebarFeedAppearance;
  /**
   * 主题色（用户 11-13）：用户自选的强调色，`null` = 跟随当前主题（默认）。
   * 落地方式：在 `<html>` 上写内联的 `--accent` / `--accent-foreground` ——
   * 内联样式压过 `[data-theme=…]` 里各主题自带的那对值，所以明暗主题都跟着这个色走。
   */
  accentColor: string | null;
  /**
   * 正文代码块是否显示行号（Nextflux 也有这个开关，但它默认关）。
   * 用户 2026-09-17 明确要「代码块显示行号」，所以这里默认开；不想要的去 外观 → 阅读 关掉。
   */
  showLineNumbers: boolean;
  /** 界面整体缩放：改的是 rem 基准字号，1 = 标准（对应 16px） */
  uiScale: number;
  /** 界面字体（英文/主字体 token）："" = 跟随系统主题；作用于侧栏、按钮、设置等 UI 文字 */
  uiFontFamily: string;
  /**
   * 界面中文字体 token：undefined = 与英文字体同一字体；"" = 中文跟随系统主题（显式值，
   * 不能当未设置丢弃）；其它取值同 uiFontFamily。
   */
  uiFontFamilyCjk?: string;
  /** 56：文本朗读语速倍率（0.5–2，默认 1） */
  ttsRate: number;
  /** 56：文本朗读首选语音（SpeechSynthesisVoice.voiceURI；空 = 跟随系统默认） */
  ttsVoiceURI: string;
  /** PART 3：朗读引擎，browser = 浏览器 Web Speech；cloud = 后端 /api/tts（默认 browser） */
  ttsEngine: "browser" | "cloud";
  /** PART 3：云端音色来源，ai = 跟随 AI（后端设置）；custom = 自定义音色/模型（默认 ai） */
  ttsVoiceSource: "ai" | "custom";
  /** PART 3：自定义云端音色（空 = 交给后端默认/跟随 AI） */
  ttsCloudVoice: string;
  /** PART 3：自定义云端模型（空 = 交给后端默认/跟随 AI） */
  ttsCloudModel: string;
  /** PART 3：云端 TTS 指定服务商 id（空 = 跟随当前使用中的 AI 服务商） */
  ttsProviderId: string;
  /**
   * 按视图的「已读判定」（2026-12-24；2026-12-25 含推荐视图）：只记录显式改动过的视图，
   * 未设置的按旧键迁移 / 默认档解析（滚动类含推荐默认 clickOnly，视频 / 播客默认 onFinish）。
   * 解析见 lib/read-decision.ts。
   */
  readDecisionByView: Partial<Record<ListViewType, ReadDecision>>;
  /** @deprecated 旧键，仅用于迁移读取（原「滚动标已读」总开关形态） */
  scrollReadMode?: ScrollReadMode;
  /** @deprecated 旧键，仅用于迁移读取（原按视图滚动标已读覆盖） */
  scrollReadByView: ViewScrollRead;
  /** @deprecated 旧键，仅用于迁移读取（原已读判定时机） */
  scrollReadTimingByView: Record<ContentType, ScrollMarkReadTiming>;
  /** @deprecated 2026-12-24 设置项已移除：已读条目先别消失恒开。保留键仅用于同步兼容。 */
  scrollReadDeferRemoval: boolean;
  /**
   * 头部「已读」按钮左键执行的动作：`all` = 全部标记已读（默认）；`above` = 可视区域以上标为已读。
   * 无论选哪个，右键菜单 / 「更多」面板始终提供「另一个」动作。图片视图无「以上」概念，恒为全部已读。
   */
  markReadAction: "all" | "above";
  /**
   * 第十五批（15-5）：通知视图时间线的**时间粒度**（只影响分组与节点标注，不重新请求数据）。
   * 放在 ByView 家族里是为了和「按视图设置」其他项同一套存储（只有 notification 会用到）。
   */
  timelineGranularityByView: ViewTimelineGranularity;
  /**
   * 26-2：通知视图时间线的**时间基准**（发布时间 / 抓取时间），默认发布时间。
   * 放在 ByView 家族里是为了和「按视图设置」其他项同一套存储（只有 notification 会用到）。
   */
  timelineTimeBasisByView: ViewTimelineTimeBasis;
  /**
   * 窄栏自动合一栏（默认开）：时间线容器宽度 < 385px 时退化成单侧
   * （左时间列 + 右卡片），关掉则始终左右交替。
   */
  timelineSingleSideByView: ViewFlags;
  /**
   * 正文工具栏自定义（显示 / 隐藏 + 拖拽排序）。
   * 存 `{ id, hidden }[]`，顺序即渲染顺序；读取时统一走
   * `lib/entry-toolbar.ts` 的 `normalizeEntryToolbar` 归一。
   */
  entryToolbar: EntryToolbarItem[];
  /**
   * 悬浮目录（桌面第三栏）：目录条 / 面板贴在正文区的哪一侧。
   * 走 `shared` 同步（跨设备一致），默认右侧。
   */
  tocSide: "left" | "right";
  /**
   * 进入文章时目录是否默认展开为悬浮面板（true）/ 收起为目录条（false，默认）。
   * 只决定「进场那一刻」的形态，和目录条自身的展开/收起是两回事。
   *
   * 2026-12-03：设置面板里的「文章目录」分组（含本项）已删除，**当前没有任何写入口**，
   * 实际恒为默认 false（`App.tsx` 里不再从 store 读它）。保留字段只为兼容已同步的旧数据包
   * 与 `EntryContent` / `EntryToc` 的既有 props 契约；若要恢复可调，得先补回设置入口。
   */
  tocDefaultExpanded: boolean;
  /** 目录条 / 面板的垂直位置比例（0–1，默认 0.5 = 居中），拖动后写回、跨设备同步 */
  tocOffsetY: number;
  /** 目录是否固定（固定后正文向对侧让位），默认 false */
  tocPinned: boolean;
  /**
   * 整页显示效果（染色 / 纸纹 / 压暗 / 灰度）；跨设备同步的全局偏好，
   * 归一规则见 `screen-effect/model.ts`，渲染层见 `screen-effect/ScreenEffectLayer.tsx`。
   */
  screenEffect: ScreenEffectState;
}

/**
 * 21 批（2026-09-18）：设置搬到服务端后，localStorage 退化成**本地缓存** ——
 * 首屏照旧同步读它（不闪），服务端值拉回来再对账覆盖。
 */
const STORAGE_SPEC = LS_KEYS.uiSettings;

/**
 * **尺寸/布局类**：这些按设备分套存（桌面 / 手机各一份）。
 *
 * 用户拍板的理由：桌面 `feedColWidth=256`、`uiScale` 这类值同步到手机上直接没法用，
 * 所以「跨设备一致」只对共用那部分成立，尺寸类各设备自己一套。
 */
/**
 * 28-7：把历史遗留的 pictureLayout 归一。
 * 老数据里的 "masonry" 表示「按原图比例那一档」，合并后它 = 网格档；
 * 已下线的 "wall"（照片墙）以及其它认不得的值一律回落 grid。
 */
export function resolvePictureLayout(layout: string): "grid" | "hover" {
  if (layout === "hover") return "hover";
  return "grid";
}

/**
 * 实验布局批：某一档文章布局的「自动预设」——切换布局时由 setArticleLayout 统一套用。
 *   list      → right + cover=false
 *   inoreader → down  + cover=false（整列一条滚动流，正文接在列表末尾）
 *   rows      → bottom + cover=true
 */
export function articleLayoutPreset(layout: ArticleLayout): {
  articlePushDirection: ArticlePushDirection;
  articleCoverList: boolean;
} {
  if (layout === "rows") {
    return { articlePushDirection: "bottom", articleCoverList: true };
  }
  if (layout === "inoreader") {
    return { articlePushDirection: "down", articleCoverList: false };
  }
  return { articlePushDirection: "right", articleCoverList: false };
}

/**
 * 实验布局批：当前哪些实验布局入口应当可见。
 * 只看「入口可见性」——关闭不等于让已选中的实验布局失效（那个照常渲染）。
 * 总开关关 = 两项全不可见。
 */
export interface ExperimentalLayoutVisibility {
  pictureHover: boolean;
  articleRows: boolean;
}

export function resolveExperimentalLayoutVisibility(
  settings: Pick<
    UISettings,
    | "experimentalFeaturesEnabled"
    | "experimentalPictureHover"
    | "experimentalArticleRows"
  >,
): ExperimentalLayoutVisibility {
  const master = settings.experimentalFeaturesEnabled === true;
  return {
    pictureHover: master && settings.experimentalPictureHover === true,
    articleRows: master && settings.experimentalArticleRows === true,
  };
}

export const DEVICE_SCOPED_UI_KEYS = [
  "feedColWidth",
  "entryColWidth",
  "uiScale",
  "uiFontFamily",
  "uiFontFamilyCjk",
  "sidebarVisible",
  "ttsRate",
  "ttsVoiceURI",
  "ttsEngine",
  "ttsVoiceSource",
  "ttsCloudVoice",
  "ttsCloudModel",
  "ttsProviderId",
] as const;

const DEVICE_SCOPED = new Set<string>(DEVICE_SCOPED_UI_KEYS);

/**
 * 28-8：改完**不弹**「已保存」的设置键（用户 2026-09-25 反馈）。
 *
 * 判据是「结果肉眼立即可见」：拖出来的列宽、切过去的档位与样式、拖出来的整体缩放 ——
 * 用户看着界面就知道已经变了，每动一下弹一句只会刷屏（他说「轻轻调一下下面就弹个框，太频繁了」）。
 * 需要确认自己有没有改成功的（开关、下拉、数值输入）仍然照弹。
 */
const SILENT_SAVE_UI_KEYS = new Set<string>([
  // 拖宽度类
  "feedColWidth",
  "entryColWidth",
  "uiScale",
  // 界面字体：改完整个界面当场换字，不弹「已保存」
  "uiFontFamily",
  "uiFontFamilyCjk",
  // 切档位 / 切样式类
  "pictureLayout",
  "articleLayout",
  "notificationLayout",
  "articlePushDirection",
  "articleCoverList",
  // 正文字体颜色 / 加粗色 / 字重：改动在阅读区当场可见，不必弹「已保存」
  "entryFontColor",
  "entryBoldFontColor",
  "entryFontWeight",
  // 实验布局批：实验开关与两个入口开关，勾选后子项禁用态/入口立即变化，不必再弹「已保存」
  "experimentalFeaturesEnabled",
  "experimentalPictureHover",
  "experimentalArticleRows",
  // 图片视图「多图叠加」：开关一按瀑布流当场在「叠成一摞 / 逐张铺开」之间切换，不必弹「已保存」
  "pictureMultiStack",
  "videoColumns",
  "videoLayout",
  "recommendMediaInlineHeader",
  "hoverRowHeight",
  "articleListRowHeight",
  "articleQuickActionMode",
  "articleMobileFullTitle",
  "mobileSwipeActionStyle",
  "mobileEntrySwipeMode",
  "inoreaderSplitterPromptShown",
  "articlePaneFrame",
  "hoverImageSize",
  // 11-24：分界限的显示方式在侧栏边上当场就变（且切走 Inoreader 布局时的自动恢复不该弹框）
  "splitterVisibleByView",
  "splitterAutoHide",
  "inoreaderSplitterAutoOff",
  // 47-1：切「只显示未读 / 显示全部」，列表当场就换了，不必再弹一句
  "unreadOnly",
  // 文章工具栏：拖拽排序/显隐在设置面板里当场可见，不必每动一下弹「已保存」
  "entryToolbar",
  // 正文视频：加/删域名 Chip 与开关状态当场可见，不必再弹「已保存」
  "iframeVideoHosts",
  "iframeUnknownClickToLoad",
  // 悬浮目录：拖动/固定/吸附在阅读区当场可见，不必每次弹「已保存」
  "tocSide",
  "tocOffsetY",
  "tocPinned",
  // 内容区白色背景：开关一按所有视图的内容面板马上去掉/恢复白底，效果当场可见
  "contentPanelBackground",
  // 视图切换器样式：切「经典 / 面板」时侧栏与移动底栏当场换样，不必弹保存提示
  "viewSwitcherStyle",
  // 视图切换排布：横滑 / 换行当场生效，不必弹保存提示
  "viewSwitcherOverflow",
  // 整页显示效果：滑杆拖动时界面当场变化，不必每动一下弹「已保存」
  "screenEffect",
]);

/** 存储/同步的整包形状（与 `types/settings.ts` 的 UISettingsPackage 同形） */
export interface UISettingsPackageShape {
  shared: Record<string, unknown>;
  device: {
    desktop: Record<string, unknown>;
    mobile: Record<string, unknown>;
  };
}

/**
 * 不在 defaultUISettings 里、默认值是 `undefined` 的键 —— 类型不可能从默认值推出来，
 * 必须在这里显式放行，否则会被下面的类型闸门当成「脏值」丢掉。
 */
const OPTIONAL_UI_KEYS = new Set<string>([
  "scrollReadMode",
  "uiFontFamilyCjk",
]);

/**
 * 默认值是字符串、但**允许显式 `null`** 的键。
 * `accentColor`：新装默认 `"#000000"`（与生产实例一致），用户仍可显式清空成 `null`
 * 表示「跟随当前主题自带的强调色」。`null` 的 `typeof` 是 `"object"`，过不了下面对
 * `typeof fallback`（`"string"`）的比对，所以要在类型闸门前单独放行。
 */
const NULLABLE_STRING_KEYS = new Set<string>(["accentColor"]);

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function emptyPackage(): UISettingsPackageShape {
  return { shared: {}, device: { desktop: {}, mobile: {} } };
}

/** 认得的档位集合（用来丢弃老档位，如 18 批去掉的 `md` 6px） */
const SWIPE_ACTION_STYLES = new Set<string>(["flat", "circle"]);

/** 正文栏外框的合法档位（老数据里的 default 会在下方迁成 subtle）。 */
const ARTICLE_PANE_FRAMES = new Set<string>(["subtle", "none", "full"]);

/** 悬浮目录可以贴的边：左 / 右。 */
const TOC_SIDES = new Set<string>(["left", "right"]);

/**
 * 上个未发布改版的临时键 `videoCardSize` → 新的列数（compact→5 / standard→4 / large→3）。
 * 迁移后这个键会被删除，避免脏数据继续跨设备同步。
 */
function legacyVideoCardSizeToVideoColumns(value: string): VideoColumns | undefined {
  switch (value) {
    case "compact":
      return 5;
    case "standard":
      return 4;
    case "large":
      return 3;
    default:
      return undefined;
  }
}

/**
 * 视频布局（issue #11）脏值清洗：列数只认 auto 或 2/3/4/5/6，
 * 非法值删除、让读取方回落默认 auto；旧临时键 `videoCardSize` 按观感迁移成列数后删除。
 * 抽成纯函数既供 sanitizeBag 调用，也便于单测锁定容错。
 */
export function sanitizeVideoLayoutBag(
  out: Record<string, unknown>,
  legacyVideoCardSize?: unknown,
): void {
  // 布局形态只认 grid / list：sanitizeBag 的类型门只挡非字符串，挡不住乱七八糟的字符串，
  // 认不得的删掉，读取方回落默认 grid。
  if (
    out.videoLayout !== undefined &&
    out.videoLayout !== "grid" &&
    out.videoLayout !== "list"
  ) {
    delete out.videoLayout;
  }
  // 合法列数 = "auto" 或数字且在 [2,3,4,5,6] 里；字符串 / 越界 / 布尔等脏值一律删掉。
  if (out.videoColumns !== undefined) {
    const value = out.videoColumns;
    const valid =
      value === "auto" ||
      (typeof value === "number" &&
        (VIDEO_COLUMNS_OPTIONS as readonly (number | string)[]).includes(value));
    if (!valid) delete out.videoColumns;
  }
  // 兼容上个未发布改版的临时键 videoCardSize：
  // 只有在没有合法 videoColumns 时才按观感迁移（有合法列数则优先用它）。
  const legacyCardSize =
    typeof legacyVideoCardSize === "string"
      ? legacyVideoCardSize
      : typeof out.videoCardSize === "string"
        ? out.videoCardSize
        : undefined;
  if (out.videoColumns === undefined && legacyCardSize !== undefined) {
    const migrated = legacyVideoCardSizeToVideoColumns(legacyCardSize);
    if (migrated !== undefined) out.videoColumns = migrated;
  }
  // 迁移后（或无论是否迁移）都删掉废弃键，避免脏数据继续同步。
  if ("videoCardSize" in out) delete out.videoCardSize;
}

/**
 * 收窄一个 bag：只留认识的键、类型对得上的值；对象型的项与默认值浅合并
 * （防止服务端/导入回来的半份配置把组件读成 undefined）。
 */
export function sanitizeBag(input: unknown): Record<string, unknown> {
  if (!isPlainObject(input)) return {};

  const out: Record<string, unknown> = {};
  const defaults = defaultUISettings as unknown as Record<string, unknown>;

  for (const [key, value] of Object.entries(input)) {
    const fallback = defaults[key];
    // ② 按角色样式表：逐角色逐字段白名单 + 区间校验（对象型，不能走下面的浅合并，
    // 否则脏角色/脏属性会被原样带进来）。
    if (key === "readingStyle") {
      out.readingStyle = sanitizeReadingStyle(value);
      continue;
    }
    // 整页显示效果：逐字段归一下夹取（非法 tint / 越界数值 / 非布尔都在归一内回落），
    // 不走下面的浅合并，免得脏字段被原样带进 CSS 层。
    if (key === "screenEffect") {
      out.screenEffect = normalizeScreenEffect(value);
      continue;
    }
    // 界面中英文字体：默认 undefined 的可选键，且 "" 是「中文跟随系统」的显式值，
    // 必须在类型闸门前特判放行、按字符串截断保留空串。
    if (key === "uiFontFamily" || key === "uiFontFamilyCjk") {
      if (typeof value === "string") out[key] = value.trim().slice(0, 200);
      continue;
    }
    // 视频列数默认是字符串 "auto"，但历史/跨设备值可能是数字 2–6：类型闸门会按
    // fallback 的 string 把数字全丢掉，所以这里先特判放行，再由 sanitizeVideoLayoutBag 校验。
    if (key === "videoColumns") {
      if (value === "auto" || typeof value === "number") out[key] = value;
      continue;
    }
    // iframe 站点白名单：数组逐项归一成主机名，丢掉空值/非法值，去重。
    if (key === "iframeVideoHosts" && Array.isArray(value)) {
      const hosts: string[] = [];
      for (const item of value) {
        if (typeof item !== "string") continue;
        const normalized = normalizeIframeVideoHost(item);
        if (normalized && !hosts.includes(normalized)) hosts.push(normalized);
      }
      out[key] = hosts;
      continue;
    }
    // 默认是字符串、但允许显式 null 的键（accentColor=「跟随主题」）：先于类型闸门放行。
    if (NULLABLE_STRING_KEYS.has(key)) {
      if (value === null || typeof value === "string") out[key] = value;
      continue;
    }
    // 图标角标显示范围：只认 sidebar / entries / both，脏值丢弃回落默认 both。
    if (key === "feedIconBadgeScope") {
      if (value === "sidebar" || value === "entries" || value === "both") {
        out[key] = value;
      }
      continue;
    }
    // 图标角标全局隐藏列表：只留非空字符串键，去重、限量，避免脏数据无限膨胀。
    if (key === "feedIconBadgeHidden" && Array.isArray(value)) {
      const keys: string[] = [];
      for (const item of value) {
        if (typeof item !== "string") continue;
        const trimmed = item.trim();
        if (!trimmed || keys.includes(trimmed)) continue;
        if (keys.length >= 200) break;
        keys.push(trimmed);
      }
      out[key] = keys;
      continue;
    }
    // 已读按钮动作：白名单枚举校验，脏值/大小写变体回退 "all"。
    // 否则任何非 "all" 的字符串都会被头部按 "above" 处理，静默反转左右键语义。
    if (key === "markReadAction") {
      if (value === "all" || value === "above") out[key] = value;
      continue;
    }
    // 视图切换器样式：只认 classic / panel，脏值丢弃回落默认 classic。
    if (key === "viewSwitcherStyle") {
      if (value === "classic" || value === "panel") out[key] = value;
      continue;
    }
    // 视图切换排布：只认 scroll / squeeze / wrap，脏值丢弃回落默认 wrap。
    if (key === "viewSwitcherOverflow") {
      if (value === "scroll" || value === "squeeze" || value === "wrap") {
        out[key] = value;
      }
      continue;
    }
    // 通知排布：只认 timeline / cards，脏值丢弃回落默认 timeline。
    if (key === "notificationLayout") {
      if (value === "timeline" || value === "cards") out[key] = value;
      continue;
    }
    // 图片排布：只认 grid / hover；已下线的 wall、历史 masonry 等脏值丢弃回落 grid。
    if (key === "pictureLayout") {
      if (value === "grid" || value === "hover") out[key] = value;
      continue;
    }
    // 文章排布：只认 list / inoreader / rows；已下线的 hover 等脏值丢弃回落 list。
    if (key === "articleLayout") {
      if (value === "list" || value === "inoreader" || value === "rows") {
        out[key] = value;
      }
      continue;
    }
    // 移动端正文滑动切篇模式：只认 horizontal / vertical，脏值丢弃回落默认左右滑动。
    if (key === "mobileEntrySwipeMode") {
      if (value === "horizontal" || value === "vertical") out[key] = value;
      continue;
    }
    if (fallback !== undefined && fallback !== null) {
      if (typeof value !== typeof fallback) continue;
      if (isPlainObject(fallback) && isPlainObject(value)) {
        const merged = { ...fallback, ...value };
        // 通知视图的长贴自动展开已删除（固定为新样式）；旧包里的 notification 值丢弃。
        if (key === "expandLongByView") delete merged.notification;
        out[key] = merged;
        continue;
      }
      out[key] = value;
      continue;
    }
    if (OPTIONAL_UI_KEYS.has(key) && typeof value === "string") {
      out[key] = value;
    }
  }

  // 18 批改键名：`buttonRadius` → `componentRadius`。第五批重做为单一数值基准（0–24px，默认 8）。
  // 老值迁移：旧预设字符串（default→8、soft/xl→12、large→16、full→24、none→0、xs→2、sm→4、lg→10）
  // 与数字字符串 / 越界数字统一归一到 0–24；未知脏值回落 8。
  // 旧的 `fieldRadius` / `iconRadius` 两个独立键已废弃，安全丢弃、不报错。
  const primaryRadius =
    input.componentRadius !== undefined &&
    input.componentRadius !== null &&
    input.componentRadius !== ""
      ? input.componentRadius
      : input.buttonRadius;
  if (
    primaryRadius !== undefined &&
    primaryRadius !== null &&
    primaryRadius !== ""
  ) {
    out.componentRadius = normalizeComponentRadius(primaryRadius);
  } else {
    delete out.componentRadius;
  }
  delete out.fieldRadius;
  delete out.iconRadius;

  // 枚举型设置认不得的值直接丢掉，回落默认档，避免设置页「一个都不选中」。
  if (
    typeof out.mobileSwipeActionStyle === "string" &&
    !SWIPE_ACTION_STYLES.has(out.mobileSwipeActionStyle)
  ) {
    delete out.mobileSwipeActionStyle;
  }

  // 正文栏外框合并了旧的「原样」档：老版 articlePaneStyle=plain 一律迁成 full；
  // 旧数字档 default（现状）迁成新的默认 subtle；不认识的档位丢掉回落默认。
  if (input.articlePaneStyle === "plain") {
    out.articlePaneFrame = "full";
  } else if (out.articlePaneFrame === "default") {
    out.articlePaneFrame = "subtle";
  }
  if (
    typeof out.articlePaneFrame === "string" &&
    !ARTICLE_PANE_FRAMES.has(out.articlePaneFrame)
  ) {
    delete out.articlePaneFrame;
  }

  // 字号 / 行高是跨设备同步的数值：本地存的旧值或别的设备写回来的越界值，
  // 读进来先夹进合法区间，免得把正文撑爆 / 挤扁。
  if (typeof out.entryFontSize === "number") {
    out.entryFontSize = clampEntryFontSize(out.entryFontSize);
  }
  if (typeof out.entryLineHeight === "number") {
    out.entryLineHeight = clampEntryLineHeight(out.entryLineHeight);
  }

  // 视频布局（issue #11）：列数必须是 auto 或 2/3/4/5/6（旧临时键 videoCardSize 迁过来后删除）；
  // 视频区宽度档位也必须是认得的集合值。
  sanitizeVideoLayoutBag(out, input.videoCardSize);

  // 正文字体颜色 / 加粗色跨设备同步：只留合法 hex 或空串（空 = 跟随默认），
  // 非法值丢弃回落默认，免得别的设备写回一个乱七八糟的颜色。
  for (const key of ["entryFontColor", "entryBoldFontColor"] as const) {
    if (!(key in out)) continue;
    const normalized = normalizeEntryHexColor(out[key]);
    if (normalized === null) {
      delete out[key];
    } else {
      out[key] = normalized;
    }
  }
  // 字重吸附到允许档位，避免越界/奇怪值。
  if (typeof out.entryFontWeight === "number") {
    out.entryFontWeight = normalizeEntryFontWeight(out.entryFontWeight);
  }

  // 悬浮目录：侧边只认 left/right（认不得的丢掉回落默认）；
  // 垂直位置比例是跨设备同步的数值，越界/非有限值夹进 [0,1]。
  if (typeof out.tocSide === "string" && !TOC_SIDES.has(out.tocSide)) {
    delete out.tocSide;
  }
  if (typeof out.tocOffsetY === "number") {
    out.tocOffsetY = Number.isFinite(out.tocOffsetY)
      ? Math.min(1, Math.max(0, out.tocOffsetY))
      : defaultUISettings.tocOffsetY;
  }

  return out;
}

function normalizePackage(input: unknown): UISettingsPackageShape | null {
  if (!isPlainObject(input)) return null;

  const device = isPlainObject(input.device) ? input.device : {};
  return {
    shared: sanitizeBag(input.shared),
    device: {
      desktop: sanitizeBag(device.desktop),
      mobile: sanitizeBag(device.mobile),
    },
  };
}

function readStoredPackage(): UISettingsPackageShape {
  if (typeof window === "undefined") return emptyPackage();

  try {
    const stored = readLocalValue(STORAGE_SPEC);
    if (!stored) return emptyPackage();

    const parsed: unknown = JSON.parse(stored);
    if (!isPlainObject(parsed)) return emptyPackage();

    // 只认新格式（{ shared, device }）；形状不对就丢掉走默认值，
    // 服务端那份拉回来会覆盖（改名清理后不留扁平格式兼容）。
    const pkg = normalizePackage(parsed) ?? emptyPackage();

    // 顺手把收窄后的形状写回去（下次启动就是干净的新格式）
    persistPackage(pkg);
    return pkg;
  } catch {
    return emptyPackage();
  }
}

function persistPackage(pkg: UISettingsPackageShape): void {
  writeLocalValue(STORAGE_SPEC, JSON.stringify(pkg));
}

function flatFromPackage(
  pkg: UISettingsPackageShape,
  device: SettingsDeviceClass,
): UISettings {
  const merged: Record<string, unknown> = {
    ...defaultUISettings,
    ...pkg.shared,
    ...pkg.device[device],
  };
  // sanitizeBag 已经保证「键认识、类型对」，这里只是把宽类型收回到 UISettings
  return merged as unknown as UISettings;
}

export const defaultUISettings: UISettings = {
  feedColWidth: 256,
  entryColWidth: 336,
  sidebarVisible: true,
  // 内容区白色卡片底：默认开 = 现状；关掉只把背景改透明，阴影保留
  contentPanelBackground: true,
  // 阅读进度条：默认开 = 现状
  readingProgressBar: true,
  // 视图切换器：默认经典（分段胶囊 / 贴底通栏）
  viewSwitcherStyle: "classic",
  // 视图切换放不下：默认换行（自动换行多行，全部可见）
  viewSwitcherOverflow: "wrap",
  // 按视图已读判定：默认空 = 走默认档（滚动类 pointOpen / 点开才标已读；视频播客播完自动）
  readDecisionByView: {},
  pictureLayout: "grid",
  // 多图叠加：默认开（保持一条目一格，多图叠成一摞）；关掉则每条图片单独占一格
  pictureMultiStack: true,
  // 视频视图（issue #11）：默认 auto（原版按宽度自适应），不额外限宽
  videoColumns: "auto",
  // 视频视图布局：默认网格（原版观感），可切「横向列表（每行一个）」。
  videoLayout: "grid",
  // 推荐视图播客/视频卡片头部排布：默认 false = 头像左列 + 顶行在内容列上方（不放在图片右侧）
  recommendMediaInlineHeader: false,
  // 视频 / 播客：默认「播完再标已读」（用户 2026-12-23 要求，置为默认）
  videoMarkReadOnFinish: true,
  podcastMarkReadOnFinish: true,
  hoverRowHeight: "compact",
  articleListRowHeight: "compact",
  articleQuickActionMode: "expand",
  articleMobileFullTitle: true,
  inoreaderSplitterPromptShown: false,
  inoreaderSplitterAutoOff: false,
  articlePaneFrame: "subtle",
  hoverImageSize: "small",
  hoverMultiImage: { rowWheel: true, floatWheel: false, hSwipe: false },
  notificationBodyOnHover: false,
  notificationLayout: "timeline",
  articleLayout: "list",
  articlePushDirection: "right",
  articleCoverList: false,
  experimentalFeaturesEnabled: false,
  experimentalPictureHover: false,
  experimentalArticleRows: false,
  cardImageSize: "small",
  cardPreviewLines: 2,
  // 47-1（用户 2026-10-12）：打开就是「只显示未读」；切到「显示全部」会被记住
  unreadOnly: true,
  entryFontFamily: "",
  entryFontSize: 16,
  entryLineHeight: 1.8,
  entryFontColor: "",
  entryBoldFontColor: "",
  entryFontWeight: 400,
  // ② 按角色样式覆盖表：默认空 = 全部沿用现状，不改外观。
  readingStyle: {},
  mobileSidebarShowViews: false,
  mobileEntryMenuPlacement: "sheet",
  mobileSwipeActionStyle: "flat",
  mobileEntrySwipeMode: "horizontal",
  fetchReadableByView: {
    article: false,
    picture: false,
    notification: false,
    social: false,
    video: false,
    podcast: false,
  },
  // 进视口预载：默认开（用户 2026-10-10 原话「订阅条目出现在视口内时后台批量执行」）
  entryPrefetch: true,
  // 正文视频：内置站点以外的 iframe 默认点一下再加载；用户可追加站点白名单。
  iframeVideoHosts: [],
  iframeUnknownClickToLoad: true,
  expandLongByView: {
    article: false,
    picture: false,
    social: true,
    video: false,
    podcast: false,
  },
  splitterVisibleByView: {
    article: true,
    picture: false,
    notification: false,
    social: false,
    video: false,
    podcast: false,
  },
  // 11-24：默认关 = 平时也画这条线（= 改之前的样子，行为零变化）
  splitterAutoHide: false,
  reduceMotion: false,
  quoteStyle: "card",
  feedIconBadges: true,
  // 角标默认「都显示」：侧栏与条目各视图都渲染；用户可在设置里收窄到仅侧栏 / 仅条目
  feedIconBadgeScope: "both",
  feedIconBadgeHidden: [],
  unreadStyle: "badge",
  unreadBadge: DEFAULT_UNREAD_BADGE,
  componentRadius: COMPONENT_RADIUS_DEFAULT,
  sidebarFeedAppearance: "name_and_site",
  accentColor: "#000000",
  showLineNumbers: false,
  uiScale: 1,
  uiFontFamily: "",
  ttsRate: 1,
  ttsVoiceURI: "",
  ttsEngine: "browser",
  ttsVoiceSource: "ai",
  ttsCloudVoice: "",
  ttsCloudModel: "",
  ttsProviderId: "",
  scrollReadTimingByView: {
    article: "scrollPast",
    picture: "scrollPast",
    notification: "scrollPast",
    social: "scrollPast",
    video: "scrollPast",
    podcast: "scrollPast",
  },
  scrollReadByView: {
    article: "inherit",
    picture: "inherit",
    notification: "inherit",
    social: "inherit",
    video: "inherit",
    podcast: "inherit",
  },
  // 20-3：默认「不实时消失」（离开视图/换订阅回来才摘掉）
  scrollReadDeferRemoval: true,
  // 头部「已读」按钮默认「全部标记已读」（用户 2026-12-23 拍板的默认档）
  markReadAction: "all",
  // 第十五批：通知视图时间线 —— 默认「每小时」+ 折叠 2 行（都是用户拍板的默认档）
  timelineGranularityByView: {
    article: "hour",
    picture: "hour",
    notification: "hour",
    social: "hour",
    video: "hour",
    podcast: "hour",
  },
  // 26-2：通知视图时间线的时间基准 —— 默认「发布时间」（= 现状，升级零变化）
  timelineTimeBasisByView: {
    article: "published",
    picture: "published",
    notification: "published",
    social: "published",
    video: "published",
    podcast: "published",
  },
  // 窄栏自动合一栏（默认开）
  timelineSingleSideByView: {
    article: true,
    picture: true,
    notification: true,
    social: true,
    video: true,
    podcast: true,
  },
  // 正文工具栏：默认七项全可见，顺序 = 现有渲染顺序
  entryToolbar: defaultEntryToolbar(),
  // 悬浮目录（桌面第三栏）：默认贴右、进场收起、居中、不固定
  tocSide: "right",
  tocDefaultExpanded: false,
  tocOffsetY: 0.5,
  tocPinned: false,
  // R18 保护：默认开启（跨设备同步，不进 DEVICE_SCOPED_UI_KEYS）
  r18Protection: true,
  // 整页显示效果：默认关闭（中性参数，不改外观）
  screenEffect: { ...SCREEN_EFFECT_DEFAULT },
};

/**
 * 正文字号 / 行高的允许区间。
 *
 * 字号是「跨设备同步」的偏好：桌面用数字步进器、手机用 ±1，两边都得守住同一区间，
 * 否则一端写进 40px、另一端读出来把正文撑爆。行高同理，保留一位小数。
 */
export const ENTRY_FONT_SIZE_MIN = 12;
export const ENTRY_FONT_SIZE_MAX = 24;
export const ENTRY_LINE_HEIGHT_MIN = 1.2;
export const ENTRY_LINE_HEIGHT_MAX = 2.4;

/** 把正文字号夹进 [12,24] 并取整数 */
export function clampEntryFontSize(size: number): number {
  if (!Number.isFinite(size)) return defaultUISettings.entryFontSize;
  return Math.min(
    ENTRY_FONT_SIZE_MAX,
    Math.max(ENTRY_FONT_SIZE_MIN, Math.round(size)),
  );
}

/** 把行高夹进 [1.2,2.4] 并保留一位小数 */
export function clampEntryLineHeight(height: number): number {
  if (!Number.isFinite(height)) return defaultUISettings.entryLineHeight;
  return (
    Math.round(
      Math.min(
        ENTRY_LINE_HEIGHT_MAX,
        Math.max(ENTRY_LINE_HEIGHT_MIN, height),
      ) * 10,
    ) / 10
  );
}

/**
 * 正文字重的固定允许集合（与设置里各档一一对应）。
 * 默认 400 = 沿用 Tailwind Typography 的正文本体字重，不改变现状。
 */
export const ENTRY_FONT_WEIGHTS = [300, 400, 500, 600, 700] as const;

/** 把任意数值字重吸附到最近的允许档位（越界/非法回落默认 400） */
export function normalizeEntryFontWeight(weight: number): number {
  if (!Number.isFinite(weight)) return defaultUISettings.entryFontWeight;
  let nearest: number = ENTRY_FONT_WEIGHTS[0];
  for (const candidate of ENTRY_FONT_WEIGHTS) {
    if (Math.abs(candidate - weight) < Math.abs(nearest - weight)) {
      nearest = candidate;
    }
  }
  return nearest;
}

const ENTRY_HEX_COLOR_RE = /^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/;

/**
 * 校验并归一正文字体颜色：只接受 `#rgb` / `#rrggbb` / `#rrggbbaa` 形式的 hex，
 * 空串表示「跟随默认」。非法值返回 `null`（由调用方丢弃、回落默认）。
 */
export function normalizeEntryHexColor(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  if (trimmed === "") return "";
  if (!ENTRY_HEX_COLOR_RE.test(trimmed)) return null;
  return trimmed.toLowerCase();
}

let cachedPackage: UISettingsPackageShape = readStoredPackage();
let cachedSettings: UISettings = flatFromPackage(cachedPackage, currentDeviceClass());
const listeners = new Set<() => void>();

function emitChange() {
  for (const listener of listeners) {
    listener();
  }
}

export function getUISettings(): UISettings {
  return cachedSettings;
}

/** 当前整包（shared + 两档设备值）—— 同步模块要把它推给服务端 */
export function readUISettingsPackage(): UISettingsPackageShape {
  return cachedPackage;
}

/**
 * 用服务端那份覆盖本地（**服务端为准**，只在登录后首次拉取时走）。
 *
 * 为什么要整包覆盖而不是逐项合并：服务端那台设备是「另一处的真相」，
 * 逐项合并会让两台设备谁的旧值都不肯退让；这里统一由服务端说话，
 * 本地缓存随后跟着写，下次首屏就是同一套。
 */
export function applyUISettingsPackageFromServer(pkg: unknown): void {
  const next = normalizePackage(pkg);
  if (!next) {
    // 形状不对（或服务端没有）→ 保持本地不动，宁可不动也不要清空
    return;
  }

  cachedPackage = next;
  cachedSettings = flatFromPackage(cachedPackage, currentDeviceClass());
  persistPackage(cachedPackage);
  emitChange();
}

/**
 * 窗口跨过 768px 断点时重算「尺寸类那几项」。
 *
 * 尺寸类是按设备分套的，同一台机器把窗口拉窄（或用响应式调试）就换到了另一档，
 * 不重算的话会看到「手机布局 + 桌面列宽」这种错位。
 */
export function refreshDeviceScopedSettings(): void {
  const device = currentDeviceClass();
  const next = flatFromPackage(cachedPackage, device);

  const changed = DEVICE_SCOPED_UI_KEYS.some((key) => next[key] !== cachedSettings[key]);
  if (!changed) return;

  cachedSettings = next;
  emitChange();
}

export function hasSidebarVisibilitySetting(): boolean {
  return (
    "sidebarVisible" in cachedPackage.shared ||
    "sidebarVisible" in cachedPackage.device.desktop ||
    "sidebarVisible" in cachedPackage.device.mobile
  );
}

export function setUISetting<K extends keyof UISettings>(
  key: K,
  value: UISettings[K],
): void {
  const device = currentDeviceClass();

  if (DEVICE_SCOPED.has(key as string)) {
    cachedPackage = {
      ...cachedPackage,
      device: {
        ...cachedPackage.device,
        [device]: { ...cachedPackage.device[device], [key]: value },
      },
    };
  } else {
    // 28-6：非设备级键只该存 shared。但 device 段可能残留同名旧值 ——
    // 合并规则是 {...shared, ...device[当前设备]}，device 覆盖 shared，
    // 于是前端写进 shared 的值永远被那条残留压掉，表现为「切了没反应」。
    // 这里在写 shared 的同时精确删掉两段里的同名键（不碰真正的设备级键）。
    // 实例：服务端 device.desktop.pictureLayout 残留 'hover'，导致设置页与顶栏
    // 切图片档位一律无效。
    const cleanedDesktop = { ...cachedPackage.device.desktop };
    const cleanedMobile = { ...cachedPackage.device.mobile };
    delete cleanedDesktop[key as string];
    delete cleanedMobile[key as string];
    cachedPackage = {
      ...cachedPackage,
      shared: { ...cachedPackage.shared, [key]: value },
      device: { desktop: cleanedDesktop, mobile: cleanedMobile },
    };
  }

  cachedSettings = flatFromPackage(cachedPackage, device);
  persistPackage(cachedPackage);
  emitChange();
  // 12-7：即时型改动给一句「已保存」（App 订阅事件、带防抖后弹 toast）。
  // 28-8：但「结果肉眼立即可见」的那些不弹 —— 见 SILENT_SAVE_UI_KEYS。
  if (!SILENT_SAVE_UI_KEYS.has(key as string)) notifySettingsSaved();
  // 28-9：记下本机动过这个键 —— 推送时只盖它，别的键以服务端为基线，
  // 免得把另一台设备刚改的别的设置一起盖掉。
  markUiSettingsChanged(key as string);
  // 21 批：本地立即生效之外，防抖后写服务端（跨设备一致）；失败会另弹一句可见的提示
  scheduleSettingsFlush("ui");
}

function subscribe(callback: () => void): () => void {
  listeners.add(callback);
  return () => listeners.delete(callback);
}

function getSnapshot(): UISettings {
  return cachedSettings;
}

export function useUISettings(): UISettings {
  return useSyncExternalStore(subscribe, getSnapshot, () => defaultUISettings);
}

export function useUISettingKey<K extends keyof UISettings>(
  key: K,
): UISettings[K] {
  const settings = useUISettings();
  return settings[key];
}

/**
 * ② 当前生效的按角色样式（已把旧扁平 entry* 键回填到 body / strong）。
 * 未设置的字段不会出现在返回对象里 —— 消费方据此「有则覆盖、无则沿用默认」。
 */
export function getReadingStyle(settings: UISettings = cachedSettings): ReadingStyleSettings {
  return resolveReadingStyle(settings.readingStyle, settings);
}

export function useReadingStyle(): ReadingStyleSettings {
  const settings = useUISettings();
  return resolveReadingStyle(settings.readingStyle, settings);
}

export function useUISettingActions() {
  const setFeedColWidth = useCallback((width: number) => {
    setUISetting("feedColWidth", width);
  }, []);

  const setEntryColWidth = useCallback((width: number) => {
    setUISetting("entryColWidth", width);
  }, []);

  const setSidebarVisible = useCallback((visible: boolean) => {
    setUISetting("sidebarVisible", visible);
  }, []);

  const setCardImageSize = useCallback((size: CardImageSize) => {
    setUISetting("cardImageSize", size);
  }, []);

  const setPictureLayout = useCallback(
    (layout: "grid" | "hover") => {
      setUISetting("pictureLayout", layout);
    },
    [],
  );

  /** 28-7a：悬停大图档的行高尺度（compact = 5179 默认 / comfortable = 5175 那套） */
  const setHoverRowHeight = useCallback((value: "compact" | "comfortable") => {
    setUISetting("hoverRowHeight", value);
  }, []);

  /** 文章「Inoreader列表」的行高尺度（compact = 10px 上下的紧凑行 / comfortable = 13px） */
  const setArticleListRowHeight = useCallback(
    (value: "compact" | "comfortable") => {
      setUISetting("articleListRowHeight", value);
    },
    [],
  );

  const setArticleQuickActionMode = useCallback(
    (value: "expand" | "hover" | "always") => {
      setUISetting("articleQuickActionMode", value);
    },
    [setUISetting],
  );

  const setArticleMobileFullTitle = useCallback(
    (value: boolean) => {
      setUISetting("articleMobileFullTitle", value);
    },
    [setUISetting],
  );

  const setInoreaderSplitterPromptShown = useCallback(
    (value: boolean) => {
      setUISetting("inoreaderSplitterPromptShown", value);
    },
    [setUISetting],
  );

  /**
   * 11-24：首次提示里点「文章也关闭」。
   * 关掉文章视图的分界限，同时记下「这条是提示替用户关的」—— 用户之后切走
   * 「Inoreader列表」布局时由 setArticleLayout 自动恢复（只恢复这一条）。
   */
  const hideArticleSplitterFromPrompt = useCallback(() => {
    setUISetting("splitterVisibleByView", {
      ...getUISettings().splitterVisibleByView,
      article: false,
    });
    setUISetting("inoreaderSplitterAutoOff", true);
  }, []);

  /**
   * 双栏（订阅侧栏 + 内容）分界限自动隐藏。开 = 平时不画、悬浮/拖拽才出现；关 = 平时也画。
   */
  const setSplitterAutoHide = useCallback((value: boolean) => {
    setUISetting("splitterAutoHide", value);
  }, []);

  /** 正文栏外框（subtle 淡边框 / none 卡片档无边框 / full 无边框全宽） */
  const setArticlePaneFrame = useCallback(
    (value: ArticlePaneFrame) => {
      setUISetting("articlePaneFrame", value);
    },
    [setUISetting],
  );

  /** 28-7a：悬停浮块尺寸（small = 上游 400×250 / large = 5175 的 560px） */
  const setHoverImageSize = useCallback((value: "small" | "large") => {
    setUISetting("hoverImageSize", value);
  }, []);

  /**
   * 文章视图第二栏的排布（reader-transition 批新增；实验布局批加自动预设）。
   * 切布局时统一套「推入方向 + 是否覆盖第二栏」预设，保证外观页与顶栏两个入口一致；
   * 套完用户仍可手改这两项（它们各自是独立设置）。
   */
  const setArticleLayout = useCallback((layout: ArticleLayout) => {
    // 先取切换前的快照：自动恢复要看「原来是不是 Inoreader 布局」和「提示有没有替用户关分界限」
    const before = getUISettings();
    setUISetting("articleLayout", layout);
    const preset = articleLayoutPreset(layout);
    setUISetting("articlePushDirection", preset.articlePushDirection);
    setUISetting("articleCoverList", preset.articleCoverList);
    // 11-24（用户第 3 条）：从「Inoreader列表」切回别的布局时，把首次提示替用户关掉的
    // **文章视图**分界限自动打开；其它视图与用户手动关掉的情况一概不动
    //（inoreaderSplitterAutoOff 只在提示里点「文章也关闭」时置 true，手动改过就会清掉）。
    if (
      before.articleLayout === "inoreader" &&
      layout !== "inoreader" &&
      before.inoreaderSplitterAutoOff
    ) {
      setUISetting("splitterVisibleByView", {
        ...getUISettings().splitterVisibleByView,
        article: true,
      });
      setUISetting("inoreaderSplitterAutoOff", false);
    }
  }, []);

  /** 文章视图正文推入方向（right 从右 / bottom 从下） */
  const setArticlePushDirection = useCallback(
    (direction: ArticlePushDirection) => {
      setUISetting("articlePushDirection", direction);
    },
    [],
  );

  /** 文章视图正文栏是否覆盖第二栏条目栏 */
  const setArticleCoverList = useCallback((cover: boolean) => {
    setUISetting("articleCoverList", cover);
  }, []);

  /** 实验性设置总开关（关 = 两项实验布局入口全隐藏） */
  const setExperimentalFeaturesEnabled = useCallback((enabled: boolean) => {
    setUISetting("experimentalFeaturesEnabled", enabled);
  }, []);

  /** 实验布局入口：图片 · 悬停大图 */
  const setExperimentalPictureHover = useCallback((enabled: boolean) => {
    setUISetting("experimentalPictureHover", enabled);
  }, []);

  /** 实验布局入口：文章 · 缩略图列表 */
  const setExperimentalArticleRows = useCallback((enabled: boolean) => {
    setUISetting("experimentalArticleRows", enabled);
  }, []);

  const setCardPreviewLines = useCallback((lines: number) => {
    setUISetting("cardPreviewLines", lines);
  }, []);

  const setEntryFontFamily = useCallback((family: string) => {
    setUISetting("entryFontFamily", family);
  }, []);

  const setEntryFontSize = useCallback((size: number) => {
    setUISetting("entryFontSize", clampEntryFontSize(size));
  }, []);

  const setEntryLineHeight = useCallback((height: number) => {
    setUISetting("entryLineHeight", clampEntryLineHeight(height));
  }, []);

  const setEntryFontColor = useCallback((color: string) => {
    setUISetting("entryFontColor", normalizeEntryHexColor(color) ?? "");
  }, []);

  const setEntryBoldFontColor = useCallback((color: string) => {
    setUISetting("entryBoldFontColor", normalizeEntryHexColor(color) ?? "");
  }, []);

  const setEntryFontWeight = useCallback((weight: number) => {
    setUISetting("entryFontWeight", normalizeEntryFontWeight(weight));
  }, []);

  const setShowLineNumbers = useCallback((enabled: boolean) => {
    setUISetting("showLineNumbers", enabled);
  }, []);

  const setReduceMotion = useCallback((enabled: boolean) => {
    setUISetting("reduceMotion", enabled);
  }, []);

  const setUiScale = useCallback((scale: number) => {
    setUISetting("uiScale", normalizeUiScale(scale));
  }, []);

  const setExpandLongForView = useCallback(
    (view: ContentType, enabled: boolean) => {
      setUISetting("expandLongByView", {
        ...getUISettings().expandLongByView,
        [view]: enabled,
      });
    },
    [],
  );

  const setSidebarFeedAppearance = useCallback(
    (appearance: SidebarFeedAppearance) => {
      setUISetting("sidebarFeedAppearance", appearance);
    },
    [setUISetting],
  );

  const setAccentColor = useCallback(
    (color: string | null) => {
      setUISetting("accentColor", color);
    },
    [setUISetting],
  );

  const setUnreadStyle = useCallback(
    (style: UnreadStyle) => {
      setUISetting("unreadStyle", style);
    },
    [setUISetting],
  );

  /** 13-3：只覆盖传进来的字段（面板里逐项改，不该互相踩） */
  const setUnreadBadge = useCallback((patch: Partial<UnreadBadgeConfig>) => {
    setUISetting("unreadBadge", {
      ...getUISettings().unreadBadge,
      ...patch,
    });
  }, []);

  /** REQ1：整条文章工具栏配置（顺序 + 是否隐藏），拖拽 / 开关后整包写回 */
  const setEntryToolbar = useCallback((config: EntryToolbarItem[]) => {
    setUISetting("entryToolbar", config);
  }, []);

  const setComponentRadius = useCallback((radius: number) => {
    setUISetting("componentRadius", normalizeComponentRadius(radius));
  }, []);

  const setQuoteStyle = useCallback(
    (style: QuoteStyle) => {
      setUISetting("quoteStyle", style);
    },
    [setUISetting],
  );

  const setSplitterVisibleForView = useCallback(
    (view: ContentType, visible: boolean) => {
      const before = getUISettings().splitterVisibleByView;
      setUISetting("splitterVisibleByView", { ...before, [view]: visible });
      // 11-24：用户自己在设置里动过文章视图这条 → 不再算「提示替关」，
      // 免得以后切走 Inoreader 布局时把用户明确关掉的又打开（防误伤）。
      // 只有真的改动了才算「动过」：点回当前已选中的那一档不算（用户没改任何设置，
      // 之后切走布局仍应把提示替关的那条自动恢复）。
      if (
        view === "article" &&
        before?.[view] !== visible &&
        getUISettings().inoreaderSplitterAutoOff
      ) {
        setUISetting("inoreaderSplitterAutoOff", false);
      }
    },
    [],
  );

  const setFetchReadableForView = useCallback(
    (view: ContentType, enabled: boolean) => {
      setUISetting("fetchReadableByView", {
        ...getUISettings().fetchReadableByView,
        [view]: enabled,
      });
    },
    [],
  );

  /** 进视口预载总开关（关掉 = 回到「点开才发起请求」） */
  const setEntryPrefetch = useCallback((enabled: boolean) => {
    setUISetting("entryPrefetch", enabled);
  }, []);

  const setScrollReadForView = useCallback(
    (view: ContentType, value: ScrollReadOverride) => {
      setUISetting("scrollReadByView", {
        ...getUISettings().scrollReadByView,
        [view]: value,
      });
    },
    [],
  );

  const setScrollReadTimingForView = useCallback(
    (view: ContentType, timing: ScrollMarkReadTiming) => {
      setUISetting("scrollReadTimingByView", {
        ...getUISettings().scrollReadTimingByView,
        [view]: timing,
      });
    },
    [],
  );

  /** 第十五批：通知视图时间线的时间粒度（只改分组与节点标注，不重新请求数据） */
  const setTimelineGranularityForView = useCallback(
    (view: ContentType, granularity: TimelineGranularity) => {
      setUISetting("timelineGranularityByView", {
        ...getUISettings().timelineGranularityByView,
        [view]: granularity,
      });
    },
    [],
  );

  /** 26-2：通知视图时间线的时间基准（发布时间 / 抓取时间） */
  const setTimelineTimeBasisForView = useCallback(
    (view: ContentType, basis: TimelineTimeBasis) => {
      setUISetting("timelineTimeBasisByView", {
        ...getUISettings().timelineTimeBasisByView,
        [view]: basis,
      });
    },
    [],
  );

  /** 窄栏自动合一栏（关掉则始终左右交替） */
  const setTimelineSingleSideForView = useCallback(
    (view: ContentType, enabled: boolean) => {
      setUISetting("timelineSingleSideByView", {
        ...getUISettings().timelineSingleSideByView,
        [view]: enabled,
      });
    },
    [],
  );

  const toggleSidebarVisible = useCallback(() => {
    const current = getUISettings().sidebarVisible;
    setUISetting("sidebarVisible", !current);
  }, []);

  const resetToDefaults = useCallback(() => {
    resetUISettingsToDefaults();
  }, []);

  return {
    setFeedColWidth,
    setEntryColWidth,
    setSidebarVisible,
    toggleSidebarVisible,
    setCardImageSize,
    setPictureLayout,
    setHoverRowHeight,
    setArticleListRowHeight,
    setArticleQuickActionMode,
    setArticleMobileFullTitle,
    setInoreaderSplitterPromptShown,
    hideArticleSplitterFromPrompt,
    setSplitterAutoHide,
    setArticlePaneFrame,
    setHoverImageSize,
    setArticleLayout,
    setArticlePushDirection,
    setArticleCoverList,
    setExperimentalFeaturesEnabled,
    setExperimentalPictureHover,
    setExperimentalArticleRows,
    setCardPreviewLines,
    setEntryFontFamily,
    setEntryFontSize,
    setEntryLineHeight,
    setEntryFontColor,
    setEntryBoldFontColor,
    setEntryFontWeight,
    setFetchReadableForView,
    setEntryPrefetch,
    setExpandLongForView,
    setSplitterVisibleForView,
    setReduceMotion,
    setShowLineNumbers,
    setUiScale,
    setQuoteStyle,
    setComponentRadius,
    setUnreadBadge,
    setEntryToolbar,
    setUnreadStyle,
    setAccentColor,
    setSidebarFeedAppearance,
    setScrollReadForView,
    setScrollReadTimingForView,
    setTimelineGranularityForView,
    setTimelineTimeBasisForView,
    setTimelineSingleSideForView,
    resetToDefaults,
  };
}

/** 界面字号（比例）：90%–150% 预设之外可手动输入，范围 50%–200% */
export const UI_SCALE_MIN = 0.5;
export const UI_SCALE_MAX = 2;
export const UI_SCALE_PRESETS = [0.9, 1, 1.1, 1.25, 1.5] as const;

export function normalizeUiScale(scale: number): number {
  if (!Number.isFinite(scale)) return 1;
  const clamped = Math.min(UI_SCALE_MAX, Math.max(UI_SCALE_MIN, scale));
  return Math.round(clamped * 100) / 100;
}

/** 把「界面字号」落到 <html> 的基准字号上（页面全是 rem，一改就整体缩放） */
export function applyUiScaleToDocument(scale: number): void {
  if (typeof document === "undefined") return;
  const safe = normalizeUiScale(scale);
  document.documentElement.style.fontSize = `${16 * safe}px`;
}

/** 界面分体中文字体别名 @font-face 的 <style> 节点 id（单例，便于更新/移除）。 */
const UI_FONT_FACE_STYLE_ID = "krss-ui-font-face";

/**
 * 把「界面字体」落到 <html> 的 `--krss-ui-font-family` 内联变量上（index.css 的 body
 * 字体读取它）；默认值移除变量回到系统字体栈。分体中文别名 @font-face 注入独立 <style>。
 */
export function applyUiFontToDocument(latin: unknown, cjk?: unknown): void {
  if (typeof document === "undefined") return;
  const root = document.documentElement;
  const pair = resolveReadingFontPair(latin, cjk);
  let faceNode = document.getElementById(UI_FONT_FACE_STYLE_ID) as
    | HTMLStyleElement
    | null;

  if (!pair?.fontFamily) {
    root.style.removeProperty("--krss-ui-font-family");
    faceNode?.remove();
    return;
  }

  if (pair.fontFaceCss) {
    if (!faceNode) {
      faceNode = document.createElement("style");
      faceNode.id = UI_FONT_FACE_STYLE_ID;
      document.head.appendChild(faceNode);
    }
    if (faceNode.textContent !== pair.fontFaceCss) {
      faceNode.textContent = pair.fontFaceCss;
    }
  } else {
    faceNode?.remove();
  }
  root.style.setProperty("--krss-ui-font-family", pair.fontFamily);
}

/** 把「引文样式」落到 <html data-quote-style> 上，供 CSS 统一处理（正文与时间线卡片共用） */
/**
 * 把用户自选的主题色写到 `<html>` 的内联样式上；`null` = 清掉，回到当前主题自带的强调色。
 *
 * 顺带按亮度算一个 `--accent-foreground`：主题自带的强调色都配好了前景色（多为白），
 * 用户随手选个浅色（黄 / 淡青）时白字会糊在底上，这里按相对亮度在近黑 / 近白之间挑一个。
 */
const ACCENT_FOREGROUND_LIGHT = "rgb(255 255 255)";
const ACCENT_FOREGROUND_DARK = "rgb(17 17 17)";

export function accentForegroundFor(color: string): string {
  const hex = color.trim().replace(/^#/, "");
  const full =
    hex.length === 3
      ? hex
          .split("")
          .map((c) => c + c)
          .join("")
      : hex;
  if (!/^[0-9a-fA-F]{6}$/.test(full)) return ACCENT_FOREGROUND_LIGHT;
  const channel = (i: number) => parseInt(full.slice(i, i + 2), 16) / 255;
  const r = channel(0);
  const g = channel(2);
  const b = channel(4);
  const lin = (c: number) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
  const luminance = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
  return luminance > 0.5 ? ACCENT_FOREGROUND_DARK : ACCENT_FOREGROUND_LIGHT;
}

export function applyAccentColorToDocument(color: string | null): void {
  if (typeof document === "undefined") return;
  const root = document.documentElement;
  if (!color) {
    root.style.removeProperty("--accent");
    root.style.removeProperty("--accent-foreground");
    return;
  }
  root.style.setProperty("--accent", color);
  root.style.setProperty("--accent-foreground", accentForegroundFor(color));
}

export function applyQuoteStyleToDocument(style: QuoteStyle): void {
  if (typeof document === "undefined") return;
  document.documentElement.setAttribute("data-quote-style", style);
}

/**
 * 形状 · 圆角基准：把数值 0–24px 落到 `<html>`：
 *   1) `--radius = {v}px`（HeroUI 原生 Button 用 `calc(var(--radius) * 3)`；表单 `--field-radius`
 *      由 HeroUI :root 的 `calc(var(--radius) * 1.5)` 计算 —— 不写内联，保留原生比例）；
 *   2) `--ui-icon-radius = {v}px`（订阅图标跟随基准）+ `data-icon-radius`，让 index.css 的
 *      FeedAvatar / feed-icon 收口生效（默认 8px）；
 *   3) `data-component-radius` 供 index.css 把所有 v 的大容器派生圆角统一封顶 32px；
 *   4) 清掉旧版可能残留的 `--field-radius` 内联与 `data-field-radius`，避免盖住原生 1.5×。
 */
export function applyComponentRadiusToDocument(radius: number): void {
  if (typeof document === "undefined") return;
  const root = document.documentElement;
  const value = normalizeComponentRadius(radius);
  root.style.setProperty("--radius", `${value}px`);
  root.style.setProperty("--ui-icon-radius", `${value}px`);
  // 表单圆角交给 HeroUI 原生 `--field-radius: calc(var(--radius) * 1.5)`，不写死内联。
  root.style.removeProperty("--field-radius");
  root.removeAttribute("data-field-radius");
  root.setAttribute("data-component-radius", String(value));
  root.setAttribute("data-icon-radius", String(value));
}

/** 把「减少动态效果」开关落到 <html data-reduce-motion> 上，供 CSS 统一处理 */
export function applyReduceMotionToDocument(enabled: boolean): void {
  if (typeof document === "undefined") return;
  document.documentElement.setAttribute(
    "data-reduce-motion",
    enabled ? "true" : "false",
  );
}

// ---------- 21 批：整包读取 / 恢复默认 / 注册同步组 ----------

/**
 * 恢复默认：**一次写完**（旧实现在 25 个键上循环调 setUISetting，
 * 等于弹 25 次「已保存」、发 25 次同步请求）。两档设备值一起回到默认，
 * 免得「在手机上恢复了默认、回桌面发现列宽还是老值」。
 */
export function resetUISettingsToDefaults(): void {
  const shared: Record<string, unknown> = {};
  const desktop: Record<string, unknown> = {};
  const mobile: Record<string, unknown> = {};
  const defaults = defaultUISettings as unknown as Record<string, unknown>;

  for (const [key, value] of Object.entries(defaults)) {
    if (DEVICE_SCOPED.has(key)) {
      desktop[key] = value;
      mobile[key] = value;
    } else {
      shared[key] = value;
    }
  }

  cachedPackage = { shared, device: { desktop, mobile } };
  cachedSettings = flatFromPackage(cachedPackage, currentDeviceClass());
  persistPackage(cachedPackage);
  emitChange();
  // 28-9：整包替换，shared 里每个键都算「动过」，否则下一批推送会把默认值当没改过而不上报
  markManyUiSettingsChanged(Object.keys(shared));
  notifySettingsSaved();
  scheduleSettingsFlush("ui");
}

/**
 * 注册「界面设置」这个同步组：整包推给服务端 / 服务端整包覆盖本地。
 * 与 useTheme / useCategoryState / lib/ui-lang 各自注册的那组一起，构成四组设置。
 */
registerSettingsGroup({
  key: "ui",
  read: () => cachedPackage,
  apply: (pkg) => applyUISettingsPackageFromServer(pkg),
});
