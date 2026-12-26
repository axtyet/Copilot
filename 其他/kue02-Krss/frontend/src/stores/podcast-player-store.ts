import { create } from "zustand";
import {
  getPodcastProgress,
  savePodcastProgress,
  updateEntryReadStatus,
} from "@/api";
import { markReadCompleteOnce } from "@/hooks/useEntryFeedback";
import { queryClient } from "@/lib/queryClient";
import { getProxiedAudioUrl, getProxiedImageUrl } from "@/lib/image-proxy";
import { apiUrl } from "@/lib/server-url";
import { patchEntriesReadStatus } from "@/hooks/useEntries";
import { getUISettings } from "@/hooks/useUISettings";
import { resolveReadDecision } from "@/lib/read-decision";
import {
  deferUnreadRemovals,
  patchDeferredEntry,
} from "@/components/entry-list/deferred-removal";
import type {
  Entry,
  Feed,
  PodcastProgressResponse,
} from "@/types/api";

/**
 * 播客全局播放器（issue #13）。
 *
 * 全应用只有一个 HTMLAudioElement：详情页的大播放器与底部迷你播放条
 * 都只是这份 state 的两个视图，所以切换视图/关详情不会打断播放。
 * 收听进度按集（entryId）存服务端 `podcast_progress`，同时乐观写入
 * react-query 的 ["podcastProgress"] 缓存，列表进度条实时跟着走。
 */

const TRACK_STORAGE_KEY = "krss.podcast.lastTrack";
const RATE_STORAGE_KEY = "krss.podcast.rate";
const MUTED_STORAGE_KEY = "krss.podcast.muted";
const VOLUME_STORAGE_KEY = "krss.podcast.volume";
const AUTO_PLAY_STORAGE_KEY = "krss.podcast.autoPlayMode";
const QUEUE_STORAGE_KEY = "krss.podcast.queue";
const SAVE_INTERVAL_MS = 10_000;
const SEEK_SAVE_DEBOUNCE_MS = 600;

export const PODCAST_RATES = [0.8, 1, 1.25, 1.5, 1.75, 2] as const;
export const PODCAST_SLEEP_OPTIONS = [15, 30, 45, 60] as const;
export const PODCAST_AUTO_PLAY_MODES = [
  "off",
  "sequential",
  "random",
  "queue",
] as const;
export type PodcastAutoPlayMode = (typeof PODCAST_AUTO_PLAY_MODES)[number];

function isAutoPlayMode(value: unknown): value is PodcastAutoPlayMode {
  return (
    typeof value === "string" &&
    (PODCAST_AUTO_PLAY_MODES as readonly string[]).includes(value)
  );
}

export interface PodcastTrack {
  entryId: string;
  feedId: string;
  title: string;
  feedTitle: string;
  coverUrl?: string;
  /** 已走 /api/proxy/image 的音频代理地址 */
  audioUrl: string;
  /** RSS 给的海报时长（秒）；真实时长以 audio.duration 为准 */
  duration: number;
  publishedAt?: string;
  /** 原始音频地址；刷新页面 / 换 token 后用来重算代理地址 */
  enclosureUrl?: string;
  /** 条目原始链接（代理 referer 用） */
  articleUrl?: string;
}

interface PodcastPlayerState {
  track: PodcastTrack | null;
  playing: boolean;
  buffering: boolean;
  /** 已播放秒数（当前音频；未加载音频时为恢复点） */
  currentTime: number;
  /** 音频总时长（秒）；未知为 0 */
  duration: number;
  rate: number;
  muted: boolean;
  /** 音量 0..1（静音时仍保留原音量，取消静音恢复） */
  volume: number;
  error: string | null;
  /** 定时关闭：剩余秒数；null = 未开启 */
  sleepRemainingSeconds: number | null;
  /** 自动续播模式：关闭 / 顺序 / 随机 / 按播放队列 */
  autoPlayMode: PodcastAutoPlayMode;
  /** 手动加入的播放队列（按顺序播放） */
  queue: PodcastTrack[];
  /** 当前播客列表上下文：顺序 / 随机续播从这里取下一集 */
  contextTracks: PodcastTrack[];
  /** 列表定位请求序号：迷你条点播放时 +1，列表据此滚到当前播放行 */
  locateRequestSeq: number;

