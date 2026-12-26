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
  /** 标记本次为用户手动点播（仅显式点击播放 / 键盘激活时调用） */
  markManual: () => void;
  reportPlay: () => void;
  reportPause: () => void;
  reportBuffering: (buffering: boolean) => void;
  reportVolume: (muted: boolean, volume: number) => void;
  reportTimeUpdate: (currentTime: number, duration: number) => void;
  reportEnded: () => void;
  /** 补充可重载的媒体地址（播放器解析出 currentSrc 后回填） */
  setSource: (src: string) => void;
  /** 回填 DASH 原始 MPD 文本（B 站 DASH 加载成功后调用） */
  setDash: (mpd: string) => void;
  /** 回填源类型（如 B 站加载后判定渐进式 / DASH） */
  reportKind: (kind: VideoSourceKind) => void;
  close: () => void;
  /** 详情挂载时查询：某条目是否正由小窗接管（是则返回续播位置，否则 null） */
  resumeFor: (entryId: string) => number | null;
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

/** 播完自动标已读（按视频视图「已读判定」的 onFinish 档）。 */
function markFinishedVideoRead(entryId: string, view: ListViewType): void {
  if (!entryId) return;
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

  attachDetail: (session, view) => {
    const existing = get().session;
    // 同一条目重新挂载：小窗交回详情（合并），从当前位置继续。
    if (existing && existing.entryId === session.entryId) {
      const resumeAt = Math.max(0, get().currentTime || session.resumeAt);
      set({
        session: {
          ...existing,
          ...session,
          src: session.src ?? existing.src,
          resumeAt,
        },
        detailOpen: true,
        floating: false,
        readDecisionView: view,
        // 回到详情后小窗让位；是否在播由详情播放器真实 onPlay 再上报。
        // 合并瞬间不沿用旧的 playing：若自动续播被浏览器策略拦截，旧的 true 会
        // 残留成「正在播放」，再切走可能误升起无播小窗。
        playing: false,
      });
      return resumeAt;
    }

    // 另一条视频：旧会话停止切换，登记新会话（详情内尚未确认在播）。
    clearSession(set);
    set({
      session,
      detailOpen: true,
      readDecisionView: view,
      currentTime: session.resumeAt,
    });
    return 0;
  },

  detachDetail: () => {
    const state = get();
    if (!state.session) return;
    const shouldFloat = shouldFloatOnDetach({
      manual: state.manual,
      playing: state.playing,
      kind: state.session.kind,
    });
    if (shouldFloat) {
      // 升起小窗：保留会话与当前位置，详情关闭由小窗接管。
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
    // 未手动点播 / 已暂停 / 不支持小窗：不升起，清空会话。
    clearSession(set);
  },

  markManual: () => {
    set({ manual: true });
  },

  reportPlay: () => {
    set({ playing: true, buffering: false });
  },

  reportPause: () => {
    set({ playing: false });
  },

  reportBuffering: (buffering) => {
    set({ buffering });
  },

  reportVolume: (muted, volume) => {
    set({
      muted,
      volume: Number.isFinite(volume) ? Math.min(1, Math.max(0, volume)) : 1,
    });
  },

  reportTimeUpdate: (currentTime, duration) => {
    const patch: Partial<VideoPlayerState> = { currentTime };
    if (Number.isFinite(duration) && duration > 0) patch.duration = duration;
    set(patch);
  },

  reportEnded: () => {
    const state = get();
    const entryId = state.session?.entryId;
    if (entryId) markFinishedVideoRead(entryId, state.readDecisionView);
    if (entryId) markReadCompleteOnce(entryId);
    // 小窗内播完：关闭小窗并清理会话。
    if (state.floating) {
      clearSession(set);
      return;
    }
    // 详情内播完：保留会话（供重播后再次跟随），仅标记为不在播；
    // 不重播直接离开时，detachDetail 因 playing=false 会清空会话。
    set({ playing: false, buffering: false });
  },

  setSource: (src) => {
    const session = get().session;
    if (!session || !src) return;
    set({ session: { ...session, src } });
  },

  setDash: (mpd) => {
    const session = get().session;
    if (!session || !mpd) return;
    set({ session: { ...session, mpd } });
  },

  reportKind: (kind) => {
    const session = get().session;
    if (!session || session.kind === kind) return;
    set({ session: { ...session, kind } });
  },

  close: () => {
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
}): VideoSession {
  const { entry, feed, kind, src, referer, poster, resumeAt } = params;
  return {
    entryId: entry.id,
    feedId: entry.feedId,
    title: entry.title?.trim() || feed?.title || "",
    feedTitle: feed?.title?.trim() || "",
    poster,
    kind,
    src,
    referer,
    resumeAt: Math.max(0, resumeAt ?? 0),
  };
}
