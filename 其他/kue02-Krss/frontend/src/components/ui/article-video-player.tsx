import "@videojs/react/video/skin.css";
import { Video, VideoPlayer, VideoSkin } from "@videojs/react/video";
import { I18nProvider } from "@videojs/react/i18n";
import { lazy, Suspense, useCallback, useEffect, useRef, useState } from "react";
import type {
  CSSProperties,
  MouseEvent as ReactMouseEvent,
  PointerEvent as ReactPointerEvent,
  ReactEventHandler,
} from "react";
import { useInViewNow } from "@/hooks/useInViewNow";
import { VideoControlExtras } from "./video-control-extras";
import type { VideoQualityOption } from "./video-control-extras";

// DASH（1080P 需要）走 Video.js 官方的 dash-video 组件，内部用 dash.js + MSE 播分离音视频轨。
// 懒加载：只有真正用到 DASH 的 B 站视频才把 dash.js 打进 chunk。
const LazyDashVideo = lazy(() =>
  import("@videojs/react/media/dash-video").then((mod) => ({
    default: mod.DashVideo,
  })),
);

/**
 * 正文视频播放器（Video.js 10 for React，与 NextFlux 同一套）。
 *
 * 这一层专门隔离 `@videojs/react` 的重依赖：`article-video.tsx` 用 `React.lazy`
 * 懒加载本模块，没有视频的文章不会把播放器打进首屏 chunk。
 *
 * 皮肤参数照抄 NextFlux 的 `VideoJsPlayer.jsx`：全宽、16 / 9、强调色走主题
 * `--accent`、圆角走 `--radius-lg`。`--media-*` 是 Video.js 皮肤自己的变量，
 * 见 `@videojs/react/video/skin.css`（`--media-video-border-radius` 默认 28px）。
 *
 * 悬停预览（2026-11 回归修复）：
 * - 鼠标悬停 → 静音就地播放；移开 → 回到预览前的位置（起始在封面就回封面，
 *   起始在中途就还原到那个时刻），只有「用户接管后正在有声播放」才保留。
 * - 预载分级：离屏 `none`、进视口 `metadata`、悬停才 `auto`。鼠标不动、不悬停时
 *   不会有任何视频持续下载——`preload` 语义靠可回退的 `useInViewNow`，不是
 *   「滚过一次就永远 auto」。
 */
export interface ArticleVideoPlayerProps {
  /** 已经过代理（App 构建下还是带鉴权的 blob URL）的可播放地址 */
  src: string;
  /** 已经过代理（/ 鉴权 blob）的封面地址 */
  poster?: string;
  /** 语言包：'zh-CN' | 'en'，交给播放器翻译控件 aria-label / tooltip */
  locale: string;
  /** 起播位置（秒），切换清晰度时续播。 */
  startTime?: number;
  /** 换源后自动继续播放。 */
  autoPlay?: boolean;
  onTimeUpdate?: ReactEventHandler<HTMLVideoElement>;
  onPlay?: ReactEventHandler<HTMLVideoElement>;
  onPause?: ReactEventHandler<HTMLVideoElement>;
  onEnded?: ReactEventHandler<HTMLVideoElement>;
  qualityOptions?: VideoQualityOption[];
  qualityValue?: number;
  onSelectQuality?: (qn: number) => void;
  qualityAriaLabel?: string;
  wide?: boolean;
  onToggleWide?: () => void;
  wideLabel?: string;
  exitWideLabel?: string;
  /** 用 DASH（MPEG-DASH/MPD）播放：src 为 MPD 的 blob URL，交给 dash-video 组件。 */
  dash?: boolean;
}

const skinStyle = {
  width: "100%",
  aspectRatio: "16 / 9",
  "--media-accent-color": "var(--accent-ink)",
  "--media-accent-text-color": "var(--accent-ink-foreground)",
  "--media-border-radius": "var(--radius-lg)",
} as CSSProperties;

/** 离视口多远算「进入视口」开始预载 metadata。视频远大于图片，只给一小圈。 */
const PRELOAD_ROOT_MARGIN = "200px";

