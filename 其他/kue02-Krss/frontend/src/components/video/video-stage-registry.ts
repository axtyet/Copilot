import type { ReactElement } from "react";
import { create } from "zustand";
import { getUISettings } from "@/hooks/useUISettings";
import {
  registerLivePlayerHooks,
  shouldFloatOnDetach,
  useVideoPlayerStore,
} from "@/stores/video-player-store";

/**
 * 视频「常驻播放器舞台」的注册表。
 *
 * 目标：详情 ↔ 小窗切换时复用**同一个** `<video>` / 播放器实例，避免卸载重挂、
 * 重设 src 重新请求与重新缓冲。
 *
 * 做法：把真正承载播放器的 React 子树（ArticleVideo / BiliNativePlayer）通过
 * `VideoStageSlot` 交给全局 `VideoStageHost` 用 portal 渲染进一个稳定的容器节点；
 * 宿主只留一个占位槽位。切换时只搬这个容器节点（DOM reparent），React 组件树
 * 与 `<video>` 元素始终不卸载，直到会话关闭才回收。
 *
 * 容器节点平时挂在宿主槽位（详情 / 正文内嵌）或小窗画面槽位里；两端切换时先用
 * FLIP（WAAPI transform）在 fixed 飞行层里从旧位置平滑滑到新位置，落位后再挂回槽位，
 * 避免被小窗圆角 / 正文容器裁切。
 */

export type StageSlotKind = "host" | "mini";

export interface VideoStageEntry {
  /** 逻辑键（同一视频恢复挂载时沿用，可被新宿主槽位认领） */
  key: string;
  /** 会话归属条目 id */
  entryId: string;
  /** portal 当前渲染的 React 元素 */
  element: ReactElement;
  /** 稳定的 portal 容器节点（在 React 眼里永远是同一个节点） */
  container: HTMLDivElement;
  /** 当前接管容器的槽位（宿主槽位 / 小窗画面槽位）；null = 暂存在停放层 */
  ownerSlot: HTMLElement | null;
  ownerKind: StageSlotKind | null;
  /** 宿主侧（非小窗）槽位；小窗浮起期间宿主槽位仍算 home，便于回收 */
  homeSlot: HTMLElement | null;
  /** 是否为当前会话归属实例（小窗认领时的优先级依据） */
  active: boolean;
  /** 最近一次活跃 / 认领时间序号（同条目多个实例时的决胜依据） */
  lastActiveAt: number;
  /** 最近一次可见矩形（小窗 → 宿主的 FLIP 起点） */
  lastRect: DOMRect | null;
  /** 递增令牌：多次搬移并发时只让最后一次落位生效 */
  moveToken: number;
}

interface VideoStageStoreState {
  entries: VideoStageEntry[];
}

const entries = new Map<string, VideoStageEntry>();
/**
 * 同一条目当前真正持有播放 / 最近上报的舞台实例 key。
 * 同一 entryId 可能同时存在多个宿主实例（列表卡片 embed-card、详情正文 embed-detail、
 * 详情面板 detail）：小窗认领与事件归属必须按实例仲裁，不能只看条目 id。
 */
const activeStageKeyByEntry = new Map<string, string>();
let activitySeq = 0;

export const useVideoStageStore = create<VideoStageStoreState>(() => ({
  entries: [],
}));

function notify(): void {
  useVideoStageStore.setState({ entries: Array.from(entries.values()) });
}

export function getStageEntry(key: string): VideoStageEntry | null {
  return entries.get(key) ?? null;
}

/* ------------------------------------------------------------------ */
/* DOM 图层：停放层（保证容器始终在文档里）与 FLIP 飞行层                 */
/* ------------------------------------------------------------------ */

let parkEl: HTMLDivElement | null = null;
let flightEl: HTMLDivElement | null = null;

function ensureLayers(): { park: HTMLDivElement; flight: HTMLDivElement } | null {
  if (typeof document === "undefined" || !document.body) return null;
  if (!parkEl || !parkEl.isConnected) {
    parkEl = document.createElement("div");
    parkEl.setAttribute("data-video-stage-park", "");
    parkEl.setAttribute("aria-hidden", "true");
    parkEl.style.cssText = "display:none";
    document.body.appendChild(parkEl);
  }
  if (!flightEl || !flightEl.isConnected) {
    flightEl = document.createElement("div");
    flightEl.setAttribute("data-video-stage-flight", "");
    flightEl.setAttribute("aria-hidden", "true");
    flightEl.style.cssText =
      "position:fixed;inset:0;pointer-events:none;z-index:60;overflow:visible";
    document.body.appendChild(flightEl);
  }
  return { park: parkEl, flight: flightEl };
}

