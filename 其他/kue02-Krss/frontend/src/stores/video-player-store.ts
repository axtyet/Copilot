import { create } from "zustand";
import { updateEntryReadStatus } from "@/api";
import {
  patchEntriesReadStatus,
} from "@/hooks/useEntries";
import { getUISettings } from "@/hooks/useUISettings";
import { resolveReadDecision } from "@/lib/read-decision";
import { queryClient } from "@/lib/queryClient";
import {
  deferUnreadRemovals,
  patchDeferredEntry,
} from "@/components/entry-list/deferred-removal";
import { markReadCompleteOnce } from "@/hooks/useEntryFeedback";
import { buildPath, parseRoute } from "@/lib/router";
import type { Entry, Feed, ListViewType } from "@/types/api";

/**
 * 视频跨视图常驻小窗播放器状态（参照播客全局迷你条的范式）。
 *
 * 与播客不同：视频画面必须有可见的 `<video>` 节点。本 store 只持有会话描述与播放状态，
 * 真正的媒体元素由两处宿主分别持有：
 * - 详情页内：Video.js / 原生播放器（在 VideoDetail 子树内，离开即卸载）；
 * - 悬浮小窗：`MiniVideoPlayer` 自己持有的一个独立 `<video>`，在详情卸载后接管播放。
 *
 * 触发口径（硬约束）：
 * - 只有用户在详情播放器里**手动点播**（点播放键 / Enter / Space）才会被 `manual` 标记；
 * - 详情 / 正文播放器已取消鼠标悬停自动预览（悬停预览只留在列表卡片缩略图），
 *   不存在「预览自动起播被当成手动」的路径；未经手动点播的播放（如自动续播）不升起小窗；
 * - 手动暂停后再切走，默认不升起「无播放的小窗」。
 *
 * 源支持矩阵：
 * - `direct`            直链 MP4/WebM（代理地址可重载）→ 小窗续播；
 * - `bili-progressive`  B 站渐进式 MP4（代理地址可重载）→ 小窗续播；
 * - `bili-dash`        B 站 DASH（MPD 文本随会话带到小窗，由小窗重建 blob URL）→ 小窗续播；
 * - `iframe`            B 站 external/mobile、YouTube 等 iframe → 不支持小窗。
 */

/** 可在小窗内重载续播的源类型（媒体地址 / MPD 在详情卸载后仍然有效）。 */
export const MINI_SUPPORTED_KINDS = new Set<VideoSourceKind>([
  "direct",
  "bili-progressive",
  "bili-dash",
]);

/** 视频来源分类。 */
export type VideoSourceKind =
  | "direct"
  | "bili-progressive"
  | "bili-dash"
  | "iframe";

export interface VideoSession {
  entryId: string;
  feedId: string;
  title: string;
  feedTitle: string;
  /** 订阅源图标路径（相对 /icons/）；小窗控制条展示来源图标用 */
  feedIconPath?: string;
  poster?: string;
  kind: VideoSourceKind;
  /** 已过代理、可在小窗 `<video>` 上重载的媒体地址；dash / iframe 为空 */
  src?: string;
  /** DASH 原始 MPD 文本（BaseURL 为站内相对路径）；仅 bili-dash 携带，小窗据此重建 blob URL */
  mpd?: string;
  /** 代理请求 Referer（B 站 CDN 需要） */
  referer?: string;
  /** 起播/续播位置（秒） */
  resumeAt: number;
  /** 小窗点回时的导航地址；缺省由当前路由拼出该条目详情页兜底 */
  returnHref?: string;
}

interface VideoPlayerState {
  /** 当前会话；null = 没有在播的视频 */
  session: VideoSession | null;
  /** 小窗是否已升起（详情已离开、由小窗接管） */
  floating: boolean;
  /** 是否由用户手动点播（点播放键 / 键盘激活） */
  manual: boolean;
  playing: boolean;
  buffering: boolean;
  /** 详情播放器当前静音态（小窗接管时继承，避免有声视频突然静音或反之） */
  muted: boolean;
  /** 详情播放器当前音量（0~1，小窗接管时继承） */
  volume: number;
  currentTime: number;
  duration: number;
  /** 详情页当前是否正打开着这条会话 */
  detailOpen: boolean;
  /** 已读判定所属视图（video / recommended），播完标已读时按它解析 */
  readDecisionView: ListViewType;