  /** 应用启动调一次：建 audio 元素、恢复上次那集（暂停态） */
  init: () => void;
  /** 播放某一集；同一集时等价于继续播放 */
  playEntry: (entry: Entry, feed?: Feed | null) => void;
  /** 从指定秒数开始播放某一集（字幕点句跳转用）：同一集会 seek 并继续播放 */
  playEntryAt: (entry: Entry, feed: Feed | null | undefined, seconds: number) => void;
  toggle: () => void;
  pause: () => void;
  seek: (seconds: number) => void;
  seekBy: (delta: number) => void;
  setRate: (rate: number) => void;
  toggleMute: () => void;
  setVolume: (volume: number) => void;
  /** 请求列表滚动定位到当前播放项 */
  requestLocateCurrent: () => void;
  /** 播放当前列表上下文里的上/下一集 */
  playPrevious: () => void;
  playNext: () => void;
  /** 设置定时关闭（分钟）；传 null 关闭 */
  setSleepTimer: (minutes: number | null) => void;
  retry: () => void;
  close: () => void;
  /** 切换自动续播模式 */
  setAutoPlayMode: (mode: PodcastAutoPlayMode) => void;
  /** 列表 / 详情注册当前播客列表顺序（供顺序 / 随机续播使用） */
  setPlayContext: (tracks: PodcastTrack[]) => void;
  /** 加入 / 移出播放队列；返回操作结果 */
  toggleQueue: (
    entry: Entry,
    feed?: Feed | null,
  ) => "added" | "removed" | "noop";
  removeFromQueue: (entryId: string) => void;
  moveQueueItem: (entryId: string, direction: -1 | 1) => void;
  clearQueue: () => void;
  /** 直接播放队列里的一集（会把它从队列移除） */
  playQueueItem: (entryId: string) => void;
  /** 直接播放一个已构建的 track（自动续播 / 队列用） */
  playTrack: (track: PodcastTrack) => void;
}

let audioEl: HTMLAudioElement | null = null;
let lastSavedAt = 0;
let seekSaveTimer: ReturnType<typeof setTimeout> | null = null;
let sleepTicker: ReturnType<typeof setInterval> | null = null;
let resumeAt: number | null = null;
let sourceTrackId: string | null = null;
let prefsHydrated = false;

function readStorage(key: string): string | null {
  try {
    return localStorage.getItem(key);
  } catch {
    return null;
  }
}

function writeStorage(key: string, value: string | null): void {
  try {
    if (value === null) localStorage.removeItem(key);
    else localStorage.setItem(key, value);
  } catch {
    // 忽略持久化失败
  }
}

function loadCachedProgress(): Record<string, { position: number; duration: number }> {
  const cached = queryClient.getQueryData<PodcastProgressResponse>([
    "podcastProgress",
  ]);
  return cached?.progress ?? {};
}

function readStoredAutoPlayMode(): PodcastAutoPlayMode {
  const raw = readStorage(AUTO_PLAY_STORAGE_KEY);
  return isAutoPlayMode(raw) ? raw : "sequential";
}

function readStoredQueue(): PodcastTrack[] {
  const raw = readStorage(QUEUE_STORAGE_KEY);
  if (!raw) return [];
  try {
    const parsed = JSON.parse(raw) as PodcastTrack[];
    if (!Array.isArray(parsed)) return [];
    return parsed
      .filter((item) => item?.entryId && item.audioUrl)
      .map(refreshTrackUrls);
  } catch {
    return [];
  }
}

function persistQueue(queue: PodcastTrack[]): void {
  writeStorage(QUEUE_STORAGE_KEY, JSON.stringify(queue));
}

function patchProgressCache(
  entryId: string,
  position: number,
  duration: number,
): void {
  queryClient.setQueryData<PodcastProgressResponse>(
    ["podcastProgress"],
    (old) => ({
      progress: {
        ...(old?.progress ?? {}),
        [entryId]: {
          entryId,
          position,
          duration,
          updatedAt: new Date().toISOString(),
        },
      },
    }),
  );
}

/** 一集是否已听完：进度到达 98% 或距结尾不足 5 秒 */
export function isPodcastCompleted(
  position: number,
  duration: number,
): boolean {
  if (!Number.isFinite(duration) || duration <= 0) return false;
  if (position <= 0) return false;
  return position >= duration - 5 || position / duration >= 0.98;
}

/**
 * 播客播完自动标已读（按视图「已读判定」里播客的默认档：onFinish）。
 * store 没有 React 上下文：同步更新 entry / entries / deferred 缓存与未读计数，
 * 再调接口落盘（失败不打断播放，下次刷新会以服务端为准）。
 */
