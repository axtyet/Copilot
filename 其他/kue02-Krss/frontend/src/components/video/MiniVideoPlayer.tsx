import {
  lazy,
  Suspense,
  useCallback,
  useEffect,
  useRef,
  useState,
} from "react";
import type {
  KeyboardEvent as ReactKeyboardEvent,
  MouseEvent as ReactMouseEvent,
  PointerEvent as ReactPointerEvent,
} from "react";
import { useTranslation } from "react-i18next";
import { useLocation } from "wouter";
import {
  ArrowDownLeft,
  ArrowDownRight,
  ArrowUpLeft,
  ArrowUpRight,
  Loader2,
  Pause,
  Play,
  X,
} from "lucide-react";
import { Button, Slider } from "@heroui/react";
import { cn } from "@/lib/utils";
import { resolveMpdBaseUrls } from "@/lib/mpd-base-url";
import { formatDuration } from "@/components/video/video-duration";
import { useIsMobile } from "@/hooks/useIsMobile";
import {
  MINI_VIDEO_MAX_WIDTH,
  MINI_VIDEO_MIN_WIDTH,
  MINI_VIDEO_VIDEO_RATIO,
  clampMiniVideoPosition,
  clampMiniVideoWidth,
  readMiniVideoLayout,
  writeMiniVideoLayout,
  type MiniVideoBounds,
  type MiniVideoPosition,
} from "@/components/video/mini-video-size";
import { useVideoPlayerStore } from "@/stores/video-player-store";
import { usePodcastPlayerStore } from "@/stores/podcast-player-store";
import { useFeedJumpBackStore } from "@/stores/feed-jump-back-store";
import { FeedAvatar } from "@/components/ui/feed-avatar";
import {
  claimMiniEntry,
  getConnectedHostSlot,
  getStageEntry,
  noteMiniStageRect,
  pickMiniStageEntry,
  prefersReducedStageMotion,
  releaseMiniEntry,
  useVideoStageStore,
} from "@/components/video/video-stage-registry";

// DASH（B 站登录后 >720P）走 Video.js 官方 dash-video；懒加载，只有 DASH 会话才把 dash.js 打进 chunk。
const LazyDashVideo = lazy(() =>
  import("@videojs/react/media/dash-video").then((mod) => ({
    default: mod.DashVideo,
  })),
);

type ResizeCorner = "tl" | "tr" | "bl" | "br";

// 四角缩放手柄：箭头各自指向所在角（↖ ↗ ↙ ↘），方向一目了然、观感统一。
const RESIZE_HANDLES: ReadonlyArray<{
  corner: ResizeCorner;
  Icon: typeof ArrowUpLeft;
  className: string;
}> = [
  {
    corner: "tl",
    Icon: ArrowUpLeft,
    className: "-left-3 -top-3",
  },
  {
    corner: "tr",
    Icon: ArrowUpRight,
    className: "-right-3 -top-3",
  },
  {
    corner: "bl",
    Icon: ArrowDownLeft,
    className: "-left-3 -bottom-3",
  },
  {
    corner: "br",
    Icon: ArrowDownRight,
    className: "-right-3 -bottom-3",
  },
];

/** 小窗与视口边缘 / 底栏 / 播客条之间的安全间距 */
const MINI_EDGE_GAP = 8;
/** 拖动超过该位移才算拖动（否则仍是点击回详情） */
const MINI_DRAG_THRESHOLD = 5;
/** 拖缩放手柄超过该位移才更新尺寸（避免手抖） */
const MINI_RESIZE_THRESHOLD = 2;
const MOBILE_TAB_BAR_FALLBACK_PX = 72;
const PODCAST_BAR_FALLBACK_PX = 76;

function parseCssLengthToPx(raw: string): number | null {
  const match = raw.trim().match(/^(-?\d*\.?\d+)(px|rem)?$/);
  if (!match) return null;
  const value = Number(match[1]);
  if (!Number.isFinite(value)) return null;
  return match[2] === "rem" ? value * 16 : value;
}

/**
 * 当前视口内小窗可占用的安全矩形（left/top/right/bottom 都是小窗边缘允许到达的坐标）：
 * - 四边各留 8px；
 * - 移动端底栏（`nav.mobile-tab-bar`）可见时，底边不超过底栏上缘；
 * - 播客迷你条在场时（桌面 / 移动），底边不超过播客条上缘。
 * 真实 DOM 拿不到布局（例如首帧、jsdom）时按 CSS 变量 / 已知高度回退。
 */
