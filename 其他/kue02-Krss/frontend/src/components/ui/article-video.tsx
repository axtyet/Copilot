import {
  Children,
  Suspense,
  isValidElement,
  lazy,
  useContext,
  useMemo,
} from "react";
import { useTranslation } from "react-i18next";
import { ArrowUpRight } from "lucide-react";
import { cn } from "@/lib/utils";
import { getProxiedImageUrl, getProxiedVideoUrl } from "@/lib/image-proxy";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import { ArticleLinkContext } from "./article-image";
import type { VideoQualityOption } from "./video-control-extras";

/**
 * 正文里的 `<video>`。播放器换成 NextFlux 同款的 Video.js 10 for React
 * （`@videojs/react`），带完整控制条（播放 / 进度 / 音量 / 全屏 / 倍速）。
 *
 * 这一层只做「地址解析 + 代理 / 鉴权」：
 * - `src` / `<source src>` / `poster` 都过一遍同一个图片 / 媒体代理
 *   （浏览器直连外站图床 / 视频在部分网络下拉不动，见 `proxy_service.go` 的 FetchMedia，
 *   代理对 Range 回 206，拖动进度条可用）；
 * - 视频地址用带 query token 的代理 URL 直连（网页与 App 均可加载），不整段 fetch 成 blob
 *   —— blob 拿不到流式/Range，拖动进度条会重新整段下载；封面图仍走 `useAuthedImageUrl`；
 * - 播放器重依赖走 `React.lazy`，没视频的文章不进首屏 chunk。
 *
 * 播放器下面按 NextFlux 的做法挂一个居中的来源药丸（hostname + ↗），外链打开原视频。
 */
interface ArticleVideoProps extends React.VideoHTMLAttributes<HTMLVideoElement> {
  src?: string;
  poster?: string;
  /** 代理请求的 Referer（如 B 站 CDN 需要 https://www.bilibili.com/）。 */
  referer?: string;
  /** 起播位置（秒），切换清晰度时用来续播。 */
  startTime?: number;
  /** 是否显示底部「来源站点」药丸；直链来自第三方 CDN 时可关掉。 */
  showSource?: boolean;
  /** 换源后自动继续播放（切换清晰度用）。 */
  autoPlay?: boolean;
  /** 控制条里的清晰度选项（原生按钮，仅多档时显示）。 */
  qualityOptions?: VideoQualityOption[];
  qualityValue?: number;
  onSelectQuality?: (qn: number) => void;
  qualityAriaLabel?: string;
  /** 控制条里的宽屏按钮。 */
  wide?: boolean;
  onToggleWide?: () => void;
  wideLabel?: string;
  exitWideLabel?: string;
  /** 用 DASH（MPD）播放：src 已是 MPD 的 blob URL，跳过图片代理与鉴权 blob 包装。 */
  dash?: boolean;
  /** 用户在播放器内手动点播（点播放键 / Enter / Space）时回调 */
  onUserTakeover?: () => void;
  /** 解析出可重载的媒体地址后回填 */
  onSourceResolved?: (src: string) => void;
}

const LazyArticleVideoPlayer = lazy(() =>
  import("./article-video-player").then((mod) => ({
    default: mod.ArticleVideoPlayer,
  })),
);

/** 只对 http(s) 原始地址给外链药丸；data: / blob: / 相对地址不给。 */
function getHttpHostname(url: string | undefined): string | undefined {
  if (!url) return undefined;
  try {
    const parsed = new URL(url);
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
      return undefined;
    }
    return parsed.hostname;
  } catch {
    return undefined;
  }
}