function markFinishedTrackRead(entryId: string | null): void {
  if (!entryId) return;
  if (resolveReadDecision(getUISettings(), "podcast") !== "onFinish") return;
  queryClient.setQueryData<Entry>(["entry", entryId], (old) =>
    old && !old.read ? { ...old, read: true } : old,
  );
  patchEntriesReadStatus(queryClient, new Set([entryId]), true);
  deferUnreadRemovals(queryClient, new Set([entryId]));
  patchDeferredEntry(entryId, { read: true });
  void queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
  // issue #19：播完标已读走直连接口，推荐计数等计数缓存必须一并失效。
  void queryClient.invalidateQueries({ queryKey: ["entries", "count"] });
  void updateEntryReadStatus(entryId, true).catch(() => {
    // 标已读失败不打断播放
  });
}

/** 列表 / 详情用的展示进度：正在播的那集用实时位置覆盖服务端进度 */
export function useDisplayedProgress(
  entryId: string,
  progressMap?: Record<string, { position: number; duration: number }>,
): { position: number; duration: number; completed: boolean } {
  const track = usePodcastPlayerStore((s) => s.track);
  const liveTime = usePodcastPlayerStore((s) => s.currentTime);
  const liveDuration = usePodcastPlayerStore((s) => s.duration);
  const saved = progressMap?.[entryId];
  if (track?.entryId === entryId) {
    const duration = liveDuration > 0 ? liveDuration : (saved?.duration ?? 0);
    const position = liveTime;
    return {
      position,
      duration,
      completed: isPodcastCompleted(position, duration),
    };
  }
  const position = saved?.position ?? 0;
  const duration = saved?.duration ?? 0;
  return { position, duration, completed: isPodcastCompleted(position, duration) };
}

export function buildPodcastTrack(
  entry: Entry,
  feed?: Feed | null,
): PodcastTrack | null {
  if (!entry.enclosureUrl) return null;
  const coverSource = entry.thumbnailUrl
    ? getProxiedImageUrl(entry.thumbnailUrl, entry.url ?? undefined)
    : feed?.iconPath
      ? apiUrl(`/icons/${feed.iconPath}`)
      : undefined;
  return {
    entryId: entry.id,
    feedId: entry.feedId,
    title: entry.title?.trim() || feed?.title || "",
    feedTitle: feed?.title?.trim() || "",
    coverUrl: coverSource,
    audioUrl: getProxiedAudioUrl(entry.enclosureUrl, entry.url ?? undefined),
    duration: entry.durationSeconds ?? 0,
    publishedAt: entry.publishedAt,
    enclosureUrl: entry.enclosureUrl,
    articleUrl: entry.url ?? undefined,
  };
}

/** 重新按当前 token 计算音频代理地址（队列持久化 / 自动续播跨时间用） */
function refreshTrackUrls(track: PodcastTrack): PodcastTrack {
  if (!track.enclosureUrl) return track;
  return {
    ...track,
    audioUrl: getProxiedAudioUrl(track.enclosureUrl, track.articleUrl),
  };
}

/**
 * 计算当前集播完后该自动续播哪一集。
 * 纯函数，便于单测：queue 模式取队列里第一集（跳过当前集）；
 * sequential 取当前列表上下文里的下一集；random 从上下文里随机挑一集（优先没听完的）。
 */
export function pickNextPodcastTrack(params: {
  mode: PodcastAutoPlayMode;
  currentId: string | null;
  queue: PodcastTrack[];
  contextTracks: PodcastTrack[];
  isCompleted?: (track: PodcastTrack) => boolean;
  random?: () => number;
}): { track: PodcastTrack; source: "queue" | "context" } | null {
  const { mode, currentId, queue, contextTracks, isCompleted } = params;
  if (mode === "off" || !currentId) return null;

  if (mode === "queue") {
    const next = queue.find((item) => item.entryId !== currentId);
    return next ? { track: next, source: "queue" } : null;
  }

  if (mode === "sequential") {
    const index = contextTracks.findIndex((item) => item.entryId === currentId);
    if (index < 0) return null;
    const next = contextTracks[index + 1];
    if (!next || next.entryId === currentId) return null;
    return { track: next, source: "context" };
  }

  // random：候选排除当前集；优先没听完的，全听完则从全部候选里挑
  const candidates = contextTracks.filter((item) => item.entryId !== currentId);
  if (candidates.length === 0) return null;
  const unfinished = isCompleted
    ? candidates.filter((item) => !isCompleted(item))
    : candidates;
  const pool = unfinished.length > 0 ? unfinished : candidates;
  const r = params.random ? params.random() : Math.random();
  const idx = Math.max(0, Math.min(pool.length - 1, Math.floor(r * pool.length)));
  const next = pool[idx];
  return next ? { track: next, source: "context" } : null;
}