  /** 详情挂载 / 换条目时注册会话；返回小窗交回给详情的续播位置（秒），无则 0 */
  attachDetail: (session: VideoSession, view: ListViewType) => number;
  /** 详情卸载：按触发口径决定是升起小窗还是清空会话 */
  detachDetail: () => void;
  /** 非视频视图内嵌播放器（列表卡片 / 正文 / 社交 / 推荐 / 通知 / 收藏）挂载时注册会话；返回续播位置 */
  attachEmbed: (
    session: VideoSession,
    view: ListViewType,
    detailHost?: boolean,
  ) => number;
  /**
   * 用户显式点播接管（点播放键 / 键盘激活的真实手势）：已有异条目活跃 / 浮起会话时，
   * 先关闭旧小窗会话再登记新条目并标记手动点播；同条目命中浮起小窗时让位交回内嵌播放。
   * 与挂载期的 `attachEmbed` 不同：只有真实用户手势才会走到这里，允许顶替旧会话，避免双声。
   */
  takeoverByUser: (session: VideoSession, view: ListViewType) => number;
  /** 内嵌播放器卸载 / 条目被切走：按触发口径决定升起小窗还是清空会话；entryId 不匹配时不动全局会话 */
  detachEmbed: (entryId: string) => void;
  /** 内嵌播放器滚出可视范围：符合口径则升起小窗接管；不满足口径保持会话不动；entryId 不匹配时不动 */
  floatEmbed: (entryId: string) => void;
  /** 小窗点回时宿主页面仍在（正文内嵌未卸载）：直接把小窗让位回宿主，容器由宿主槽位接回 */
  handBackToHost: (entryId: string) => void;
  /** 标记本次为用户手动点播（仅显式点击播放 / 键盘激活时调用）；entryId 不匹配当前会话则忽略 */
  markManual: (entryId?: string) => void;
  reportPlay: (entryId?: string) => void;
  reportPause: (entryId?: string) => void;
  reportBuffering: (buffering: boolean, entryId?: string) => void;
  reportVolume: (muted: boolean, volume: number, entryId?: string) => void;
  reportTimeUpdate: (currentTime: number, duration: number, entryId?: string) => void;
  reportEnded: (entryId?: string) => void;
  /** 补充可重载的媒体地址（播放器解析出 currentSrc 后回填）；entryId 不匹配则忽略 */
  setSource: (src: string, entryId?: string) => void;
  /** 回填 DASH 原始 MPD 文本（B 站 DASH 加载成功后调用）；entryId 不匹配则忽略 */
  setDash: (mpd: string, entryId?: string) => void;
  /** 回填源类型（如 B 站加载后判定渐进式 / DASH）；entryId 不匹配则忽略 */
  reportKind: (kind: VideoSourceKind, entryId?: string) => void;
  /** 冷启 feeds 晚到 / 订阅信息变化后补写会话的订阅标题与图标；entryId 不匹配则忽略 */
  setFeedMeta: (
    feedTitle: string,
    feedIconPath: string | undefined,
    entryId?: string,
  ) => void;
  close: () => void;
  /** 详情挂载时查询：某条目是否正由小窗接管（是则返回续播位置，否则 null） */
  resumeFor: (entryId: string) => number | null;
}

/** 收藏等合成条目（id 带 `favorite:` 前缀）没有真实后端条目，已读上报会 404，跳过。 */
function isSyntheticEntryId(entryId: string): boolean {
  return entryId.startsWith("favorite:");
}

/** 纯函数：该源类型是否支持小窗续播。 */
export function isMiniSupportedKind(kind: VideoSourceKind): boolean {
  return MINI_SUPPORTED_KINDS.has(kind);
}

