import "@videojs/react/video/skin.css";
import { Video, VideoPlayer, VideoSkin } from "@videojs/react/video";
import { I18nProvider } from "@videojs/react/i18n";
import { lazy, Suspense, useCallback, useEffect, useRef, useState } from "react";
import type { CSSProperties, ReactEventHandler } from "react";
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
 * 交互口径（2026-12-26 调整）：
 * - 正文 / 详情内嵌播放器**不做鼠标悬停自动预览**，只保留显式点击播放；
 *   悬停静音预览只保留在列表卡片缩略图（`VideoCard`）上，两边互不干扰。
 *   悬停预览与手动点播/暂停的接管时序容易互相打架（移入自动起播会清手动标记、
 *   暂停后重入又自动起播、预览中拖进度/音量回退状态错乱），详情里取消后状态机只剩
 *   「暂停 / 播放」两态，手动点播走统一的 `onUserTakeover` 回调。
 * - 预载分级：离屏 `none`、进视口 `metadata`。不会自动整包下载——`preload` 语义
 *   靠可回退的 `useInViewNow`，不是「滚过一次就永远 auto」。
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
  /** 静音态 / 音量变化时上报（供小窗接管时继承） */
  onVolumeChange?: ReactEventHandler<HTMLVideoElement>;
  /** 用户在播放器内手动点播（点播放键 / Enter / Space）时回调；暂停态才算点播 */
  onUserTakeover?: () => void;
  /** 解析出可重载的媒体地址（currentSrc）后回填 */
  onSourceResolved?: (src: string) => void;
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
  onVolumeChange,
  onUserTakeover,
  onSourceResolved,
  dash,
}: ArticleVideoPlayerProps) {
  const { ref: containerRef, inView } = useInViewNow<HTMLDivElement>(
    PRELOAD_ROOT_MARGIN,
  );
  const videoRef = useRef<HTMLVideoElement | null>(null);
  // 元素挂载时机：plain <Video> 提交后 ref 即挂上；DASH 走 React.lazy Suspense，
  // chunk 加载完才挂载。用回调 ref 把当前节点同步成 state，让续播 / 起播 effect
  // 在节点首次挂上时重跑一次，闭合「effect 当次 videoRef 为空、之后不再重试」的缺口。
  const [videoEl, setVideoEl] = useState<HTMLVideoElement | null>(null);
  const setVideoRef = useCallback((node: HTMLVideoElement | null) => {
    videoRef.current = node;
    setVideoEl(node);
  }, []);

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
  }, [src, startTime, videoEl]);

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
  }, [src, autoPlay, dashReady, videoEl]);

  // 最新回调镜像：document 级捕获监听用 [] 依赖闭包，读 ref 避免拿到旧 props。
  const callbacksRef = useRef({ onUserTakeover, onSourceResolved });
  useEffect(() => {
    callbacksRef.current = { onUserTakeover, onSourceResolved };
  });

  // 解析出 currentSrc 后回填给上层（小窗续播需要可重载的地址）。
  useEffect(() => {
    const video = videoRef.current;
    if (!video) return;
    const report = () => {
      const src = video.currentSrc;
      if (src) callbacksRef.current.onSourceResolved?.(src);
    };
    video.addEventListener("loadedmetadata", report);
    video.addEventListener("play", report);
    return () => {
      video.removeEventListener("loadedmetadata", report);
      video.removeEventListener("play", report);
    };
  }, [src, videoEl]);

  // 预载分级：进视口 metadata → 离屏 none。悬停不再升 auto、也不自动起播。
  const preload = inView ? "metadata" : "none";

  // 手动点播判定：只在「暂停态点播放键」时回调 `onUserTakeover`（标记手动点播，
  // 供离开详情时决定是否升起小窗）。鼠标 / 触摸走 document 捕获的 `pointerdown`
  // （Video.js 的 PlayButton 是原生 toggle，capture 阶段能先读到点击前的 paused）；
  // 键盘激活走 Enter keydown / Space keyup（原生 button 不会产生 pointerdown）。
  // 在播时按播放键是暂停，不记手动；拖进度 / 调音量 / 移入移出都不碰手动标记。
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
    const markManualIfPaused = (event: Event): boolean => {
      if (!isPlayButton(event)) return false;
      const video = videoRef.current;
      if (!video?.paused) return false;
      callbacksRef.current.onUserTakeover?.();
      return true;
    };
    const onPointerDown = (event: PointerEvent) => {
      markManualIfPaused(event);
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== "Enter") return;
      markManualIfPaused(event);
    };
    const onKeyUp = (event: KeyboardEvent) => {
      if (event.key !== " ") return;
      markManualIfPaused(event);
    };
    document.addEventListener("pointerdown", onPointerDown, true);
    document.addEventListener("keydown", onKeyDown, true);
    document.addEventListener("keyup", onKeyUp, true);
    return () => {
      document.removeEventListener("pointerdown", onPointerDown, true);
      document.removeEventListener("keydown", onKeyDown, true);
      document.removeEventListener("keyup", onKeyUp, true);
    };
  }, []);

  return (
    <div
      ref={containerRef}
      data-slot="article-video-player"
      className="w-full"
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
                  ref={setVideoRef}
                  src={src}
                  poster={poster}
                  playsInline
                  preload={preload}
                  onTimeUpdate={onTimeUpdate}
                  onPlay={onPlay}
                  onPause={onPause}
                  onEnded={onEnded}
                  onVolumeChange={onVolumeChange}
                />
              </Suspense>
            ) : (
              <Video
                ref={setVideoRef}
                src={src}
                poster={poster}
                playsInline
                preload={preload}
                onTimeUpdate={onTimeUpdate}
                onPlay={onPlay}
                onPause={onPause}
                onEnded={onEnded}
                onVolumeChange={onVolumeChange}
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