function parkContainer(container: HTMLElement): void {
  const layers = ensureLayers();
  if (!layers) return;
  layers.park.appendChild(container);
}

/* ------------------------------------------------------------------ */
/* FLIP 动画                                                           */
/* ------------------------------------------------------------------ */

export const STAGE_FLIP_DURATION_MS = 280;
const STAGE_FLIP_EASING = "cubic-bezier(0.22, 0.61, 0.36, 1)";

/** 是否开启了「减少动态效果」（设置 / DOM 标记 / 系统偏好任一命中） */
export function prefersReducedStageMotion(): boolean {
  return stageReducedMotion();
}

function stageReducedMotion(): boolean {
  try {
    if (getUISettings().reduceMotion) return true;
  } catch {
    // 设置未就绪时继续看 DOM / 系统偏好
  }
  if (
    typeof document !== "undefined" &&
    document.documentElement.getAttribute("data-reduce-motion") === "true"
  ) {
    return true;
  }
  try {
    return (
      typeof window !== "undefined" &&
      typeof window.matchMedia === "function" &&
      window.matchMedia("(prefers-reduced-motion: reduce)").matches
    );
  } catch {
    return false;
  }
}

function validRect(rect: DOMRect | null | undefined): rect is DOMRect {
  return Boolean(rect && rect.width > 0 && rect.height > 0);
}

function resetContainerStyle(container: HTMLElement): void {
  container.style.position = "";
  container.style.left = "";
  container.style.top = "";
  container.style.width = "100%";
  container.style.height = "";
  container.style.margin = "";
  container.style.transformOrigin = "";
  container.style.pointerEvents = "";
  container.style.zIndex = "";
  container.style.overflow = "";
  container.removeAttribute("data-video-stage-flying");
}

function finishMove(entry: VideoStageEntry, target: HTMLElement, token: number): void {
  if (entry.moveToken !== token) return;
  resetContainerStyle(entry.container);
  if (entry.ownerSlot === target) {
    target.appendChild(entry.container);
  }
  entry.container.removeAttribute("data-video-stage-flying");
}

/**
 * 把容器节点搬到目标槽位；两端都有有效矩形且未开启「减少动态效果」时，
 * 先在 fixed 飞行层里按 FLIP 从 `entry.lastRect` 滑到目标槽位矩形再落位。
 */
function moveContainerTo(
  entry: VideoStageEntry,
  target: HTMLElement,
  kind: StageSlotKind,
): void {
  const container = entry.container;
  const token = ++entry.moveToken;
  // 起点：优先用最近一次可见矩形；没有时（例如容器一直挂在宿主槽位里没动过）
  // 就地量一次当前位置，保证详情 → 小窗也能滑起来。
  let from: DOMRect | null = entry.lastRect;
  if (!validRect(from) && container.isConnected) {
    const live = container.getBoundingClientRect();
    if (validRect(live)) from = live;
  }
  const fromRect: DOMRect | null = validRect(from) ? from : null;
  const to = target.getBoundingClientRect();
  entry.ownerSlot = target;
  entry.ownerKind = kind;
  // 记下落点矩形：从小窗滑回宿主 / 关闭时作为 FLIP 起点。
  entry.lastRect = validRect(to) ? to : null;

  const canAnimate =
    validRect(fromRect) &&
    validRect(to) &&
    !stageReducedMotion() &&
    typeof container.animate === "function" &&
    ensureLayers() !== null;

  if (!canAnimate) {
    finishMove(entry, target, token);
    return;
  }

  const { flight } = ensureLayers()!;
  container.style.position = "fixed";
  container.style.left = `${to.left}px`;
  container.style.top = `${to.top}px`;
  container.style.width = `${to.width}px`;
  container.style.height = `${to.height}px`;
  container.style.margin = "0";
  container.style.transformOrigin = "0 0";
  container.style.pointerEvents = "none";
  container.style.zIndex = "1";
  // 飞行期间裁掉播放器下方伸出的内容（如来源药丸），避免动画中从 16:9 画面里溢出来。
  container.style.overflow = "hidden";
  container.setAttribute("data-video-stage-flying", "true");
  flight.appendChild(container);

  const dx = fromRect.left - to.left;
  const dy = fromRect.top - to.top;
  const sx = fromRect.width / to.width;
  const sy = fromRect.height / to.height;
  const animation: Animation | null = (() => {
    try {
      return container.animate(
        [
          { transform: `translate(${dx}px, ${dy}px) scale(${sx}, ${sy})` },
          { transform: "translate(0px, 0px) scale(1, 1)" },
        ],
        {
          duration: STAGE_FLIP_DURATION_MS,
          easing: STAGE_FLIP_EASING,
          fill: "both",
        },
      );
    } catch {
      return null;
    }
  })();

  const done = () => {
    finishMove(entry, target, token);
  };
  if (animation && animation.finished && typeof animation.finished.then === "function") {
    animation.finished.then(done, () => {
      if (entry.moveToken === token) done();
    });
  } else if (animation) {
    animation.onfinish = done;
  } else {
    done();
  }
}