/** 纯函数：详情离开时是否应升起小窗（手动点播 + 正在播放 + 源类型支持）。 */
export function shouldFloatOnDetach(params: {
  manual: boolean;
  playing: boolean;
  kind: VideoSourceKind;
}): boolean {
  return (
    params.manual && params.playing && isMiniSupportedKind(params.kind)
  );
}

/**
 * 按当前路由拼出该条目详情页的返回地址（保留当前选择范围 / 内容类型 / 未读档位）。
 * 小窗点回时优先用会话携带的 returnHref；缺失时用这里兜底。
 */
function currentRouteReturnHref(entryId: string): string | undefined {
  try {
    // 未读档位兜底要与真实路由一致：用户在「显示全部」档时，点回小窗不能再被翻回未读。
    const route = parseRoute(
      window.location.pathname,
      window.location.search,
      getUISettings().unreadOnly,
    );
    return buildPath(
      route.selection,
      entryId,
      route.unreadOnly,
      route.contentType,
    );
  } catch {
    return undefined;
  }
}

/** 播完自动标已读（按视频视图「已读判定」的 onFinish 档）。 */
function markFinishedVideoRead(entryId: string, view: ListViewType): void {
  if (!entryId) return;
  // 合成宿主（收藏等）没有真实后端条目：已读上报会 404，整条跳过。
  if (isSyntheticEntryId(entryId)) return;
  if (resolveReadDecision(getUISettings(), view) !== "onFinish") return;
  queryClient.setQueryData<Entry>(["entry", entryId], (old) =>
    old && !old.read ? { ...old, read: true } : old,
  );
  patchEntriesReadStatus(queryClient, new Set([entryId]), true);
  deferUnreadRemovals(queryClient, new Set([entryId]));
  patchDeferredEntry(entryId, { read: true });
  // issue #19：播完标已读走的是直连接口，绕过了 useMarkAsRead；未读数与推荐计数缓存要一并失效。
  void queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
  void queryClient.invalidateQueries({ queryKey: ["entries", "count"] });
  void updateEntryReadStatus(entryId, true).catch(() => {
    // 标已读失败不打断播放，下次刷新以服务端为准
  });
}

/**
 * 与全局视频舞台（常驻播放器实例）的桥：详情 ↔ 小窗复用同一个 `<video>` 时，
 * 合并会话要能知道「同一个实例还在播」，关闭小窗要能把共享实例真正暂停。
 * 舞台模块加载时注册；单测 / 无舞台场景下为空，退回原有行为。
 */
export interface LivePlayerHooks {
  isPlaying: (entryId: string) => boolean;
  pause: (entryId: string) => void;
}

let livePlayerHooks: LivePlayerHooks | null = null;

export function registerLivePlayerHooks(hooks: LivePlayerHooks | null): void {
  livePlayerHooks = hooks;
}

function pauseLiveSession(get: () => VideoPlayerState): void {
  const entryId = get().session?.entryId;
  if (entryId) livePlayerHooks?.pause(entryId);
}

function clearSession(set: (partial: Partial<VideoPlayerState>) => void): void {
  set({
    session: null,
    floating: false,
    manual: false,
    playing: false,
    buffering: false,
    muted: false,
    volume: 1,
    currentTime: 0,
    duration: 0,
    detailOpen: false,
  });
}

/**
 * 延迟回收句柄：React StrictMode 双挂载会按「挂载 effect → cleanup → 再挂载 effect」
 * 同步跑一轮。cleanup 里的 detachEmbed 若同步 clearSession，会把刚挂起宿主保留的
 * session / manual 清掉，再挂载重挂时新会话丢失 manual（离开详情不再浮起小窗）。
 * 这里把「不满足浮起口径」的清理挂到定时器：同条目重挂 / 接管会取消本次清理；
 * 真正卸载后定时器到点回收。
 */
let pendingClearTimer: ReturnType<typeof setTimeout> | null = null;

function cancelPendingVideoClear(): void {
  if (pendingClearTimer !== null) {
    clearTimeout(pendingClearTimer);
    pendingClearTimer = null;
  }
}