export function ArticleVideo({
  src,
  poster,
  referer,
  startTime,
  showSource = true,
  autoPlay,
  qualityOptions,
  qualityValue,
  onSelectQuality,
  qualityAriaLabel,
  wide,
  onToggleWide,
  wideLabel,
  exitWideLabel,
  dash,
  onUserTakeover,
  onSourceResolved,
  className,
  children,
  onTimeUpdate,
  onPlay,
  onPause,
  onEnded,
  onVolumeChange,
}: ArticleVideoProps) {
  const articleUrl = useContext(ArticleLinkContext);
  const { i18n } = useTranslation();

  // 有些源把地址写在 `<source src>` 里，`video[src]` 是空的：用第一个 source 当主地址。
  const sourceChildren = useMemo(() => {
    const list: { src: string; type?: string }[] = [];
    Children.forEach(children, (child) => {
      if (
        isValidElement<{ src?: string; type?: string }>(child) &&
        child.type === "source" &&
        child.props.src
      ) {
        list.push({ src: child.props.src, type: child.props.type });
      }
    });
    return list;
  }, [children]);

  const primarySrc = src || sourceChildren[0]?.src;

  const proxyRef = referer ?? articleUrl;
  // 不 useMemo：getProxiedVideoUrl 每次都读当前登录 token，登录态轮换后重渲染即拿到新 URL。
  const proxiedSrc = primarySrc
    ? dash
      ? primarySrc
      : getProxiedVideoUrl(primarySrc, proxyRef)
    : undefined;
  const proxiedPoster = useMemo(
    () => (poster ? getProxiedImageUrl(poster, proxyRef) : undefined),
    [poster, proxyRef],
  );

  // 视频直连用带 token 的代理地址（可流式 + Range 拖动），不整段 fetch 成 blob。
  const authedSrc = proxiedSrc;
  const authedPoster = useAuthedImageUrl(proxiedPoster);

  const locale = i18n.language?.toLowerCase().startsWith("zh")
    ? "zh-CN"
    : "en";
  const hostname = getHttpHostname(primarySrc);

  if (!primarySrc) return null;

  return (
    <div
      data-slot="article-video"
      className={cn(
        "article-media-player not-prose my-4 w-full",
        className,
      )}
    >
      <Suspense
        fallback={
          <div
            aria-hidden="true"
            className="w-full rounded-[var(--radius-lg)] bg-secondary"
            style={{ aspectRatio: "16 / 9" }}
          />
        }
      >
        {authedSrc ? (
          <LazyArticleVideoPlayer
            src={authedSrc}
            poster={authedPoster}
            locale={locale}
            startTime={startTime}
            autoPlay={autoPlay}
            onTimeUpdate={onTimeUpdate}
            onPlay={onPlay}
            onPause={onPause}
            onEnded={onEnded}
            onVolumeChange={onVolumeChange}
            qualityOptions={qualityOptions}
            qualityValue={qualityValue}
            onSelectQuality={onSelectQuality}
            qualityAriaLabel={qualityAriaLabel}
            wide={wide}
            onToggleWide={onToggleWide}
            wideLabel={wideLabel}
            exitWideLabel={exitWideLabel}
            dash={dash}
            onUserTakeover={onUserTakeover}
            onSourceResolved={onSourceResolved}
          />
        ) : (
          <div
            aria-hidden="true"
            className="w-full rounded-[var(--radius-lg)] bg-secondary"
            style={{ aspectRatio: "16 / 9" }}
          />
        )}
      </Suspense>

      {showSource && hostname && primarySrc && (
        <div className="mt-2 flex justify-center">
          <a
            href={primarySrc}
            target="_blank"
            rel="noopener noreferrer"
            className="inline-flex h-5 w-fit shrink-0 items-center justify-center gap-1 overflow-hidden rounded-md border border-transparent bg-secondary px-2 py-0.5 text-xs font-medium whitespace-nowrap text-secondary-foreground transition-colors hover:bg-secondary/80 focus-visible:border-ring focus-visible:ring-[3px]"
          >
            {hostname}
            <ArrowUpRight className="size-3 opacity-70" aria-hidden="true" />
          </a>
        </div>
      )}
    </div>
  );
}