/**
 * 计算当前列表上下文里的「上一集 / 下一集」（迷你条 SkipBack / SkipForward）。
 * direction=-1 取列表中前一集（更新的一集），direction=1 取后一集（更旧的一集）；
 * 当前集不在上下文里时返回 null，不跨列表瞎猜。
 */
export function pickAdjacentPodcastTrack(params: {
  direction: -1 | 1;
  currentId: string | null;
  contextTracks: PodcastTrack[];
}): PodcastTrack | null {
  const { direction, currentId, contextTracks } = params;
  if (!currentId) return null;
  const index = contextTracks.findIndex((item) => item.entryId === currentId);
  if (index < 0) return null;
  const next = contextTracks[index + direction];
  if (!next || next.entryId === currentId) return null;
  return next;
}

function syncMediaSession(track: PodcastTrack | null, playing: boolean): void {
  if (typeof navigator === "undefined" || !("mediaSession" in navigator)) return;
  try {
    if (!track) {
      navigator.mediaSession.metadata = null;
      return;
    }
    if (typeof MediaMetadata !== "undefined") {
      navigator.mediaSession.metadata = new MediaMetadata({
        title: track.title,
        artist: track.feedTitle,
        album: track.feedTitle,
        artwork: track.coverUrl
          ? [{ src: track.coverUrl, sizes: "512x512" }]
          : [],
      });
    }
    navigator.mediaSession.playbackState = playing ? "playing" : "paused";
  } catch {
    // 某些 WebView 不支持 MediaMetadata，忽略
  }
}

function clearSleepTicker(): void {
  if (sleepTicker !== null) {
    clearInterval(sleepTicker);
    sleepTicker = null;
  }
}

function saveProgress(force: boolean): void {
  const state = usePodcastPlayerStore.getState();
  const track = state.track;
  if (!track) return;
  const now = Date.now();
  if (!force && now - lastSavedAt < SAVE_INTERVAL_MS) return;
  const position = Math.max(0, state.currentTime);
  const duration =
    state.duration > 0 ? state.duration : Math.max(track.duration, 0);
  lastSavedAt = now;
  patchProgressCache(track.entryId, position, duration);
  // 收藏里的「音乐」复用播客播放器，entryId 是 synthetic 的 favorite:<id>，服务端不存这类进度
  if (track.entryId.startsWith("favorite:")) return;
  void savePodcastProgress(track.entryId, position, duration).catch(() => {
    // 进度保存失败不打断播放；下一次 timeupdate/pause 会重试
  });
  // 播客播放进度 ≥90%：上报「读完」，每会话每条一次。
  if (duration > 0 && position / duration >= 0.9) {
    markReadCompleteOnce(track.entryId);
  }
}

function scheduleSaveAfterSeek(): void {
  if (seekSaveTimer !== null) clearTimeout(seekSaveTimer);
  seekSaveTimer = setTimeout(() => {
    seekSaveTimer = null;
    saveProgress(true);
  }, SEEK_SAVE_DEBOUNCE_MS);
}