/* ------------------------------------------------------------------ */
/* 宿主槽位生命周期                                                     */
/* ------------------------------------------------------------------ */

function createContainer(): HTMLDivElement {
  const div = document.createElement("div");
  div.setAttribute("data-video-stage-container", "");
  div.style.width = "100%";
  return div;
}

/**
 * 宿主槽位挂载：新建或认领已有的舞台条目（恢复挂载 / 从小窗回来）。
 * 小窗正浮起接管期间不抢回容器，等 floating 落下后由 reclaim 再搬回，保证滑回动画连贯。
 */
export function acquireHostSlot(params: {
  key: string;
  entryId: string;
  element: ReactElement;
  slot: HTMLElement;
  active?: boolean;
}): VideoStageEntry {
  const { key, entryId, element, slot, active } = params;
  const existing = entries.get(key);
  if (!existing) {
    const container = createContainer();
    container.dataset.entryId = entryId;
    const entry: VideoStageEntry = {
      key,
      entryId,
      element,
      container,
      ownerSlot: slot,
      ownerKind: "host",
      homeSlot: slot,
      active: Boolean(active),
      lastActiveAt: ++activitySeq,
      lastRect: null,
      moveToken: 0,
    };
    entries.set(key, entry);
    resetContainerStyle(container);
    slot.appendChild(container);
    notify();
    return entry;
  }

  existing.element = element;
  existing.homeSlot = slot;
  existing.container.dataset.entryId = entryId;
  if (active) {
    existing.active = true;
    existing.lastActiveAt = ++activitySeq;
  }
  const state = useVideoPlayerStore.getState();
  const miniOwnsWhileFloating =
    existing.ownerKind === "mini" &&
    state.floating &&
    state.session?.entryId === existing.entryId;
  if (!miniOwnsWhileFloating) {
    if (existing.ownerKind === "mini") {
      moveContainerTo(existing, slot, "host");
    } else if (existing.ownerSlot !== slot) {
      existing.ownerSlot = slot;
      existing.ownerKind = "host";
      resetContainerStyle(existing.container);
      slot.appendChild(existing.container);
    } else {
      existing.ownerKind = "host";
    }
  }
  notify();
  return existing;
}

/** 宿主槽位重渲染：更新 portal 内容（同一组件类型会被 React 复用，不重挂）与归属标记 */
export function updateHostSlot(
  key: string,
  element: ReactElement,
  active?: boolean,
): void {
  const entry = entries.get(key);
  if (!entry) return;
  let changed = false;
  if (entry.element !== element) {
    entry.element = element;
    changed = true;
  }
  const nextActive = Boolean(active);
  if (active !== undefined && entry.active !== nextActive) {
    entry.active = nextActive;
    if (nextActive) entry.lastActiveAt = ++activitySeq;
    changed = true;
  }
  if (changed) notify();
}

/**
 * 取该条目当前实际持有播放的舞台实例 key（已不存在则返回 null）。
 */
export function getActiveStageKey(entryId: string): string | null {
  const key = activeStageKeyByEntry.get(entryId);
  if (!key) return null;
  const entry = entries.get(key);
  if (!entry || entry.entryId !== entryId) return null;
  return key;
}

/**
 * 某个舞台实例开始播放 / 被显式点播接管时调用：
 * - 记录它是该条目当前活跃实例，只把它的 active 置 true（同条目其他实例置 false）；
 * - 暂停同条目其他舞台实例里**正在播放**的 `<video>`（已暂停的不触碰；排除自己，
 *   因此小窗当前认领的实例如果是自己不会被暂停），保证同条目单活跃 / 单出声；
 * - 刷新 lastActiveAt 作为兜底排序依据。
 */