function getMiniPlayerBounds(
  isMobile: boolean,
  hasPodcastBar: boolean,
): MiniVideoBounds {
  const vw =
    typeof window !== "undefined" && window.innerWidth > 0
      ? window.innerWidth
      : 1024;
  const vh =
    typeof window !== "undefined" && window.innerHeight > 0
      ? window.innerHeight
      : 768;
  const bounds: MiniVideoBounds = {
    left: MINI_EDGE_GAP,
    top: MINI_EDGE_GAP,
    right: vw - MINI_EDGE_GAP,
    bottom: vh - MINI_EDGE_GAP,
  };
  const clampBottomByTop = (top: number) => {
    if (!Number.isFinite(top)) return;
    bounds.bottom = Math.min(bounds.bottom, top - MINI_EDGE_GAP);
  };
  const measureTop = (el: Element | null): number | null => {
    if (!el) return null;
    const rect = el.getBoundingClientRect();
    if (!rect || rect.height <= 0) return null;
    if (!Number.isFinite(rect.top) || rect.top <= 0 || rect.top >= vh) {
      return null;
    }
    return rect.top;
  };

  if (hasPodcastBar) {
    const bar =
      document.querySelector('[data-testid="mini-podcast-player"] > *') ??
      document.querySelector('[data-testid="mini-podcast-player"]');
    const top = measureTop(bar);
    clampBottomByTop(top ?? vh - PODCAST_BAR_FALLBACK_PX);
  }

  if (isMobile) {
    const nav = document.querySelector("nav.mobile-tab-bar");
    if (nav?.getAttribute("data-state") !== "hidden") {
      const top = measureTop(nav);
      if (top !== null) {
        clampBottomByTop(top);
      } else {
        let raw = "";
        try {
          raw = window
            .getComputedStyle(document.documentElement)
            .getPropertyValue("--mobile-tab-bar-h");
        } catch {
          // 取不到 CSS 变量就用默认底栏高度
        }
        clampBottomByTop(
          vh - (parseCssLengthToPx(raw) ?? MOBILE_TAB_BAR_FALLBACK_PX),
        );
      }
    }
  }

  return bounds;
}

/**
 * 全局视频悬浮小窗：详情页离开后，接管正在手动点播的视频继续播放，跟随到任意视图。
 *
 * 交互（2026-12-26 第三轮重做）：
 * - 去掉放大 / 缩小按钮；悬停小窗时四角出现对角箭头手柄，拖手柄可自由缩放宽度
 *   （高度随 16:9 画面 + 进度条 + 控制条自然变化）；触屏设备手柄常显。
 * - 拖动画面本体可移动小窗（悬停显示 `cursor: move`）；位移超过 5px 才算拖动，
 *   拖动结束抑制随后的 click，避免误触发「回详情」；轻点仍回详情。
 * - 拖动 / 缩放都限制在视口安全区内，不遮移动端底栏与播客迷你条；尺寸与位置写入
 *   localStorage（`mini-video-size.ts`），下次升起小窗沿用；窗口尺寸变化时重新夹紧。
 *
 * 层级与默认位置：桌面右下角；移动端右下角、底栏（与播客条）之上。
 *
 * 进度条：画面下方独立一行——可拖动 HeroUI Slider（填充 + 圆形滑块） + 当前 / 总时长。
 *
 * 结构约束：媒体元素、进度条、控制按钮都不在 `<button>` 内——避免非法嵌套交互元素、
 * 拖进度 / 拖小窗时误触发跳详情。回详情由「画面区轻点」与「标题按钮」两条独立路径触发。
 */