/**
 * 视为「还在封面」的容差。预览开始时 `currentTime` 在这以内，就算是从封面起的；
 * 移开时归零让皮肤 Poster 重新出现。超过它说明用户之前看到一半，移开时还原位置。
 */
const COVER_EPSILON = 0.25;

/**
 * 悬停多久才算「真的想在这条视频上停留」。
 *
 * 指针扫过（鼠标划过、快速移动）时 `pointerenter` 会瞬间触发；若立刻
 * `preload=auto` + `play()`，浏览器马上按 Range 拉流，而 `pointerleave` 后
 * 已发出的下载**不会取消**——扫过 10 条视频就是 10 段无效流量叠加。
 * 所以先等一小段：期间保持 `metadata`，超时才升级 `auto` 并起播。
 * 正常悬停（通常远大于 120ms）几乎感觉不到延迟，扫过则完全不拉流。
 */
const HOVER_DELAY_MS = 120;

/** `matchMedia` 在 jsdom / 极老浏览器里不存在，统一走 fallback，避免测试与老环境直接崩。 */
function mediaMatches(query: string, fallback: boolean): boolean {
  if (typeof window === "undefined") return fallback;
  const matchMedia = window.matchMedia;
  if (typeof matchMedia !== "function") return fallback;
  return matchMedia.call(window, query).matches;
}

/** 只有真正带指针悬停的设备才做悬停预览（触摸屏 `pointerType === "touch"` 直接排除）。 */
function canHoverPreview(): boolean {
  return (
    mediaMatches("(hover: hover) and (pointer: fine)", true) &&
    !mediaMatches("(prefers-reduced-motion: reduce)", false)
  );
}

function isHoverPointer(pointerType: string): boolean {
  // 空字符串来自合成事件 / 老浏览器，按鼠标处理
  return pointerType === "" || pointerType === "mouse";
}

/** 一次悬停预览的会话状态。`null` = 没在预览。 */
interface PreviewSession {
  /** 进入预览前的播放位置，用来在移开时还原（封面 → 0；中途 → 原位置） */
  startTime: number;
  /** 进入预览前的静音状态，移开时还原 */
  wasMuted: boolean;
  /** 用户在预览期间是否主动改变了播放状态 / 位置（暂停、拖动进度等） */
  userTookOver: boolean;
  /** 取消起播重试并摘掉事件监听 */
  stop: () => void;
}

/**
 * 静音起播，返回取消函数。
 *
 * `play()` 的 rejection 必须当场吞掉：自动播放策略、还没缓冲够都会拒，
 * 拒了就在 `canplay` 时补一次，仍失败就静默放弃（不留 unhandled rejection、不卡 UI）。
 *
 * 同时挂 `pause` / `seeking` / `seeked` 监听：这些事件只会在**用户主动暂停或
 * 拖动进度**时出现，命中即标记 `userTookOver`。
 *
 * 「用户点播放」不靠 `play` 事件判定（我们自己那次静音起播也会触发它，用标志位区分会
 * 和事件时序赛跑）；改由外层容器监听点击落在播放键（`.media-play-button`）上，这是
 * 100% 的用户手势，不会误判。命中即接管并打开声音。
 */
function startMutedPreview(
  video: HTMLVideoElement,
  session: PreviewSession,
): () => void {
  let cancelled = false;

  const markUserAction = () => {
    session.userTookOver = true;
  };
  video.addEventListener("pause", markUserAction);
  video.addEventListener("seeking", markUserAction);
  video.addEventListener("seeked", markUserAction);

  const retry = () => {
    if (cancelled) return;
    const result = video.play();
    if (result && typeof result.catch === "function") result.catch(() => {});
  };

  const play = () => {
    if (cancelled) return;
    const result = video.play();
    if (result && typeof result.catch === "function") {
      result.catch(() => {
        // 已经有足够数据还失败，说明是被策略拒了，补播也没用
        if (cancelled || video.readyState >= 3) return;
        video.addEventListener("canplay", retry, { once: true });
      });
    }
  };

  play();

  return () => {
    cancelled = true;
    video.removeEventListener("canplay", retry);
    video.removeEventListener("pause", markUserAction);
    video.removeEventListener("seeking", markUserAction);
    video.removeEventListener("seeked", markUserAction);
  };
}