/**
 * 挂载登记会话：同一条目重新挂载时小窗交回宿主（合并续播）；另一条视频则替换旧会话。
 * `open` 标记宿主是否为「详情面板」（VideoDetail）；内嵌宿主为 false。
 */
function attachSession(
  get: () => VideoPlayerState,
  set: (partial: Partial<VideoPlayerState>) => void,
  session: VideoSession,
  view: ListViewType,
  open: boolean,
  captureReturn: boolean,
): number {
  // 重挂 / 接管会回收之前挂起的瞬态清理（StrictMode cleanup→重挂）。
  cancelPendingVideoClear();
  const existing = get().session;
  if (existing && existing.entryId === session.entryId) {
    const resumeAt = Math.max(0, get().currentTime || session.resumeAt);
    set({
      session: {
        ...existing,
        ...session,
        src: session.src ?? existing.src,
        // 同条目合并时，新会话没带 returnHref 不能抹掉已有值（undefined 覆盖）。
        returnHref: session.returnHref ?? existing.returnHref,
        resumeAt,
      },
      detailOpen: open,
      floating: false,
      readDecisionView: view,
      // 回到宿主后小窗让位。若切换方是无缝舞台（同一个 `<video>` 实例仍在播，
      // 真实暂停态由播放态舞台探针给出），保留 playing；否则按旧口径
      // 重置为 false：若自动续播被浏览器策略拦截，旧的 true 会残留成「正在播放」，
      // 再切走可能误升起无播小窗。
      playing: livePlayerHooks?.isPlaying(session.entryId)
        ? get().playing
        : false,
      // 合并 / 暂停态不重置 manual：手动点播标记属于会话本身，瞬态 detach 后
      // 重挂不能把它丢掉，否则离开详情不再浮起小窗。
    });
    return resumeAt;
  }

  const returnHref =
    session.returnHref ??
    (captureReturn ? currentRouteReturnHref(session.entryId) : undefined);
  // 替换异条目会话前先暂停旧共享播放器，避免旧视频在后台继续出声。
  pauseLiveSession(get);
  clearSession(set);
  set({
    session: { ...session, returnHref },
    detailOpen: open,
    readDecisionView: view,
    currentTime: session.resumeAt,
  });
  return 0;
}

/** 事件来源 entryId 是否就是当前会话；entryId 缺省（详情路径不传）视为通过。 */
function isSessionOwner(
  get: () => VideoPlayerState,
  entryId?: string,
): boolean {
  const session = get().session;
  if (!entryId) return true;
  if (!session) return false;
  return session.entryId === entryId;
}

/** 卸载 / 切走：符合口径升起小窗接管，否则清空会话。entryId 给定且不匹配时不动全局会话。 */
function resolveDetach(
  get: () => VideoPlayerState,
  set: (partial: Partial<VideoPlayerState>) => void,
  entryId?: string,
): void {
  const state = get();
  if (!state.session) return;
  if (entryId && state.session.entryId !== entryId) return;
  const shouldFloat = shouldFloatOnDetach({
    manual: state.manual,
    playing: state.playing,
    kind: state.session.kind,
  });
  if (shouldFloat) {
    // 升起小窗：保留会话与当前位置，宿主关闭由小窗接管。
    cancelPendingVideoClear();
    set({
      detailOpen: false,
      floating: true,
      session: {
        ...state.session,
        resumeAt: state.currentTime,
      },
    });
    return;
  }
  // 未手动点播 / 已暂停 / 不支持小窗：不升起。延迟回收，覆盖 StrictMode 双挂载
  // cleanup→重挂 的瞬态 detach：同条目重挂 / 接管会取消本次清理；真正卸载后到点回收。
  const detachedEntryId = state.session.entryId;
  cancelPendingVideoClear();
  pendingClearTimer = setTimeout(() => {
    pendingClearTimer = null;
    const current = get();
    // 回收前再校验：期间已被新会话 / 新条目替换则不动。
    if (current.session && current.session.entryId === detachedEntryId) {
      pauseLiveSession(get);
      clearSession(set);
    }
  }, 0);
}