export function activateStageEntry(key: string): void {
  const entry = entries.get(key);
  if (!entry) return;
  const { entryId } = entry;
  const prevKey = activeStageKeyByEntry.get(entryId);
  activeStageKeyByEntry.set(entryId, key);
  let changed = false;
  if (!entry.active) {
    entry.active = true;
    changed = true;
  }
  entry.lastActiveAt = ++activitySeq;
  for (const [otherKey, other] of entries) {
    if (otherKey === key || other.entryId !== entryId) continue;
    if (other.active) {
      other.active = false;
      changed = true;
    }
    const video = other.container.querySelector("video");
    if (video && !video.paused) {
      try {
        video.pause();
      } catch {
        // 元素状态不可写时忽略
      }
    }
  }
  if (changed || prevKey !== key) notify();
}

export function setStageEntryActive(key: string, active: boolean): void {
  const entry = entries.get(key);
  if (!entry) return;
  if (active) {
    activateStageEntry(key);
    return;
  }
  const hadActiveKey = activeStageKeyByEntry.get(entry.entryId) === key;
  if (hadActiveKey) activeStageKeyByEntry.delete(entry.entryId);
  if (entry.active === false && !hadActiveKey) return;
  entry.active = false;
  notify();
}

/** 宿主槽位卸载：记下最后位置、把容器停放到常驻停放层（仍在文档里），必要时延迟回收 */
export function releaseHostSlot(key: string, slot: HTMLElement): void {
  const entry = entries.get(key);
  if (!entry) return;
  if (entry.homeSlot === slot) {
    entry.homeSlot = null;
  }
  if (entry.ownerSlot === slot) {
    const rect = entry.container.getBoundingClientRect();
    if (validRect(rect)) entry.lastRect = rect;
    entry.ownerSlot = null;
    entry.ownerKind = null;
    parkContainer(entry.container);
    scheduleGc();
  }
  notify();
}

/** 小窗浮起结束（或宿主恢复挂载）后，把仍空着的宿主槽位把容器接回来 */
export function reclaimHostSlot(
  key: string,
  slot: HTMLElement | null,
  floating: boolean,
  sessionEntryId: string | null,
): void {
  if (!slot || !slot.isConnected) return;
  const entry = entries.get(key);
  if (!entry || entry.homeSlot !== slot) return;
  if (entry.ownerSlot === slot) return;
  const miniOwns = entry.ownerKind === "mini";
  const unowned = entry.ownerSlot === null;
  if (!miniOwns && !unowned) return;
  // 小窗仍浮起接管本条目：宿主不抢回，等用户点回 / 小窗关闭
  if (floating && sessionEntryId === entry.entryId) return;
  if (miniOwns) {
    moveContainerTo(entry, slot, "host");
  } else {
    entry.ownerSlot = slot;
    entry.ownerKind = "host";
    resetContainerStyle(entry.container);
    slot.appendChild(entry.container);
  }
  notify();
}

/* ------------------------------------------------------------------ */
/* 小窗槽位                                                             */
/* ------------------------------------------------------------------ */

function entryHasPlayingVideo(entry: VideoStageEntry): boolean {
  const video = entry.container.querySelector("video");
  return Boolean(video && !video.paused);
}

/**
 * 给会话挑一个可认领的舞台条目（同条目可能同时挂载卡片 / 详情 / 详情面板多实例）。
 * 优先级：当前实际在播 / 最近上报的活跃实例（activeStageKey）> 显式 active 标记 >
 * `<video>` 确实未暂停的实例 > 已由小窗占有的实例（保持稳定）> lastActiveAt。
 */
export function pickMiniStageEntry(
  entryId: string,
  list: VideoStageEntry[],
): VideoStageEntry | null {
  const activeKey = getActiveStageKey(entryId);
  const rank = (entry: VideoStageEntry): number => {
    if (activeKey && entry.key === activeKey) return 4;
    if (entry.active) return 3;
    if (entryHasPlayingVideo(entry)) return 2;
    if (entry.ownerKind === "mini") return 1;
    return 0;
  };
  let best: VideoStageEntry | null = null;
  let bestRank = -1;
  for (const entry of list) {
    if (entry.entryId !== entryId) continue;
    const nextRank = rank(entry);
    if (!best) {
      best = entry;
      bestRank = nextRank;
      continue;
    }
    if (nextRank > bestRank) {
      best = entry;
      bestRank = nextRank;
      continue;
    }
    if (nextRank === bestRank && entry.lastActiveAt >= best.lastActiveAt) {
      best = entry;
    }
  }
  return best;
}

export function claimMiniEntry(key: string, surface: HTMLElement): void {
  if (!surface || !surface.isConnected) return;
  const entry = entries.get(key);
  if (!entry) return;
  if (entry.ownerSlot === surface && entry.ownerKind === "mini") return;
  moveContainerTo(entry, surface, "mini");
  notify();
}