function ensureAudio(): HTMLAudioElement | null {
  if (typeof window === "undefined" || typeof Audio === "undefined") {
    return null;
  }
  if (audioEl) return audioEl;
  const el = new Audio();
  el.preload = "metadata";
  audioEl = el;

  el.addEventListener("loadedmetadata", () => {
    const state = usePodcastPlayerStore.getState();
    const dur = Number.isFinite(el.duration) ? el.duration : 0;
    if (dur > 0) {
      usePodcastPlayerStore.setState({ duration: dur });
    }
    if (resumeAt !== null) {
      const clamped = Math.max(
        0,
        Math.min(resumeAt, dur > 0 ? dur - 1 : resumeAt),
      );
      try {
        el.currentTime = clamped;
      } catch {
        // 少数浏览器在 metadata 前不允许设 currentTime
      }
      usePodcastPlayerStore.setState({ currentTime: clamped });
      resumeAt = null;
    }
    void state;
  });
  el.addEventListener("durationchange", () => {
    if (Number.isFinite(el.duration) && el.duration > 0) {
      usePodcastPlayerStore.setState({ duration: el.duration });
    }
  });
  el.addEventListener("timeupdate", () => {
    usePodcastPlayerStore.setState({ currentTime: el.currentTime });
    saveProgress(false);
  });
  el.addEventListener("play", () => {
    usePodcastPlayerStore.setState({ playing: true, error: null });
    const track = usePodcastPlayerStore.getState().track;
    syncMediaSession(track, true);
  });
  el.addEventListener("pause", () => {
    usePodcastPlayerStore.setState({ playing: false });
    const track = usePodcastPlayerStore.getState().track;
    syncMediaSession(track, false);
    if (!el.ended) saveProgress(true);
  });
  el.addEventListener("waiting", () => {
    usePodcastPlayerStore.setState({ buffering: true });
  });
  el.addEventListener("playing", () => {
    usePodcastPlayerStore.setState({ buffering: false });
  });
  el.addEventListener("canplay", () => {
    usePodcastPlayerStore.setState({ buffering: false });
  });
  el.addEventListener("error", () => {
    usePodcastPlayerStore.setState({
      playing: false,
      buffering: false,
      error: "playback",
    });
  });
  el.addEventListener("ended", () => {
    const state = usePodcastPlayerStore.getState();
    const duration = state.duration > 0 ? state.duration : el.duration;
    // 听完：位置记到结尾（列表显示「已听完」），下次点播放从 0 开始
    usePodcastPlayerStore.setState({
      playing: false,
      currentTime: duration > 0 ? duration : el.currentTime,
    });
    lastSavedAt = 0;
    saveProgress(true);
    // 听完自动标已读（默认开；关闭则沿用详情页打开即读的旧逻辑）
    markFinishedTrackRead(state.track?.entryId ?? null);
    // 自动续播：按当前模式挑下一集（定时关闭继续计时，到点会暂停下一集）
    const currentId = state.track?.entryId ?? null;
    const next = pickNextPodcastTrack({
      mode: state.autoPlayMode,
      currentId,
      queue: state.queue,
      contextTracks: state.contextTracks,
      isCompleted: (item) => {
        const saved = loadCachedProgress()[item.entryId];
        return saved
          ? isPodcastCompleted(saved.position, saved.duration)
          : false;
      },
    });
    if (next) {
      if (next.source === "queue") state.removeFromQueue(next.track.entryId);
      startTrack(next.track);
    }
  });

  if ("mediaSession" in navigator) {
    try {
      navigator.mediaSession.setActionHandler("play", () =>
        usePodcastPlayerStore.getState().toggle(),
      );
      navigator.mediaSession.setActionHandler("pause", () =>
        usePodcastPlayerStore.getState().pause(),
      );
      navigator.mediaSession.setActionHandler("seekbackward", (details) =>
        usePodcastPlayerStore.getState().seekBy(-(details.seekOffset ?? 15)),
      );
      navigator.mediaSession.setActionHandler("seekforward", (details) =>
        usePodcastPlayerStore.getState().seekBy(details.seekOffset ?? 15),
      );
      navigator.mediaSession.setActionHandler("seekto", (details) => {
        if (typeof details.seekTime === "number") {
          usePodcastPlayerStore.getState().seek(details.seekTime);
        }
      });
    } catch {
      // 个别动作不支持，忽略
    }
  }
  return el;
}

/** 把某集挂到 audio 上；返回音频元素（失败返回 null） */
function attachTrack(track: PodcastTrack, startAt: number): HTMLAudioElement | null {
  const el = ensureAudio();
  if (!el) return null;
  sourceTrackId = track.entryId;
  const prefs = usePodcastPlayerStore.getState();
  el.muted = prefs.muted;
  el.volume = prefs.volume;
  resumeAt = startAt > 0 ? startAt : null;
  el.src = track.audioUrl;
  el.playbackRate = usePodcastPlayerStore.getState().rate;
  el.load();
  return el;
}

/**
 * 开始播放一个已构建的 track（切换单集 / 自动续播 / 队列共用）。
 * 调用前会确保用当前 token 重算代理地址。
 */
