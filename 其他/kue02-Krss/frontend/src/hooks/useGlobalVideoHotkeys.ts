import { useEffect, useRef } from "react";
import { isPlainKey, isTypingTarget } from "@/lib/keyboard";
import { useVideoPlayerStore } from "@/stores/video-player-store";

/**
 * 全局视频快捷键：页面当前有视频在播放时，无论焦点落在哪个元素上，
 * 按 Space 切换播放 / 暂停，按 ArrowLeft / ArrowRight 快退 / 快进 10 秒
 * （步长与 Video.js 默认 seekStep 一致）。
 *
 * 背景：Video.js 皮肤自带热键绑在播放器容器的 keydown 上，焦点不在播放器内时不触发；
 * 这里在 window 捕获阶段统一接管，处理时 preventDefault + stopPropagation，
 * 避免容器 bubble 阶段的皮肤热键再次执行。
 *
 * 目标选择口径：
 * - 有在播视频：在播候选优先（不受视口限制），先保持连续控制记住的最近活跃视频，
 *   其余按非预览 / 最近起播决胜；
 * - 没有在播视频：只允许控制「之前确实播放过」的暂停视频——即全局快捷键记住的
 *   最近活跃视频，或文档捕获 `play` 事件记录过的视频，且仍在文档、可见、与视口相交；
 *   页面从未播放过的静止 `<video>` 不参与控制，Space 仍留给页面滚动。
 *
 * 边界（与仓内其他全局快捷键同一套口径）：
 * - 放行：焦点在输入框 / 可编辑区域、带 Ctrl/Cmd/Alt 修饰键、事件已被默认处理；
 *   页面存在已打开的模态层（`[aria-modal="true"]` 或 `role="dialog"`，大图灯箱 /
 *   Radix Dialog / HeroUI·RAC 弹窗 / Sheet）时不劫持，避免破坏灯箱左右切换；
 * - 有意取舍：按用户明确要求「不管焦点在任何地方」，可激活控件（按钮 / 链接 /
 *   role=button）上空格同样由全局视频快捷键接管（preventDefault 不触发控件点击）；
 *   Enter 仍照常激活控件，全局快捷键不拦截 Enter；
 * - iframe 源（YouTube / B 站 external 等）不是 DOM `<video>`，自然不在候选内；
 * - 悬停静音预览（列表卡片缩略图）若是唯一在播视频也受控，但不参与手动点播标记。
 */

/** 快进 / 快退步长（秒）。 */
const SEEK_STEP_SECONDS = 10;

/** 最近起播序号：文档捕获 `play` 事件时记录，多个在播视频按「最近开始播放」决胜。 */
let playSeq = 0;
const lastPlaySeq = new WeakMap<HTMLVideoElement, number>();

interface VideoCandidate {
  video: HTMLVideoElement;
  entryId: string | null;
  isPreview: boolean;
  playing: boolean;
  seq: number;
}

/** 视频是否仍在文档里且可见（排除已卸载 / display:none / 零尺寸占位 / inert / aria-hidden 子树）。 */
function isVisibleVideo(video: HTMLVideoElement): boolean {
  if (!video.isConnected) return false;
  if (video.closest('[inert], [aria-hidden="true"]')) return false;
  const rect = video.getBoundingClientRect();
  if (rect.width <= 0 || rect.height <= 0) return false;
  const style = window.getComputedStyle(video);
  return style.display !== "none" && style.visibility !== "hidden";
}

/** 矩形是否与当前视口相交（留 0 容差；滚出视口的暂停视频不作为回退候选）。 */
function intersectsViewport(rect: DOMRect): boolean {
  const vw = window.innerWidth;
  const vh = window.innerHeight;
  return rect.bottom > 0 && rect.top < vh && rect.right > 0 && rect.left < vw;
}

/** 悬停静音预览（列表卡片缩略图）：预览受控，但不参与手动点播标记。 */
function isPreviewVideo(video: HTMLVideoElement): boolean {
  if (video.closest('[data-testid="video-card-preview"]')) return true;
  // 补充判据：静音 + 循环 + 自动起播的内联视频（悬停预览形态）；主视频不同时满足这三项。
  return video.muted && video.loop && video.autoplay;
}

/** 解析视频所属条目 id；无法可靠归属时返回 null（不误标别的条目）。 */
function resolveEntryId(video: HTMLVideoElement): string | null {
  // 常驻舞台容器上写有 data-entry-id（registry 登记时同步）。
  const stageContainer = video.closest("[data-video-stage-container]");
  if (stageContainer instanceof HTMLElement && stageContainer.dataset.entryId) {
    return stageContainer.dataset.entryId;
  }
  // 小窗自有 `<video>`（非舞台接管路径）：归属当前会话。
  if (video.closest('[data-testid="mini-video-player"]')) {
    return useVideoPlayerStore.getState().session?.entryId ?? null;
  }
  const host = video.closest("[data-entry-id]");
  return host?.getAttribute("data-entry-id") ?? null;
}

/** 模态层选择器：Radix Dialog / HeroUI·RAC 弹窗只有 role="dialog"，没有 aria-modal。 */
const MODAL_SELECTOR = '[aria-modal="true"], [role="dialog"]';

/** 模态节点是否仍在文档里且可见（关闭退场 / display:none 的残留节点不算打开态）。 */
function isOpenModalNode(node: Element | null): boolean {
  if (!(node instanceof HTMLElement) || !node.isConnected) return false;
  const rect = node.getBoundingClientRect();
  if (rect.width <= 0 || rect.height <= 0) return false;
  const style = window.getComputedStyle(node);
  return style.display !== "none" && style.visibility !== "hidden";
}