/**
 * 小窗被拖动 / 缩放后同步最新画面矩形：点回详情时 FLIP 要从拖动后的自定义位置滑回，
 * 不能还拿最初认领时的落点。
 */
export function noteMiniStageRect(key: string, surface: HTMLElement): void {
  const entry = entries.get(key);
  if (!entry || entry.ownerSlot !== surface) return;
  const rect = surface.getBoundingClientRect();
  if (validRect(rect)) entry.lastRect = rect;
}

export function releaseMiniEntry(key: string, surface: HTMLElement): void {
  const entry = entries.get(key);
  if (!entry) return;
  if (entry.ownerSlot !== surface) return;
  const rect = entry.container.getBoundingClientRect();
  if (validRect(rect)) entry.lastRect = rect;
  entry.ownerSlot = null;
  entry.ownerKind = null;
  parkContainer(entry.container);
  scheduleGc();
  notify();
}

/**
 * 取该条目仍在文档里的宿主槽位。
 * 传 `key` 时严格按「同一舞台条目（条目 + 槽位角色）」判断，避免把会话交回同条目的
 * 另一个不相关槽位（例如卡片与详情各有一个内嵌播放器）；不传时退回按条目找任一槽位。
 */
export function getConnectedHostSlot(
  entryId: string,
  key?: string | null,
): HTMLElement | null {
  if (key) {
    const entry = entries.get(key);
    if (!entry || entry.entryId !== entryId) return null;
    return entry.homeSlot && entry.homeSlot.isConnected ? entry.homeSlot : null;
  }
  for (const entry of entries.values()) {
    if (entry.entryId === entryId && entry.homeSlot?.isConnected) {
      return entry.homeSlot;
    }
  }
  return null;
}

/** 该条目是否还有仍挂在文档里的宿主（内嵌正文 / 列表等）槽位 */
export function hasConnectedHostSlot(
  entryId: string,
  key?: string | null,
): boolean {
  return getConnectedHostSlot(entryId, key) !== null;
}

/* ------------------------------------------------------------------ */
/* 回收：关闭小窗 / 宿主卸载且不浮起时释放播放器实例                      */
/* ------------------------------------------------------------------ */

let gcTimer: ReturnType<typeof setTimeout> | null = null;

function scheduleGc(): void {
  if (gcTimer !== null) return;
  gcTimer = setTimeout(() => {
    gcTimer = null;
    runGc();
  }, 0);
}

function runGc(): void {
  const state = useVideoPlayerStore.getState();
  let changed = false;
  for (const [key, entry] of entries) {
    if (entry.ownerSlot) continue;
    const homeAlive = Boolean(entry.homeSlot && entry.homeSlot.isConnected);
    if (homeAlive) continue;
    const belongs = state.session?.entryId === entry.entryId;
    const keepForFloat =
      belongs &&
      entry.active &&
      (state.floating ||
        shouldFloatOnDetach({
          manual: state.manual,
          playing: state.playing,
          kind: state.session!.kind,
        }));
    if (keepForFloat) continue;
    entries.delete(key);
    if (activeStageKeyByEntry.get(entry.entryId) === key) {
      activeStageKeyByEntry.delete(entry.entryId);
    }
    entry.container.remove();
    changed = true;
  }
  if (changed) notify();
}

/** 仅测试使用：清空舞台注册表与图层定时器，避免用例间串扰 */
export function resetVideoStageForTests(): void {
  if (gcTimer !== null) {
    clearTimeout(gcTimer);
    gcTimer = null;
  }
  for (const entry of entries.values()) {
    entry.container.remove();
  }
  entries.clear();
  activeStageKeyByEntry.clear();
  notify();
}

// 把「当前是否有真实在播 / 暂停中的媒体实例」提供给会话 store：
// - 从小窗交回详情合并会话时，同一个 `<video>` 还在播 → 保留 playing，不误报成暂停；
// - 关闭小窗时真正把共享的 `<video>` 暂停，关闭即停。
registerLivePlayerHooks({
  isPlaying(entryId: string): boolean {
    for (const entry of entries.values()) {
      if (entry.entryId !== entryId) continue;
      const video = entry.container.querySelector("video");
      if (video && !video.paused) return true;
    }
    return false;
  },
  pause(entryId: string): void {
    for (const entry of entries.values()) {
      if (entry.entryId !== entryId) continue;
      const video = entry.container.querySelector("video");
      try {
        video?.pause();
      } catch {
        // 元素状态不可写时忽略
      }
    }
  },
});