function startTrack(input: PodcastTrack, startAtOverride?: number): void {
  const track = refreshTrackUrls(input);
  const state = usePodcastPlayerStore.getState();
  const override =
    startAtOverride !== undefined && Number.isFinite(startAtOverride)
      ? Math.max(0, startAtOverride)
      : undefined;
  if (state.track?.entryId === track.entryId) {
    // 同一集：等价于继续播放；给了起播点（字幕后跳转）则先 seek 再播
    const el = ensureAudio();
    if (!el) return;
    if (sourceTrackId !== track.entryId || !el.src) {
      const saved = loadCachedProgress()[track.entryId];
      const resume =
        override !== undefined
          ? override
          : saved && !isPodcastCompleted(saved.position, saved.duration)
            ? saved.position
            : 0;
      usePodcastPlayerStore.setState({ error: null, buffering: true });
      const attached = attachTrack(track, resume);
      if (!attached) {
        usePodcastPlayerStore.setState({
          buffering: false,
          error: "playback",
        });
        return;
      }
    } else if (override !== undefined) {
      let target = override;
      if (Number.isFinite(el.duration) && el.duration > 0) {
        target = Math.min(target, Math.max(0, el.duration - 0.1));
      }
      try {
        if (el.readyState >= 1) {
          el.currentTime = target;
        } else {
          resumeAt = target;
        }
      } catch {
        resumeAt = target;
      }
      usePodcastPlayerStore.setState({ currentTime: target, error: null });
    }
    usePodcastPlayerStore.setState({ error: null });
    el.play().catch(() => {
      usePodcastPlayerStore.setState({ playing: false, buffering: false });
    });
    return;
  }

  // 切集前先把上一集进度落盘
  saveProgress(true);
  const saved = loadCachedProgress()[track.entryId];
  const resume =
    override !== undefined
      ? override
      : saved && !isPodcastCompleted(saved.position, saved.duration)
        ? saved.position
        : 0;
  usePodcastPlayerStore.setState({
    track,
    playing: false,
    buffering: true,
    error: null,
    currentTime: resume,
    duration: saved?.duration || track.duration || 0,
  });
  writeStorage(TRACK_STORAGE_KEY, JSON.stringify(track));
  syncMediaSession(track, false);
  const el = attachTrack(track, resume);
  if (!el) {
    usePodcastPlayerStore.setState({ buffering: false, error: "playback" });
    return;
  }
  el.play().catch(() => {
    usePodcastPlayerStore.setState({ playing: false, buffering: false });
  });
  // 服务端进度可能比本地缓存新（换设备）：后台对一次，仅在尚未开播时应用
  void getPodcastProgress()
    .then((data) => {
      queryClient.setQueryData(["podcastProgress"], data);
      const st = usePodcastPlayerStore.getState();
      const current = st.track;
      if (current?.entryId !== track.entryId) return;
      if (st.playing || st.currentTime > 0.5) return;
      const fresh = data.progress?.[track.entryId];
      if (!fresh || isPodcastCompleted(fresh.position, fresh.duration)) return;
      if (Math.abs(fresh.position - st.currentTime) < 3) return;
      try {
        if (audioEl && sourceTrackId === track.entryId) {
          audioEl.currentTime = fresh.position;
          usePodcastPlayerStore.setState({ currentTime: fresh.position });
        }
      } catch {
        // 忽略
      }
    })
    .catch(() => {
      // 进度接口失败不影响播放
    });
}