export const useVideoPlayerStore = create<VideoPlayerState>((set, get) => ({
  session: null,
  floating: false,
  manual: false,
  playing: false,
  buffering: false,
  muted: false,
  volume: 1,
  currentTime: 0,
  duration: 0,
  detailOpen: false,
  readDecisionView: "video",

  attachDetail: (session, view) =>
    attachSession(get, set, session, view, true, false),

  detachDetail: () => resolveDetach(get, set),

  attachEmbed: (session, view, detailHost = false) => {
    const state = get();
    const existing = state.session;
    if (existing && existing.entryId !== session.entryId) {
      // 另一条条目正处于活跃态（已手动点播 / 在播 / 浮起 / 详情打开）：不合并、不顶掉，
      // 本条只做本地展示；空闲会话（未手动点播、未在播、未浮起、详情已关）允许新条目替换。
      const active =
        state.manual || state.playing || state.floating || state.detailOpen;
      if (active) return 0;
    }
    return attachSession(get, set, session, view, detailHost, true);
  },

  takeoverByUser: (session, view) => {
    cancelPendingVideoClear();
    const existing = get().session;
    if (existing && existing.entryId === session.entryId) {
      // 同条目：浮起小窗让位交回内嵌宿主；本次是手动播放的延续，保留手动标记。
      const resumeAt = Math.max(0, get().currentTime || session.resumeAt);
      set({
        session: {
          ...existing,
          ...session,
          src: session.src ?? existing.src,
          // 同条目合并时，新会话没带 returnHref 不能抹掉已有值（undefined 覆盖）。
          returnHref: session.returnHref ?? existing.returnHref,
          resumeAt,
        },
        detailOpen: false,
        floating: false,
        manual: true,
        playing: false,
        readDecisionView: view,
      });
      return resumeAt;
    }
    // 异条目显式点播：先暂停并关闭旧会话（小窗随之关闭），再登记新条目并标记手动点播。
    pauseLiveSession(get);
    clearSession(set);
    const returnHref =
      session.returnHref ?? currentRouteReturnHref(session.entryId);
    set({
      session: { ...session, returnHref },
      detailOpen: false,
      manual: true,
      readDecisionView: view,
      currentTime: session.resumeAt,
    });
    return 0;
  },

  detachEmbed: (entryId) => resolveDetach(get, set, entryId),

  floatEmbed: (entryId) => {
    const state = get();
    if (!state.session) return;
    if (entryId && state.session.entryId !== entryId) return;
    const shouldFloat = shouldFloatOnDetach({
      manual: state.manual,
      playing: state.playing,
      kind: state.session.kind,
    });
    // 不满足口径（未手动点播 / 已暂停 / 不支持小窗）：保持会话，不打断当前内嵌播放。
    if (!shouldFloat) return;
    set({
      detailOpen: false,
      floating: true,
      session: {
        ...state.session,
        resumeAt: state.currentTime,
      },
    });
  },

  handBackToHost: (entryId) => {
    const state = get();
    if (!state.session || state.session.entryId !== entryId) return;
    if (!state.floating) return;
    set({ floating: false });
  },

  markManual: (entryId) => {
    if (!isSessionOwner(get, entryId)) return;
    // 命中归属的事件：取消挂起的瞬态回收定时器，避免 detach 后残留事件被定时器清掉会话。
    cancelPendingVideoClear();
    set({ manual: true });
  },

  reportPlay: (entryId) => {
    if (!isSessionOwner(get, entryId)) return;
    cancelPendingVideoClear();
    set({ playing: true, buffering: false });
  },

  reportPause: (entryId) => {
    if (!isSessionOwner(get, entryId)) return;
    const state = get();
    // 暂停后会话回到空闲：未浮起、也不在详情打开态时清掉手动标记，避免 stale manual
    // 让 `attachEmbed` 把新条目误判为「活跃占用」而拒绝登记。
    const patch: Partial<VideoPlayerState> = { playing: false };
    if (!state.floating && !state.detailOpen) patch.manual = false;
    set(patch);
  },

  reportBuffering: (buffering, entryId) => {
    if (!isSessionOwner(get, entryId)) return;
    set({ buffering });
  },

  reportVolume: (muted, volume, entryId) => {
    if (!isSessionOwner(get, entryId)) return;
    set({
      muted,
      volume: Number.isFinite(volume) ? Math.min(1, Math.max(0, volume)) : 1,
    });
  },

  reportTimeUpdate: (currentTime, duration, entryId) => {
    if (!isSessionOwner(get, entryId)) return;
    const patch: Partial<VideoPlayerState> = { currentTime };
    if (Number.isFinite(duration) && duration > 0) patch.duration = duration;
    set(patch);
  },

  reportEnded: (entryId) => {
    if (!isSessionOwner(get, entryId)) return;
    const state = get();
    const endedEntryId = state.session?.entryId;
    if (endedEntryId) {
      markFinishedVideoRead(endedEntryId, state.readDecisionView);
      // 合成宿主（收藏等）无真实后端条目，跳过读完上报避免 404。
      if (!isSyntheticEntryId(endedEntryId)) markReadCompleteOnce(endedEntryId);
    }
    // 小窗内播完：关闭小窗并清理会话（播完也统一走暂停，确保共享播放器彻底停住）。
    if (state.floating) {
      pauseLiveSession(get);
      clearSession(set);
      return;
    }
    // 详情内播完：保留会话（供重播后再次跟随），仅标记为不在播；
    // 不重播直接离开时，detachDetail 因 playing=false 会清空会话。
    // 非详情态播完同样清掉手动标记，避免 stale manual 挡住后续新条目登记。
    const endedPatch: Partial<VideoPlayerState> = {
      playing: false,
      buffering: false,
    };
    if (!state.detailOpen) endedPatch.manual = false;
    set(endedPatch);
  },

  setSource: (src, entryId) => {
    const session = get().session;
    if (!session || !src) return;
    if (!isSessionOwner(get, entryId)) return;
    set({ session: { ...session, src } });
  },

  setDash: (mpd, entryId) => {
    const session = get().session;
    if (!session || !mpd) return;
    if (!isSessionOwner(get, entryId)) return;
    set({ session: { ...session, mpd } });
  },

  reportKind: (kind, entryId) => {
    const session = get().session;
    if (!session || session.kind === kind) return;
    if (!isSessionOwner(get, entryId)) return;
    set({ session: { ...session, kind } });
  },

  setFeedMeta: (feedTitle, feedIconPath, entryId) => {
    const session = get().session;
    if (!session) return;
    if (!isSessionOwner(get, entryId)) return;
    const nextTitle = feedTitle.trim();
    if (
      session.feedTitle === nextTitle &&
      session.feedIconPath === feedIconPath
    ) {
      return;
    }
    set({
      session: { ...session, feedTitle: nextTitle, feedIconPath },
    });
  },

  close: () => {
    cancelPendingVideoClear();
    pauseLiveSession(get);
    clearSession(set);
  },

  resumeFor: (entryId) => {
    const state = get();
    if (!state.session || state.session.entryId !== entryId) return null;
    if (!state.floating) return null;
    return Math.max(0, state.currentTime || state.session.resumeAt);
  },
}));

export function buildVideoSession(params: { entry: Entry;
  feed?: Feed | null;
  kind: VideoSourceKind;
  src?: string;
  referer?: string;
  poster?: string;
  resumeAt?: number;
  returnHref?: string;
}): VideoSession {
  const { entry, feed, kind, src, referer, poster, resumeAt, returnHref } = params;
  return {
    entryId: entry.id,
    feedId: entry.feedId,
    title: entry.title?.trim() || feed?.title || "",
    feedTitle: feed?.title?.trim() || "",
    feedIconPath: feed?.iconPath,
    poster,
    kind,
    src,
    referer,
    resumeAt: Math.max(0, resumeAt ?? 0),
    returnHref,
  };
}