export function MiniVideoPlayer() {
  const { t } = useTranslation();
  const [location, navigate] = useLocation();
  const isMobile = useIsMobile();

  const session = useVideoPlayerStore((s) => s.session);
  const floating = useVideoPlayerStore((s) => s.floating);
  const playing = useVideoPlayerStore((s) => s.playing);
  const buffering = useVideoPlayerStore((s) => s.buffering);
  const currentTime = useVideoPlayerStore((s) => s.currentTime);
  const duration = useVideoPlayerStore((s) => s.duration);
  const reportPlay = useVideoPlayerStore((s) => s.reportPlay);
  const reportPause = useVideoPlayerStore((s) => s.reportPause);
  const reportBuffering = useVideoPlayerStore((s) => s.reportBuffering);
  const reportVolume = useVideoPlayerStore((s) => s.reportVolume);
  const muted = useVideoPlayerStore((s) => s.muted);
  const volume = useVideoPlayerStore((s) => s.volume);
  const reportTimeUpdate = useVideoPlayerStore((s) => s.reportTimeUpdate);
  const reportEnded = useVideoPlayerStore((s) => s.reportEnded);
  const close = useVideoPlayerStore((s) => s.close);

  // 播客迷你条在场时，小窗默认停在它上方并在拖动 / 缩放时把它当底部障碍物。
  const podcastTrack = usePodcastPlayerStore((s) => s.track);
  const hasPodcastBar = Boolean(podcastTrack);

  // 尺寸（宽度 px）与位置（left / top；null = 右下角默认停靠）：首次渲染读持久化值。
  const [width, setWidth] = useState(
    () => readMiniVideoLayout(window.innerWidth).width,
  );
  const [placement, setPlacement] = useState<MiniVideoPosition | null>(
    () => readMiniVideoLayout(window.innerWidth).position,
  );
  const [interacting, setInteracting] = useState<"drag" | "resize" | null>(
    null,
  );
  const cardRef = useRef<HTMLDivElement | null>(null);
  // 拖动结束后紧随其后的 click 要吞掉一次，避免把拖动当轻点跳回详情。
  const suppressClickRef = useRef(false);
  const suppressClickTimerRef = useRef<number | null>(null);
  const interactionCleanupRef = useRef<(() => void) | null>(null);

  const videoRef = useRef<HTMLVideoElement | null>(null);
  // 回调 ref 同步成 state：DashVideo 走 Suspense，节点挂载晚于首次 effect，
  // 用 state 触发续播 effect 在节点挂上时重跑一次。
  const [videoEl, setVideoEl] = useState<HTMLVideoElement | null>(null);
  const setVideoRef = useCallback((node: HTMLVideoElement | null) => {
    videoRef.current = node;
    setVideoEl(node);
  }, []);

  const sessionId = session?.entryId ?? null;
  const resumeAt = session?.resumeAt ?? 0;
  const isDash = session?.kind === "bili-dash";

  // 无缝小窗：若全局舞台里有该会话的常驻播放器实例（详情 / 正文内嵌被搬过来的同一份
  // `<video>`），小窗画面槽位直接认领它，不再自己新建媒体元素重新加载。
  const stageEntryKey = useVideoStageStore((s) =>
    session && floating ? (pickMiniStageEntry(session.entryId, s.entries)?.key ?? null) : null,
  );
  const surfaceRef = useRef<HTMLDivElement | null>(null);
  // 认领失败（如孤立单测直接 seed 会话）时退回自建媒体元素的旧路径。
  const usesStagePlayer = Boolean(stageEntryKey);

  // 认领 / 归还常驻播放器容器：挂上时搬进画面槽位（带详情 → 小窗的 FLIP 滑动），
  // 小窗关闭或卸载时停放到常驻停放层并触发回收（关闭小窗才真正释放）。
  useEffect(() => {
    const surface = surfaceRef.current;
    if (!floating || !stageEntryKey || !surface) return;
    claimMiniEntry(stageEntryKey, surface);
    return () => {
      releaseMiniEntry(stageEntryKey, surface);
    };
  }, [floating, stageEntryKey]);

  // 拖动 / 缩放后同步小窗画面矩形：点回详情时 FLIP 从当前自定义位置滑回。
  // 窗口 resize / 默认右下角停靠（没有显式 placement）时也要刷新，否则回滑起点是旧矩形。
  useEffect(() => {
    const surface = surfaceRef.current;
    if (!floating || !stageEntryKey || !surface) return;
    const syncRect = () => noteMiniStageRect(stageEntryKey, surface);
    syncRect();
    window.addEventListener("resize", syncRect);
    return () => window.removeEventListener("resize", syncRect);
  }, [floating, stageEntryKey, width, placement]);

  // 事件回调（resize 监听等）里读取最新布局 / 障碍物状态用的镜像 ref（提交后同步，不在渲染中写 ref）。
  const latestRef = useRef({ width, placement, isMobile, hasPodcastBar });
  useEffect(() => {
    latestRef.current = { width, placement, isMobile, hasPodcastBar };
  }, [width, placement, isMobile, hasPodcastBar]);

  // 卸载时清掉进行中的拖动 / 缩放监听与延迟定时器。
  useEffect(
    () => () => {
      interactionCleanupRef.current?.();
      interactionCleanupRef.current = null;
      if (suppressClickTimerRef.current !== null) {
        window.clearTimeout(suppressClickTimerRef.current);
      }
    },
    [],
  );

  // 视口尺寸变化 / 小窗升起 / 底栏或播客条出现消失时，把已保存的布局夹回安全区。
  useEffect(() => {
    if (!floating || !sessionId) return;
    const clampToViewport = () => {
      const latest = latestRef.current;
      const nextWidth = clampMiniVideoWidth(latest.width, window.innerWidth);
      if (nextWidth !== latest.width) {
        setWidth(nextWidth);
      }
      const prev = latest.placement;
      if (!prev) return;
      const rect = cardRef.current?.getBoundingClientRect();
      const chrome =
        rect && rect.height > 0
          ? Math.max(0, rect.height - rect.width * MINI_VIDEO_VIDEO_RATIO)
          : 100;
      const bounds = getMiniPlayerBounds(
        latest.isMobile,
        latest.hasPodcastBar,
      );
      const next = clampMiniVideoPosition(
        prev,
        { width: nextWidth, height: nextWidth * MINI_VIDEO_VIDEO_RATIO + chrome },
        bounds,
      );
      if (next.x !== prev.x || next.y !== prev.y) {
        setPlacement(next);
      }
    };
    clampToViewport();
    window.addEventListener("resize", clampToViewport);
    return () => window.removeEventListener("resize", clampToViewport);
  }, [floating, sessionId, isMobile, hasPodcastBar]);

  // DASH：把会话里携带的原始 MPD 文本重建为 blob URL。BaseURL 仍是站内相对路径，
  // 补上当前 origin 绝对化；会话切换 / 卸载时 revoke 旧 blob。
  const dashUrlRef = useRef<string | undefined>(undefined);
  const [dashUrl, setDashUrl] = useState<string | undefined>(undefined);
  const mpd = session?.mpd;
  useEffect(() => {
    if (usesStagePlayer || !isDash || !mpd) return;
    const xml = resolveMpdBaseUrls(mpd, window.location.origin);
    const url = URL.createObjectURL(
      new Blob([xml], { type: "application/dash+xml" }),
    );
    dashUrlRef.current = url;
    // blob 是随会话创建/撤销的外部资源，URL 必须进 state 喂给媒体元素
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setDashUrl(url);
    return () => {
      if (dashUrlRef.current) {
        URL.revokeObjectURL(dashUrlRef.current);
        dashUrlRef.current = undefined;
      }
    };
  }, [usesStagePlayer, isDash, mpd, sessionId]);

  // 小窗升起 / 切换会话：回到记录的续播位置并继续播放。
  useEffect(() => {
    if (usesStagePlayer || !floating || !sessionId) return;
    const video = videoRef.current;
    if (!video) return;
    const start = () => {
      if (resumeAt > 0) {
        try {
          video.currentTime = resumeAt;
        } catch {
          // 元数据未到：忽略，timeupdate 会跟上来
        }
      }
      const result = video.play();
      if (result && typeof result.catch === "function") {
        result.catch(() => {
          // 自动播放被拒：保持暂停态，等用户在小窗点播放
        });
      }
    };
    if (video.readyState >= 1) start();
    else video.addEventListener("loadedmetadata", start, { once: true });
    return () => {
      video.removeEventListener("loadedmetadata", start);
    };
  }, [usesStagePlayer, floating, sessionId, resumeAt, videoEl]);

  // 继承详情播放器的静音态 / 音量：节点挂上或切换会话后应用一次；小窗自身改动由
  // onVolumeChange 回写 store，避免接管后音量 / 静音与详情不一致。
  useEffect(() => {
    if (usesStagePlayer) return;
    const video = videoRef.current;
    if (!video) return;
    try {
      video.muted = muted;
      video.volume = volume;
    } catch {
      // 元素状态暂不可写时静默忽略
    }
  }, [usesStagePlayer, videoEl, sessionId, muted, volume]);

  const openDetail = useCallback(() => {
    if (!session) return;
    // 优先回到会话携带的来源路由（文章 / 社交 / 推荐 / 通知 / 收藏等）；
    // 缺省兜底到视频视图详情页。已经在目标路由时不重复压历史。
    const targetHref =
      session.returnHref ?? `/all/${session.entryId}?type=video`;
    if (location !== targetHref) {
      navigate(targetHref);
    }
    // 宿主槽位仍在场（正文内嵌被滚出 / 列表卡片未卸载）：同一路由点回不会重新挂载，
    // 直接把小窗交回宿主槽位——容器从当前位置滑回正文，播放器实例不重载。
    // 按「条目 + 小窗认领的槽位键」精确找宿主，避免交回同条目另一个不相关槽位。
    const slot = getConnectedHostSlot(session.entryId, stageEntryKey);
    if (!slot) return;
    const finish = () => {
      const state = useVideoPlayerStore.getState();
      // 等待滚动期间可能已换会话 / 关闭小窗：只在仍是同一条目且仍浮起时交回，
      // 避免迟到的 scrollend / 超时把新会话误 handBack。
      if (!state.floating || state.session?.entryId !== session.entryId) return;
      state.handBackToHost(session.entryId);
    };
    const rect = slot.getBoundingClientRect();
    // 无布局信息（jsdom / 未排版）时不做滚动等待，直接交回。
    if (rect.width <= 0 || rect.height <= 0) {
      finish();
      return;
    }
    const viewportH =
      window.innerHeight || document.documentElement.clientHeight || 0;
    const inViewport = () => {
      const next = slot.getBoundingClientRect();
      return (
        next.width > 0 &&
        next.height > 0 &&
        next.bottom > 0 &&
        next.top < viewportH
      );
    };
    if (inViewport()) {
      finish();
      return;
    }
    // 宿主槽位滚出视口：先滚回视口中央再进行回滑 FLIP，避免小窗消失后视频在屏外播放。
    // smooth 滚动是异步的，等滚动结束（scrollend 或兜底超时）再量最终槽位矩形。
    const reduceMotion = prefersReducedStageMotion();
    slot.scrollIntoView?.({
      block: "center",
      inline: "nearest",
      behavior: reduceMotion ? "auto" : "smooth",
    });
    if (inViewport() || reduceMotion) {
      finish();
      return;
    }
    let settled = false;
    let timer: number | null = null;
    const settle = () => {
      if (settled) return;
      settled = true;
      window.removeEventListener("scrollend", settle, true);
      if (timer !== null) window.clearTimeout(timer);
      finish();
    };
    window.addEventListener("scrollend", settle, true);
    timer = window.setTimeout(settle, 450);
  }, [location, navigate, session, stageEntryKey]);

  const suppressNextClick = useCallback(() => {
    suppressClickRef.current = true;
    if (suppressClickTimerRef.current !== null) {
      window.clearTimeout(suppressClickTimerRef.current);
    }
    suppressClickTimerRef.current = window.setTimeout(() => {
      suppressClickRef.current = false;
      suppressClickTimerRef.current = null;
    }, 350);
  }, []);

  /** 拖动画面本体：位移 > 5px 才进入拖动并更新位置；松手持久化；拖动过则吞掉随后的 click。 */
  const beginDrag = useCallback(
    (event: ReactPointerEvent<HTMLDivElement>) => {
      if (event.pointerType === "mouse" && event.button !== 0) return;
      if (interactionCleanupRef.current) return;
      const card = cardRef.current;
      const rect = card?.getBoundingClientRect();
      if (!rect) return;
      // 新手势开始：清掉上一次拖动残留的 click 抑制，保证这次轻点能正常回详情。
      suppressClickRef.current = false;
      try {
        event.currentTarget.setPointerCapture(event.pointerId);
      } catch {
        // jsdom / 不支持指针捕获的环境：靠 window 监听兜底
      }

      const pointerId = event.pointerId;
      const startX = event.clientX;
      const startY = event.clientY;
      const startPlacement: MiniVideoPosition = {
        x: rect.left,
        y: rect.top,
      };
      const size = { width: rect.width, height: rect.height };
      let moved = false;
      let latest: MiniVideoPosition = startPlacement;

      const handleMove = (ev: PointerEvent) => {
        if (ev.pointerId !== pointerId) return;
        const dx = ev.clientX - startX;
        const dy = ev.clientY - startY;
        if (!moved && Math.hypot(dx, dy) < MINI_DRAG_THRESHOLD) return;
        if (!moved) {
          moved = true;
          setInteracting("drag");
        }
        const bounds = getMiniPlayerBounds(
          latestRef.current.isMobile,
          latestRef.current.hasPodcastBar,
        );
        latest = clampMiniVideoPosition(
          { x: startPlacement.x + dx, y: startPlacement.y + dy },
          size,
          bounds,
        );
        setPlacement(latest);
      };

      const cleanup = () => {
        window.removeEventListener("pointermove", handleMove);
        window.removeEventListener("pointerup", finish);
        window.removeEventListener("pointercancel", finish);
        if (interactionCleanupRef.current === cleanup) {
          interactionCleanupRef.current = null;
        }
      };

      const finish = (ev: PointerEvent) => {
        if (ev.pointerId !== pointerId) return;
        cleanup();
        if (moved) {
          suppressNextClick();
          writeMiniVideoLayout({
            width: clampMiniVideoWidth(size.width, window.innerWidth),
            position: latest,
          });
        }
        setInteracting(null);
      };

      interactionCleanupRef.current = cleanup;
      window.addEventListener("pointermove", handleMove);
      window.addEventListener("pointerup", finish);
      window.addEventListener("pointercancel", finish);
    },
    [suppressNextClick],
  );

  /** 拖角手柄缩放：对角（对边）锚定不动，宽度按水平位移变化，高度随 16:9 自然变化并受安全区约束。 */
  const beginResize = useCallback(
    (corner: ResizeCorner, event: ReactPointerEvent<HTMLButtonElement>) => {
      if (event.pointerType === "mouse" && event.button !== 0) return;
      // 手柄在卡片内、不在画面区里；仍阻止冒泡避免未来外层加手势时误触。
      event.stopPropagation();
      if (interactionCleanupRef.current) return;
      const card = cardRef.current;
      const rect = card?.getBoundingClientRect();
      if (!rect) return;
      try {
        event.currentTarget.setPointerCapture(event.pointerId);
      } catch {
        // jsdom / 不支持指针捕获的环境：靠 window 监听兜底
      }

      const pointerId = event.pointerId;
      const startX = event.clientX;
      const startY = event.clientY;
      const startWidth = rect.width || latestRef.current.width;
      const chrome = Math.max(
        0,
        rect.height - startWidth * MINI_VIDEO_VIDEO_RATIO,
      );
      const startLeft = rect.left;
      const startTop = rect.top;
      const startRight = rect.right;
      const startBottom = rect.bottom;
      const rightAnchored = corner === "tl" || corner === "bl";
      const bottomAnchored = corner === "tl" || corner === "tr";

      let moved = false;
      let latestWidth = Math.round(startWidth);
      let latestPlacement: MiniVideoPosition = {
        x: Math.round(startLeft),
        y: Math.round(startTop),
      };

      const handleMove = (ev: PointerEvent) => {
        if (ev.pointerId !== pointerId) return;
        const dx = ev.clientX - startX;
        const dy = ev.clientY - startY;
        if (!moved && Math.hypot(dx, dy) < MINI_RESIZE_THRESHOLD) return;
        if (!moved) {
          moved = true;
          setInteracting("resize");
        }
        const bounds = getMiniPlayerBounds(
          latestRef.current.isMobile,
          latestRef.current.hasPodcastBar,
        );
        const horizontalRoom = rightAnchored
          ? startRight - bounds.left
          : bounds.right - startLeft;
        const verticalRoom = bottomAnchored
          ? startBottom - bounds.top
          : bounds.bottom - startTop;
        const maxWidthByHeight =
          (verticalRoom - chrome) / MINI_VIDEO_VIDEO_RATIO;
        const maxAllowed = Math.max(
          MINI_VIDEO_MIN_WIDTH,
          Math.min(
            MINI_VIDEO_MAX_WIDTH,
            window.innerWidth - 16,
            horizontalRoom,
            maxWidthByHeight,
          ),
        );
        const desired = rightAnchored ? startWidth - dx : startWidth + dx;
        const nextWidth = Math.round(
          Math.max(
            MINI_VIDEO_MIN_WIDTH,
            Math.min(maxAllowed, Number.isFinite(desired) ? desired : startWidth),
          ),
        );
        const nextHeight = nextWidth * MINI_VIDEO_VIDEO_RATIO + chrome;
        const nextX = rightAnchored ? startRight - nextWidth : startLeft;
        const nextY = bottomAnchored ? startBottom - nextHeight : startTop;
        latestWidth = nextWidth;
        latestPlacement = clampMiniVideoPosition(
          { x: nextX, y: nextY },
          { width: nextWidth, height: nextHeight },
          bounds,
        );
        setWidth(nextWidth);
        setPlacement(latestPlacement);
      };

      const cleanup = () => {
        window.removeEventListener("pointermove", handleMove);
        window.removeEventListener("pointerup", finish);
        window.removeEventListener("pointercancel", finish);
        if (interactionCleanupRef.current === cleanup) {
          interactionCleanupRef.current = null;
        }
      };

      const finish = (ev: PointerEvent) => {
        if (ev.pointerId !== pointerId) return;
        cleanup();
        if (moved) {
          writeMiniVideoLayout({
            width: latestWidth,
            position: latestPlacement,
          });
        }
        setInteracting(null);
      };

      interactionCleanupRef.current = cleanup;
      window.addEventListener("pointermove", handleMove);
      window.addEventListener("pointerup", finish);
      window.addEventListener("pointercancel", finish);
    },
    [],
  );

  if (!session || !floating) return null;

  const totalDuration = duration > 0 ? duration : 0;
  const max = totalDuration > 0 ? totalDuration : 1;
  const value = Math.max(0, Math.min(currentTime, max));

  const handleSurfaceClick = () => {
    if (suppressClickRef.current) {
      suppressClickRef.current = false;
      return;
    }
    openDetail();
  };

  // 键盘回详情只认 Enter：Space 由全局视频快捷键接管（播放 / 暂停当前视频），
  // 不再触发「Space 回详情」；全局捕获监听会先于本容器的 React onKeyDown 截住空格。
  const handleOpenKeyDown = (event: ReactKeyboardEvent) => {
    if (event.key === "Enter") {
      event.preventDefault();
      openDetail();
    }
  };

  /** 取当前受控的媒体元素：无缝舞台下是搬进小窗的常驻播放器里的那个 <video>。 */
  const getSessionVideo = (): HTMLVideoElement | null => {
    if (stageEntryKey) {
      const entry = getStageEntry(stageEntryKey);
      const video = entry?.container.querySelector("video");
      if (video) return video;
    }
    return videoRef.current;
  };

  const handleToggle = () => {
    const video = getSessionVideo();
    if (!video) return;
    if (video.paused) {
      const result = video.play();
      if (result && typeof result.catch === "function") result.catch(() => {});
    } else {
      video.pause();
    }
  };

  const handleSeek = (seconds: number) => {
    const video = getSessionVideo();
    if (!video) return;
    const target = Math.max(
      0,
      Math.min(seconds, totalDuration > 0 ? totalDuration : seconds),
    );
    try {
      video.currentTime = target;
    } catch {
      return;
    }
    reportTimeUpdate(target, totalDuration, session.entryId);
  };

  const feedTitle = session.feedTitle;
  const showFeedRow = Boolean(feedTitle || session.feedIconPath);
  // 只有 iconPath、订阅名尚未补到（冷启 feeds 未到等）时，tooltip / aria-label 用通用文案兜底。
  const feedJumpTitle = feedTitle
    ? t("entry.view_feed", { name: feedTitle })
    : t("entry.view_feed_generic");
  const handleFeedClick = (event: ReactMouseEvent) => {
    event.stopPropagation();
    event.preventDefault();
    if (!session.feedId) return;
    useFeedJumpBackStore.getState().jumpToFeed?.(session.feedId);
  };

  // 小窗就是当前浮起会话本身：上报时带上会话 entryId，与 store 的条目门控对齐。
  const miniEntryId = session.entryId;
  const mediaEvents = {
    onPlay: () => reportPlay(miniEntryId),
    onPause: () => reportPause(miniEntryId),
    onWaiting: () => reportBuffering(true, miniEntryId),
    onPlaying: () => reportBuffering(false, miniEntryId),
    onTimeUpdate: (event: { currentTarget: HTMLVideoElement }) =>
      reportTimeUpdate(
        event.currentTarget.currentTime,
        event.currentTarget.duration,
        miniEntryId,
      ),
    onVolumeChange: (event: { currentTarget: HTMLVideoElement }) =>
      reportVolume(
        event.currentTarget.muted,
        event.currentTarget.volume,
        miniEntryId,
      ),
    onEnded: () => reportEnded(miniEntryId),
  };

  return (
    <div
      data-testid="mini-video-player"
      data-mini-interacting={interacting ?? undefined}
      className={cn(
        "pointer-events-none fixed z-50 flex flex-col gap-1.5",
        // 未拖动过：默认停靠右下角。移动端在底栏之上；桌面端收在正文区右下角。
        placement === null && [
          "right-2 bottom-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom)+0.5rem)] md:bottom-2 md:right-2",
          hasPodcastBar &&
            "bottom-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom)+4.75rem)] md:bottom-[5rem]",
        ],
      )}
      style={
        placement
          ? { left: `${placement.x}px`, top: `${placement.y}px` }
          : undefined
      }
    >
      <div
        ref={cardRef}
        data-testid="mini-video-card"
        data-mini-width={width}
        data-mini-resizable="true"
        data-no-pull
        style={{ width: `${width}px` }}
        className={cn(
          "group pointer-events-auto relative max-w-[calc(100vw-1rem)] rounded-xl border border-border/60 bg-card shadow-nf",
        )}
      >
        {/* 四角缩放手柄：悬停 / 触屏常显；对角箭头，拖手柄不触发回详情 */}
        {RESIZE_HANDLES.map(({ corner, Icon, className }) => (
          <button
            key={corner}
            type="button"
            aria-label={t("video.mini_resize")}
            title={t("video.mini_resize")}
            data-testid={`mini-video-resize-${corner}`}
            onPointerDown={(event) => beginResize(corner, event)}
            onClick={(event) => event.stopPropagation()}
            className={cn(
              "absolute z-20 flex size-7 cursor-pointer touch-none items-center justify-center opacity-0 transition-opacity duration-150 focus-visible:opacity-100 group-hover:opacity-100 [@media(hover:none)]:opacity-100",
              interacting !== null && "opacity-100",
              className,
            )}
          >
            <span className="pointer-events-none flex size-5 items-center justify-center rounded-full bg-black/60 text-white shadow-sm backdrop-blur-sm">
              <Icon className="size-3.5" strokeWidth={2.25} />
            </span>
          </button>
        ))}

        {/* 内容裁圆角：媒体画面 / 进度条 / 控制条；手柄在外层卡片边角，不占按钮区域 */}
        <div className="overflow-hidden rounded-xl">
        {/* 画面区：纯 div（非 button），轻点回详情、拖动移动小窗；媒体元素与进度条都不在任何按钮内 */}
        <div
          ref={surfaceRef}
          role="button"
          tabIndex={0}
          data-testid="mini-video-drag-surface"
          data-video-stage-mini=""
          onClick={handleSurfaceClick}
          onKeyDown={handleOpenKeyDown}
          onPointerDown={beginDrag}
          onDragStart={(event) => event.preventDefault()}
          title={t("video.mini_drag")}
          aria-label={t("video.mini_open_detail")}
          className={cn(
            "relative block aspect-video w-full touch-none select-none bg-black",
            interacting === "drag" ? "cursor-grabbing" : "cursor-move",
          )}
        >
          {usesStagePlayer ? null : isDash ? (
            <Suspense fallback={null}>
              <LazyDashVideo
                ref={setVideoRef}
                src={dashUrl}
                poster={session.poster}
                playsInline
                preload="auto"
                {...mediaEvents}
                className="size-full object-contain"
              />
            </Suspense>
          ) : (
            <video
              ref={setVideoRef}
              src={session.src}
              poster={session.poster}
              playsInline
              preload="auto"
              draggable={false}
              {...mediaEvents}
              className="pointer-events-none size-full object-contain"
            />
          )}
        </div>

        {/* 进度条 + 时间：画面下方独立一行，不叠在画面上；可拖动、键盘可达 */}
        <div
          className="relative z-30 px-2 pt-1.5"
          onPointerDown={(event) => event.stopPropagation()}
          onClick={(event) => event.stopPropagation()}
        >
          <Slider
            className="min-w-0 gap-0"
            style={{ gridTemplateRows: "0 auto" }}
            minValue={0}
            maxValue={max}
            step={1}
            value={value}
            aria-label={t("video.mini_progress")}
            onChange={(next) => {
              const seconds = Array.isArray(next) ? next[0] : next;
              if (typeof seconds === "number") handleSeek(seconds);
            }}
          >
            <Slider.Track className="h-6 border-x-0 bg-transparent sm:h-5">
              <span
                aria-hidden="true"
                className="pointer-events-none absolute inset-x-0 top-1/2 h-1.5 -translate-y-1/2 rounded-full bg-secondary"
              />
              <Slider.Fill className="top-1/2 h-1.5 -translate-y-1/2 rounded-full bg-primary" />
              <Slider.Thumb className="top-1/2 size-4 rounded-full border-2 border-primary bg-background shadow-[0_1px_3px_rgba(0,0,0,0.2)] [&::after]:hidden sm:size-3.5" />
            </Slider.Track>
          </Slider>
          <div className="mt-0.5 flex items-center justify-between text-[11px] leading-none tabular-nums text-muted-foreground">
            <span data-testid="mini-video-current-time">
              {formatDuration(currentTime) ?? "0:00"}
            </span>
            <span data-testid="mini-video-total-time">
              {totalDuration > 0
                ? (formatDuration(totalDuration) ?? "--:--")
                : "--:--"}
            </span>
          </div>
        </div>

        {/* 底部控制条 */}
        <div className="relative z-30 flex items-center gap-1 px-2 py-1.5">
          <Button
            isIconOnly
            size="sm"
            variant="primary"
            aria-label={playing ? t("video.mini_pause") : t("video.mini_play")}
            className="size-9 shrink-0 rounded-full sm:size-8"
            onPress={handleToggle}
            onPointerDown={(event) => event.stopPropagation()}
          >
            {buffering && playing ? (
              <Loader2 className="size-4 animate-spin motion-reduce:animate-none" />
            ) : playing ? (
              <Pause className="size-4 fill-current" />
            ) : (
              <Play className="size-4 fill-current" />
            )}
          </Button>

          {/* 标题行：标题按钮回详情；来源行（图标 + 订阅名）点「前往订阅」，键盘可达 */}
          <div className="flex min-w-0 flex-1 flex-col leading-tight text-left">
            <button
              type="button"
              onClick={openDetail}
              onKeyDown={handleOpenKeyDown}
              title={t("video.mini_open_detail")}
              className="min-w-0 text-left"
            >
              <span className="block truncate text-xs font-medium text-foreground">
                {session.title}
              </span>
            </button>
            {showFeedRow ? (
              <button
                type="button"
                data-testid="mini-video-feed"
                onClick={handleFeedClick}
                onPointerDown={(event) => event.stopPropagation()}
                title={feedJumpTitle}
                aria-label={feedJumpTitle}
                disabled={!session.feedId}
                className="mt-0.5 flex min-w-0 cursor-pointer items-center gap-1 text-left text-[10px] text-muted-foreground transition-colors hover:text-foreground disabled:cursor-default"
              >
                <FeedAvatar
                  key={session.feedIconPath ?? "none"}
                  iconPath={session.feedIconPath}
                  size={12}
                  rounded="square"
                  className="size-3 shrink-0 opacity-80"
                />
                <span className="truncate">{feedTitle}</span>
              </button>
            ) : null}
          </div>

          <Button
            isIconOnly
            size="sm"
            variant="ghost"
            aria-label={t("video.mini_close")}
            className="size-9 shrink-0 rounded-full text-muted-foreground sm:size-8"
            onPress={close}
            onPointerDown={(event) => event.stopPropagation()}
          >
            <X className="size-4" />
          </Button>
        </div>
        </div>
      </div>
    </div>
  );
}