export const usePodcastPlayerStore = create<PodcastPlayerState>((set, get) => ({
  track: null,
  playing: false,
  buffering: false,
  currentTime: 0,
  duration: 0,
  rate: 1,
  muted: false,
  volume: 1,
  error: null,
  sleepRemainingSeconds: null,
  autoPlayMode: "sequential",
  queue: [],
  contextTracks: [],
  locateRequestSeq: 0,

  init: () => {
    if (!prefsHydrated) {
      prefsHydrated = true;
      set({
        autoPlayMode: readStoredAutoPlayMode(),
        queue: readStoredQueue(),
      });
    }
    const el = ensureAudio();
    if (!el) return;
    const savedRate = Number(readStorage(RATE_STORAGE_KEY));
    if (
      Number.isFinite(savedRate) &&
      (PODCAST_RATES as readonly number[]).includes(savedRate)
    ) {
      set({ rate: savedRate });
      el.playbackRate = savedRate;
    }
    const savedMuted = readStorage(MUTED_STORAGE_KEY) === "1";
    const rawVolume = readStorage(VOLUME_STORAGE_KEY);
    const parsedVolume = rawVolume === null ? 1 : Number(rawVolume);
    const savedVolume = Number.isFinite(parsedVolume)
      ? Math.max(0, Math.min(1, parsedVolume))
      : 1;
    set({ muted: savedMuted, volume: savedVolume });
    el.muted = savedMuted;
    el.volume = savedVolume;
    if (get().track) return;
    const raw = readStorage(TRACK_STORAGE_KEY);
    if (!raw) return;
    try {
      const track = JSON.parse(raw) as PodcastTrack;
      if (!track?.entryId || !track.audioUrl) return;
      const saved = loadCachedProgress()[track.entryId];
      set({
        track,
        currentTime: saved?.position ?? 0,
        duration: saved?.duration || track.duration || 0,
        playing: false,
      });
      syncMediaSession(track, false);
      // localStorage 只记住了「上次听哪一集」；真正的进度在服务端，拉回来补上
      void getPodcastProgress()
        .then((data) => {
          queryClient.setQueryData(["podcastProgress"], data);
          const cur = get().track;
          if (!cur || cur.entryId !== track.entryId) return;
          if (get().playing || sourceTrackId === cur.entryId) return;
          const fresh = data.progress?.[cur.entryId];
          if (!fresh || isPodcastCompleted(fresh.position, fresh.duration)) return;
          set({
            currentTime: fresh.position,
            duration: fresh.duration || cur.duration || 0,
          });
        })
        .catch(() => {
          // 进度接口失败时退回本地缓存（通常为 0）
        });
    } catch {
      // 坏数据直接忽略
    }
  },

  playEntry: (entry, feed) => {
    const existing = get().track;
    if (existing?.entryId === entry.id) {
      get().toggle();
      return;
    }
    const track = buildPodcastTrack(entry, feed);
    if (!track) return;
    startTrack(track);
  },

  playEntryAt: (entry, feed, seconds) => {
    const track = buildPodcastTrack(entry, feed);
    if (!track) return;
    startTrack(track, seconds);
  },

  toggle: () => {
    const { track, playing } = get();
    if (!track) return;
    const el = ensureAudio();
    if (!el) return;
    if (playing) {
      el.pause();
      return;
    }
    if (sourceTrackId !== track.entryId || !el.src) {
      const saved = loadCachedProgress()[track.entryId];
      const resume =
        saved && !isPodcastCompleted(saved.position, saved.duration)
          ? saved.position
          : get().currentTime > 0 &&
              !isPodcastCompleted(get().currentTime, get().duration)
            ? get().currentTime
            : 0;
      set({ error: null, buffering: true });
      const attached = attachTrack(track, resume);
      if (!attached) {
        set({ buffering: false, error: "playback" });
        return;
      }
    }
    set({ error: null });
    el.play().catch(() => {
      set({ playing: false, buffering: false });
    });
  },

  pause: () => {
    audioEl?.pause();
  },

  seek: (seconds) => {
    const { duration } = get();
    const el = audioEl;
    if (!el) return;
    const max = duration > 0 ? duration : seconds;
    const target = Math.max(0, Math.min(seconds, max));
    try {
      el.currentTime = target;
    } catch {
      return;
    }
    set({ currentTime: target });
    scheduleSaveAfterSeek();
  },

  seekBy: (delta) => {
    const { currentTime, track } = get();
    if (!track) return;
    get().seek(currentTime + delta);
  },

  setRate: (rate) => {
    if (!Number.isFinite(rate) || rate <= 0) return;
    set({ rate });
    if (audioEl) audioEl.playbackRate = rate;
    writeStorage(RATE_STORAGE_KEY, String(rate));
  },

  toggleMute: () => {
    const { muted, volume } = get();
    if (!muted) {
      set({ muted: true });
      if (audioEl) audioEl.muted = true;
      writeStorage(MUTED_STORAGE_KEY, "1");
      return;
    }
    // 音量为 0 时取消静音会把音量拉回 100%，否则图标还像静音
    const nextVolume = volume > 0 ? volume : 1;
    set({ muted: false, volume: nextVolume });
    if (audioEl) {
      audioEl.muted = false;
      audioEl.volume = nextVolume;
    }
    writeStorage(MUTED_STORAGE_KEY, null);
    if (nextVolume !== volume) {
      writeStorage(
        VOLUME_STORAGE_KEY,
        nextVolume >= 1 ? null : String(nextVolume),
      );
    }
  },

  setVolume: (volume) => {
    if (!Number.isFinite(volume)) return;
    const next = Math.max(0, Math.min(1, volume));
    set({ volume: next, muted: next > 0 ? false : get().muted });
    if (audioEl) {
      audioEl.volume = next;
      if (next > 0) audioEl.muted = false;
    }
    writeStorage(VOLUME_STORAGE_KEY, next >= 1 ? null : String(next));
    if (next > 0) writeStorage(MUTED_STORAGE_KEY, null);
  },

  requestLocateCurrent: () => {
    set({ locateRequestSeq: get().locateRequestSeq + 1 });
  },

  playPrevious: () => {
    const { track, contextTracks } = get();
    if (!track) return;
    const prev = pickAdjacentPodcastTrack({
      direction: -1,
      currentId: track.entryId,
      contextTracks,
    });
    if (prev) startTrack(prev);
  },

  playNext: () => {
    const { track, contextTracks } = get();
    if (!track) return;
    const next = pickAdjacentPodcastTrack({
      direction: 1,
      currentId: track.entryId,
      contextTracks,
    });
    if (next) startTrack(next);
  },

  setSleepTimer: (minutes) => {
    clearSleepTicker();
    if (minutes === null || !Number.isFinite(minutes) || minutes <= 0) {
      set({ sleepRemainingSeconds: null });
      return;
    }
    let remaining = Math.round(minutes * 60);
    set({ sleepRemainingSeconds: remaining });
    sleepTicker = setInterval(() => {
      const current = get().sleepRemainingSeconds;
      if (current === null) {
        clearSleepTicker();
        return;
      }
      remaining = current - 1;
      if (remaining <= 0) {
        clearSleepTicker();
        set({ sleepRemainingSeconds: null });
        audioEl?.pause();
        return;
      }
      set({ sleepRemainingSeconds: remaining });
    }, 1000);
  },

  retry: () => {
    const { track, playing } = get();
    if (!track) return;
    set({ error: null, buffering: true });
    const resume = get().currentTime > 0 ? get().currentTime : 0;
    const el = attachTrack(track, resume);
    if (!el) {
      set({ buffering: false, error: "playback" });
      return;
    }
    if (playing) {
      el.play().catch(() => set({ playing: false, buffering: false }));
    }
  },

  setAutoPlayMode: (mode) => {
    if (!isAutoPlayMode(mode)) return;
    set({ autoPlayMode: mode });
    writeStorage(AUTO_PLAY_STORAGE_KEY, mode);
  },

  setPlayContext: (tracks) => {
    const current = get();
    const currentId = current.track?.entryId;
    const existing = current.contextTracks;
    // 正在播的那集不在新列表里、但旧列表里有时，保留旧列表（避免切到别的订阅后顺序续播断掉）
    if (
      currentId &&
      existing.some((item) => item.entryId === currentId) &&
      !tracks.some((item) => item.entryId === currentId)
    ) {
      return;
    }
    const same =
      existing.length === tracks.length &&
      existing.every(
        (item, index) => item.entryId === tracks[index]?.entryId,
      );
    if (same) return;
    set({ contextTracks: tracks });
  },

  toggleQueue: (entry, feed) => {
    const track = buildPodcastTrack(entry, feed);
    if (!track) return "noop";
    const queue = get().queue;
    const existingIndex = queue.findIndex(
      (item) => item.entryId === entry.id,
    );
    if (existingIndex >= 0) {
      const next = queue.filter((item) => item.entryId !== entry.id);
      persistQueue(next);
      set({ queue: next });
      return "removed";
    }
    const next = [...queue, track];
    persistQueue(next);
    set({ queue: next });
    return "added";
  },

  removeFromQueue: (entryId) => {
    const queue = get().queue;
    if (!queue.some((item) => item.entryId === entryId)) return;
    const next = queue.filter((item) => item.entryId !== entryId);
    persistQueue(next);
    set({ queue: next });
  },

  moveQueueItem: (entryId, direction) => {
    const queue = get().queue;
    const index = queue.findIndex((item) => item.entryId === entryId);
    if (index < 0) return;
    const target = index + direction;
    if (target < 0 || target >= queue.length) return;
    const next = [...queue];
    const [item] = next.splice(index, 1);
    if (!item) return;
    next.splice(target, 0, item);
    persistQueue(next);
    set({ queue: next });
  },

  clearQueue: () => {
    persistQueue([]);
    set({ queue: [] });
  },

  playQueueItem: (entryId) => {
    const item = get().queue.find((entry) => entry.entryId === entryId);
    if (!item) return;
    get().removeFromQueue(entryId);
    startTrack(item);
  },

  playTrack: (track) => {
    startTrack(track);
  },

  close: () => {
    saveProgress(true);
    if (seekSaveTimer !== null) {
      clearTimeout(seekSaveTimer);
      seekSaveTimer = null;
    }
    clearSleepTicker();
    if (audioEl) {
      audioEl.pause();
      audioEl.removeAttribute("src");
      audioEl.load();
    }
    sourceTrackId = null;
    resumeAt = null;
    writeStorage(TRACK_STORAGE_KEY, null);
    syncMediaSession(null, false);
    set({
      track: null,
      playing: false,
      buffering: false,
      currentTime: 0,
      duration: 0,
      error: null,
      sleepRemainingSeconds: null,
    });
  },
}));