export function ArticleVideoPlayer({
  src,
  qualityOptions,
  qualityValue,
  onSelectQuality,
  qualityAriaLabel,
  wide,
  onToggleWide,
  wideLabel,
  exitWideLabel,
  poster,
  locale,
  startTime,
  autoPlay,
  onTimeUpdate,
  onPlay,
  onPause,
  onEnded,
  dash,
}: ArticleVideoPlayerProps) {
  const { ref: containerRef, inView } = useInViewNow<HTMLDivElement>(
    PRELOAD_ROOT_MARGIN,
  );
  const videoRef = useRef<HTMLVideoElement | null>(null);

  // 切清晰度后视频源会换，给播放器一个续播起点（只在有值时设置一次）。
  useEffect(() => {
    const video = videoRef.current;
    if (!video || !startTime || startTime <= 0) return;
    const seek = () => {
      if (Number.isFinite(video.duration) && startTime < video.duration) {
        video.currentTime = startTime;
      }
    };
    if (video.readyState >= 1) seek();
    video.addEventListener("loadedmetadata", seek);
    return () => video.removeEventListener("loadedmetadata", seek);
  }, [src, startTime]);

  // 换源后续播：浏览器会拦截无手势的非静音自动播放。
  // 先按原静音状态尝试起播；被拒就静音起播（保证不暂停），
  // 之后再尝试恢复声音——但只在文档已有用户激活时恢复，因为
  // 对「静音自动起播」的视频直接取消静音会让 Chromium 立刻把它暂停。
  // DASH 组件首次挂载会发生 React.lazy suspend，父组件 effect 当次拿不到 <video>；
  // 预加载一次模块并在就绪后触发重渲染，让下面的续播 effect 依赖 dashReady 重跑。
  const [dashReady, setDashReady] = useState(false);
  useEffect(() => {
    if (!dash || dashReady) return;
    let alive = true;
    import("@videojs/react/media/dash-video")
      .then(() => {
        if (alive) setDashReady(true);
      })
      .catch(() => {});
    return () => {
      alive = false;
    };
  }, [dash, dashReady]);

  useEffect(() => {
    const video = videoRef.current;
    if (!video || !autoPlay) return;
    let cancelled = false;
    const resumeMuted = () => {
      if (cancelled) return;
      video.muted = true;
      const p = video.play();
      if (p && typeof p.catch === "function") p.catch(() => {});
    };
    const tryRestoreSound = () => {
      if (cancelled || !video.muted || video.paused) return;
      const ua = (
        navigator as Navigator & {
          userActivation?: { hasBeenActive?: boolean };
        }
      ).userActivation;
      // 没有用户激活就保持静音继续播，等用户下一次点击再恢复声音。
      if (ua && ua.hasBeenActive === false) return;
      video.muted = false;
      // 取消静音仍可能被策略暂停：真发生了就退回静音并继续播，绝不留在暂停态。
      window.setTimeout(() => {
        if (cancelled) return;
        if (video.paused) {
          video.muted = true;
          const p = video.play();
          if (p && typeof p.catch === "function") p.catch(() => {});
        }
      }, 250);
    };
    // started 只表示「已成功起播」；play() 被拒时不置位，留给事件/定时器重试。
    let started = false;
    let kickTimer: number | null = null;
    const start = () => {
      if (cancelled || started) return;
      const wasMuted = video.muted;
      const play = video.play();
      if (play && typeof play.catch === "function") {
        play
          .then(() => {
            started = true;
            if (!wasMuted) window.setTimeout(tryRestoreSound, 350);
          })
          .catch(() => {
            if (cancelled) return;
            resumeMuted();
            if (!wasMuted) window.setTimeout(tryRestoreSound, 350);
          });
      } else {
        started = true;
        if (!wasMuted) window.setTimeout(tryRestoreSound, 350);
      }
    };
    // 事件与定时器兜底先注册，再立即尝试一次（play() 自身驱动加载）。
    const retryIfPaused = () => {
      if (!cancelled && !started && video.paused) start();
    };
    video.addEventListener("canplay", start);
    video.addEventListener("loadeddata", start);
    kickTimer = window.setTimeout(retryIfPaused, 800);
    start();
    return () => {
      cancelled = true;
      if (kickTimer !== null) window.clearTimeout(kickTimer);
      video.removeEventListener("canplay", start);
      video.removeEventListener("loadeddata", start);
    };
  }, [src, autoPlay, dashReady]);

  const sessionRef = useRef<PreviewSession | null>(null);
  // 预览转有声的 pointerdown 已接管；紧随其后的 click 要拦掉 Video.js 的 toggle。
  const suppressPlayClickRef = useRef(false);
  const [hovering, setHovering] = useState(false);

  // 预载分级：悬停 auto → 进视口 metadata → 离屏 none。鼠标不动就不会下载。
  const preload = hovering ? "auto" : inView ? "metadata" : "none";

  const handlePointerEnter = useCallback(
    (event: ReactPointerEvent<HTMLDivElement>) => {
      if (!isHoverPointer(event.pointerType)) return;
      if (sessionRef.current) return;
      if (!canHoverPreview()) return;

      const video = videoRef.current;
      // 正在播放（可能是有声的、用户自己在看）时不插手。
      // 暂停状态即使看到中途（currentTime > 0）也允许预览——不再把「看过一段」
      // 当成永久不能预览的理由。
      if (!video || !video.paused) return;

      const session: PreviewSession = {
        startTime: video.currentTime,
        wasMuted: video.muted,
        userTookOver: false,
        stop: () => {},
      };

      // 延迟到「确认停留」才升级 auto + 起播：期间保持 metadata，扫过不拉流。
      let delayTimer: ReturnType<typeof setTimeout> | null = null;
      let cancelPreview: (() => void) | null = null;
      session.stop = () => {
        if (delayTimer !== null) {
          clearTimeout(delayTimer);
          delayTimer = null;
        }
        if (cancelPreview) {
          cancelPreview();
          cancelPreview = null;
        }
      };
      sessionRef.current = session;

      delayTimer = setTimeout(() => {
        delayTimer = null;
        // 这 120ms 内已经移开（或换了别的会话）就什么都不做
        if (sessionRef.current !== session) return;
        const target = videoRef.current;
        if (!target) return;
        // 先静音再 play：不静音的自动播放会被浏览器策略直接拒掉
        target.muted = true;
        setHovering(true);
        cancelPreview = startMutedPreview(target, session);
      }, HOVER_DELAY_MS);
    },
    [],
  );

  // 在 document 捕获阶段拦「预览中按下播放键」：Video.js 的播放键可能是原生监听，
  // React 的捕获未必抢在它前面，所以这里用原生捕获并在 pointerdown 就完成接管；
  // 紧接着的 click 也在此拦一次，避免 toggle 把刚接管的播放又暂停。
  useEffect(() => {
    const isPlayButton = (event: Event): boolean => {
      const path = event.composedPath ? event.composedPath() : [];
      return path.some(
        (node) =>
          node instanceof Element &&
          typeof node.classList?.contains === "function" &&
          node.classList.contains("media-play-button"),
      );
    };
    const onPointerDown = (event: PointerEvent) => {
      // 任何新的按下都先清掉旧的拦截标记；只有下面确认是「预览静音播放中按播放键」才重新置位。
      suppressPlayClickRef.current = false;
      if (!isPlayButton(event)) return;
      const session = sessionRef.current;
      const video = videoRef.current;
      if (!session || !video || video.paused || !video.muted) return;
      event.preventDefault();
      event.stopPropagation();
      event.stopImmediatePropagation();
      suppressPlayClickRef.current = true;
      session.userTookOver = true;
      session.wasMuted = false;
      video.muted = false;
      const result = video.play();
      if (result && typeof result.catch === "function") result.catch(() => {});
    };
    const onClick = (event: MouseEvent) => {
      if (!suppressPlayClickRef.current) return;
      const onPlayButton = isPlayButton(event);
      // 无论这次 click 落点如何都复位，避免 pointerdown 后没落到按钮导致标记残留。
      suppressPlayClickRef.current = false;
      if (!onPlayButton) return;
      event.preventDefault();
      event.stopPropagation();
      event.stopImmediatePropagation();
    };
    // 指针取消（拖动离开、触摸打断）不会触发 click，主动复位。
    const onPointerCancel = () => {
      suppressPlayClickRef.current = false;
    };
    document.addEventListener("pointerdown", onPointerDown, true);
    document.addEventListener("click", onClick, true);
    document.addEventListener("pointercancel", onPointerCancel, true);
    return () => {
      document.removeEventListener("pointerdown", onPointerDown, true);
      document.removeEventListener("click", onClick, true);
      document.removeEventListener("pointercancel", onPointerCancel, true);
    };
  }, []);

  // 指针在预览（静音自动播放）状态下按下播放键：要在 Video.js 的 toggle 之前接管，
  // 否则它先 pause、取消静音又被策略暂停，最终停在暂停态。
  const handleSurfacePointerDownCapture = useCallback(
    (event: ReactPointerEvent<HTMLDivElement>) => {
      const target = event.target as Element | null;
      if (!target || !target.closest(".media-play-button")) return;
      const session = sessionRef.current;
      const video = videoRef.current;
      if (!session || !video || video.paused || !video.muted) return;
      event.preventDefault();
      event.stopPropagation();
      const native = event.nativeEvent as Event & {
        stopImmediatePropagation?: () => void;
      };
      native.stopImmediatePropagation?.();
      suppressPlayClickRef.current = true;
      session.userTookOver = true;
      session.wasMuted = false;
      video.muted = false;
      const result = video.play();
      if (result && typeof result.catch === "function") result.catch(() => {});
    },
    [],
  );

  // 用户点了播放键（大播放键/控制条播放键）：这次是真·用户接管，别再被移开暂停。
  // 用点击播放键判定而不是 `play` 事件，避免和自己那次静音自动起播的事件赛跑。
  //
  // 用 capture 而不是冒泡：Video.js 的 PlayButton 是 **toggle** —— 悬停预览时视频正在
  // 静音播放，点一下它会先 `pause()`。capture 阶段能先读到「点击前是否在播」，据此判断
  // 这是「把预览转成有声播放」还是「用户主动暂停」：
  //   · 点击前在播且静音（预览中）→ 接管 + 开声音，并等 toggle 的 pause 之后再补一次 play，
  //     保证点完继续有声播放、移开也不回封面；
  //   · 点击前在播且有声音 → 用户在按暂停，什么都不做，别把它又拉起来。
  const handleSurfaceClickCapture = useCallback(
    (event: ReactMouseEvent<HTMLDivElement>) => {
      const target = event.target as Element | null;
      if (!target || !target.closest(".media-play-button")) return;
      const session = sessionRef.current;
      const video = videoRef.current;
      if (!session || !video) return;
      if (suppressPlayClickRef.current) {
        // pointerdown 已完成预览转有声接管，这里只负责拦掉 PlayButton 的 toggle。
        suppressPlayClickRef.current = false;
        event.preventDefault();
        event.stopPropagation();
        const native = event.nativeEvent as Event & {
          stopImmediatePropagation?: () => void;
        };
        native.stopImmediatePropagation?.();
        return;
      }
      const wasPreviewPlaying = !video.paused && video.muted;
      session.userTookOver = true;
      if (wasPreviewPlaying) {
        // 预览正在静音播放时点播放键：直接接管为有声播放。
        // 必须拦掉 Video.js PlayButton 的 toggle，否则它先 pause、我们再补 play
        // 的时序会被「取消静音即被策略暂停」打断，最终停在暂停态（用户报的 bug）。
        event.preventDefault();
        event.stopPropagation();
        const native = event.nativeEvent as Event & {
          stopImmediatePropagation?: () => void;
        };
        native.stopImmediatePropagation?.();
        video.muted = false;
        // 用户接管后别再按「预览前是否静音」还原，否则移开又被静音。
        session.wasMuted = false;
        const result = video.play();
        if (result && typeof result.catch === "function") result.catch(() => {});
        return;
      }
      if (video.muted) {
        video.muted = false;
        session.wasMuted = false;
      }
    },
    [],
  );

  const handlePointerLeave = useCallback(() => {
    const session = sessionRef.current;
    if (!session) return;
    sessionRef.current = null;
    // 先摘监听再动 video：否则下面自己的 pause()/写 currentTime 会被记成用户操作
    session.stop();
    setHovering(false);

    const video = videoRef.current;
    if (!video) return;

    // 用户主动点了播放（接管）后正在播放 → 鼠标移开也不暂停、不回封面。
    // 只看 `userTookOver && 在播`，不再要求 `!muted`：点播放时我们已把声音打开，
    // 但仍以「用户是否接管」为准，避免因静音态判断把用户的播放又暂停掉（用户报的 bug）。
    if (session.userTookOver && !video.paused) return;

    // 其余一律回到「预览前的位置」：起始在封面 → 归零让皮肤 Poster 重新出现；
    // 起始在中途（用户之前看到一半）→ 还原到那一刻，不丢进度。
    // 先写 currentTime 再 pause 是有意的：暂停事件会重新同步 playback.started，
    // 此刻 currentTime 已归位，started 才能正确变回 false（封面才回来）。
    // 不走 store.seek()：它先 await loadedmetadata，元数据没到会挂住。
    const backToCover = session.startTime <= COVER_EPSILON;
    try {
      video.currentTime = backToCover ? 0 : session.startTime;
    } catch {
      // 极短的悬停里元数据可能还没到：写不进去就算了，下面的 pause 仍会同步状态
    }
    video.pause();
    video.muted = session.wasMuted;
  }, []);

  return (
    <div
      ref={containerRef}
      data-slot="article-video-player"
      className="w-full"
      onPointerEnter={handlePointerEnter}
      onPointerLeave={handlePointerLeave}
      onPointerDownCapture={handleSurfacePointerDownCapture}
      onClickCapture={handleSurfaceClickCapture}
    >
      <I18nProvider locale={locale}>
        {/* poster 同时给 Player（皮肤的 Poster 用）和 Video（原生海报兜底）：
            Video.js 的 metadata feature 只从 player config 取海报，`<Video poster>`
            只影响原生 `<video>`，皮肤 Poster 拿不到。 */}
        <VideoPlayer poster={poster}>
          <VideoSkin className="article-video-skin" style={skinStyle}>
            {dash ? (
              <Suspense fallback={null}>
                <LazyDashVideo
                  ref={videoRef}
                  src={src}
                  poster={poster}
                  playsInline
                  preload={preload}
                  onTimeUpdate={onTimeUpdate}
                  onPlay={onPlay}
                  onPause={onPause}
                  onEnded={onEnded}
                />
              </Suspense>
            ) : (
              <Video
                ref={videoRef}
                src={src}
                poster={poster}
                playsInline
                preload={preload}
                onTimeUpdate={onTimeUpdate}
                onPlay={onPlay}
                onPause={onPause}
                onEnded={onEnded}
                // 与 NextFlux 一致：不显示原生控件，用皮肤自带控制条
              />
            )}
          </VideoSkin>
        </VideoPlayer>
      </I18nProvider>
      <VideoControlExtras
        hostRef={containerRef}
        qualityOptions={qualityOptions}
        qualityValue={qualityValue}
        onSelectQuality={onSelectQuality}
        qualityAriaLabel={qualityAriaLabel}
        wide={wide}
        onToggleWide={onToggleWide}
        wideLabel={wideLabel}
        exitWideLabel={exitWideLabel}
      />
    </div>
  );
}