/** 页面是否存在已打开的模态层（大图灯箱 / Dialog / Sheet 等）：模态内不劫持方向键。 */
function hasOpenModal(target: EventTarget | null): boolean {
  if (target instanceof HTMLElement && typeof target.closest === "function") {
    const modal = target.closest(MODAL_SELECTOR);
    if (isOpenModalNode(modal)) return true;
  }
  const modals = document.querySelectorAll(MODAL_SELECTOR);
  for (const modal of modals) {
    if (isOpenModalNode(modal)) return true;
  }
  return false;
}

function collectCandidates(): VideoCandidate[] {
  const list: VideoCandidate[] = [];
  document.querySelectorAll("video").forEach((node) => {
    if (!(node instanceof HTMLVideoElement)) return;
    if (!isVisibleVideo(node)) return;
    const playing = !node.paused && !node.ended;
    // 暂停回退只认「之前确实播放过」且与视口相交的视频；在播候选不受这两条限制。
    if (!playing) {
      if (!lastPlaySeq.has(node)) return;
      if (!intersectsViewport(node.getBoundingClientRect())) return;
    }
    list.push({
      video: node,
      entryId: resolveEntryId(node),
      isPreview: isPreviewVideo(node),
      playing,
      seq: lastPlaySeq.get(node) ?? 0,
    });
  });
  return list;
}

/** 排序：在播优先 > 非预览优先 > 最近起播优先。 */
function rankCandidates(a: VideoCandidate, b: VideoCandidate): number {
  if (a.playing !== b.playing) return a.playing ? -1 : 1;
  if (a.isPreview !== b.isPreview) return a.isPreview ? 1 : -1;
  return b.seq - a.seq;
}

function pickCandidate(remembered: HTMLVideoElement | null): VideoCandidate | null {
  const candidates = collectCandidates();
  if (candidates.length === 0) return null;
  const playing = candidates.filter((candidate) => candidate.playing).sort(rankCandidates);
  if (playing.length > 0) {
    // 先保持连续控制记住的最近活跃视频；不在在播候选里再按规则决胜。
    if (remembered && remembered.isConnected) {
      const rememberedHit = playing.find((candidate) => candidate.video === remembered);
      if (rememberedHit) return rememberedHit;
    }
    return playing[0] ?? null;
  }
  // 没有在播视频：候选已收紧为「之前播放过 + 在视口内」的暂停视频；
  // 记住的最近活跃视频仍满足条件时优先，便于 Space 恢复播放。
  if (remembered && remembered.isConnected) {
    const rememberedHit = candidates.find((candidate) => candidate.video === remembered);
    if (rememberedHit) return rememberedHit;
  }
  return [...candidates].sort(rankCandidates)[0] ?? null;
}

function togglePlay(candidate: VideoCandidate): void {
  const { video } = candidate;
  if (video.paused) {
    const result = video.play();
    if (result && typeof result.catch === "function") {
      result.catch(() => undefined);
    }
    // 键盘激活属于真实点播手势：归属当前会话时补记手动点播，
    // 保留「离开详情按需升小窗」的原有口径；预览 / 其他条目不误标。
    const sessionEntryId = useVideoPlayerStore.getState().session?.entryId;
    if (
      !candidate.isPreview &&
      candidate.entryId &&
      candidate.entryId === sessionEntryId
    ) {
      useVideoPlayerStore.getState().markManual(candidate.entryId);
    }
  } else {
    video.pause();
  }
}

function seekBy(candidate: VideoCandidate, delta: number): void {
  const { video } = candidate;
  const current = Number.isFinite(video.currentTime) ? video.currentTime : 0;
  let next = current + delta;
  if (Number.isFinite(video.duration) && video.duration > 0) {
    next = Math.min(next, video.duration);
  }
  next = Math.max(0, next);
  try {
    video.currentTime = next;
  } catch {
    // 元数据未就绪等情形：忽略，后续 timeupdate 会跟上。
  }
}

export function useGlobalVideoHotkeys(): void {
  const rememberedRef = useRef<HTMLVideoElement | null>(null);

  useEffect(() => {
    const recordPlay = (event: Event) => {
      const el = event.target;
      if (el instanceof HTMLVideoElement) lastPlaySeq.set(el, ++playSeq);
    };
    document.addEventListener("play", recordPlay, true);

    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented) return;
      if (isTypingTarget(event.target)) return;
      if (!isPlainKey(event)) return;
      if (
        event.key !== " " &&
        event.key !== "ArrowLeft" &&
        event.key !== "ArrowRight"
      ) {
        return;
      }
      if (hasOpenModal(event.target)) return;

      const target = pickCandidate(rememberedRef.current);
      if (!target) return;

      if (event.key === " ") {
        // 长按空格不抖动切换：只认首次按下。
        if (event.repeat) return;
        togglePlay(target);
      } else {
        seekBy(
          target,
          event.key === "ArrowRight" ? SEEK_STEP_SECONDS : -SEEK_STEP_SECONDS,
        );
      }
      rememberedRef.current = target.video;
      event.preventDefault();
      event.stopPropagation();
    };

    window.addEventListener("keydown", onKeyDown, true);
    return () => {
      document.removeEventListener("play", recordPlay, true);
      window.removeEventListener("keydown", onKeyDown, true);
    };
  }, []);
}

/** 全局挂载组件：已登录分支挂一次，任意视图、任意焦点位置都能控制当前视频。 */
export function GlobalVideoHotkeys(): null {
  useGlobalVideoHotkeys();
  return null;
}
