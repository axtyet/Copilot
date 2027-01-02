import {
  Children,
  Suspense,
  useCallback,
  useEffect,
  isValidElement,
  lazy,
  useContext,
  useMemo,
  useRef,
  type ReactEventHandler,
} from "react";
import { useTranslation } from "react-i18next";
import { ArrowUpRight } from "lucide-react";
import { cn } from "@/lib/utils";
import { getProxiedImageUrl, getProxiedVideoUrl } from "@/lib/image-proxy";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import { ArticleLinkContext } from "./article-image";
import {
  useEntryVideoHost,
  type EntryVideoHost,
} from "./entry-video-context";
import { useEmbeddedVideoHost } from "@/components/video/use-embedded-video-host";
import { useVideoPlayerStore, type VideoSourceKind } from "@/stores/video-player-store";
import { VideoStageSlot } from "@/components/video/video-stage";
import {
  useVideoStageAvailable,
  useVideoStageSlotApi,
} from "@/components/video/video-stage-hooks";
import {
  activateStageEntry,
  getActiveStageKey,
  getStageEntry,
  useVideoStageStore,
} from "@/components/video/video-stage-registry";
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
 *
 * 无缝小窗（2026-12-27）：真正的播放器子树包在 `<VideoStageSlot>` 里交给全局
 * `VideoStageProvider` 常驻渲染，详情 / 小窗切换只搬容器 DOM，不卸载 `<video>`、
 * 不重设 src；孤立渲染（无舞台 / 单测）退回原来的内联渲染。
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
  /** 显式指定会话条目 id（视频详情页 VideoDetail 使用）；不传则取 EntryVideoContext 宿主条目。 */
  entryId?: string;
  /** 内部使用：外层（如 BiliNativePlayer）已经被舞台槽位托管时，内层不再另建槽位。 */
  persist?: boolean;
  /** 内部使用：所属舞台槽位 key（供内嵌宿主感知「宿主槽位是否还在场」）。 */
  stageSlotKey?: string;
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

function collectSourceChildren(children: React.ReactNode) {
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
}

export function ArticleVideo(props: ArticleVideoProps) {
  const articleUrl = useContext(ArticleLinkContext);
  const host = useEntryVideoHost();
  const stageAvailable = useVideoStageAvailable();
  const {
    src,
    dash,
    className,
    persist = true,
    entryId: entryIdProp,
    stageSlotKey,
  } = props;

  const sourceChildren = useMemo(
    () => collectSourceChildren(props.children),
    [props.children],
  );
  const primarySrc = src || sourceChildren[0]?.src;
  const entryId = entryIdProp ?? host?.entry.id ?? null;

  const useStage =
    stageAvailable && persist && Boolean(entryId) && Boolean(primarySrc);
  if (!useStage || !entryId || !primarySrc) {
    return (
      <ArticleVideoBody
        {...props}
        host={host}
        articleUrl={articleUrl}
        stageSlotKey={stageSlotKey}
      />
    );
  }

  // 槽位键区分宿主角色：详情面板（显式 entryId）、详情正文内嵌（host.detail）与
  // 列表卡片内嵌各占一槽，同一条目在卡片与详情同时挂载时不互相抢占；
  // 同一角色下的恢复挂载仍沿用同一个键，才能接回常驻播放器实例。
  const role = entryIdProp
    ? "detail"
    : host?.detail === true
      ? "embed-detail"
      : "embed-card";
  const slotKey = `video:${role}:${entryId}:${dash ? "dash" : primarySrc}`;

  return (
    <VideoStageSlot
      slotKey={slotKey}
      entryId={entryId}
      dataSlot="article-video"
      className={cn("article-media-player not-prose my-4 w-full", className)}
    >
      <ArticleVideoBody
        {...props}
        host={host}
        articleUrl={articleUrl}
        stageSlotKey={slotKey}
        embeddedInStage
      />
    </VideoStageSlot>
  );
}

type ArticleVideoBodyProps = ArticleVideoProps & {
  host: EntryVideoHost | null;
  articleUrl: string | undefined;
  embeddedInStage?: boolean;
};

function ArticleVideoBody({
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
  entryId: entryIdProp,
  className,
  children,
  onTimeUpdate,
  onPlay,
  onPause,
  onEnded,
  onVolumeChange,
  onWaiting,
  onPlaying,
  host,
  articleUrl,
  embeddedInStage,
  stageSlotKey,
}: ArticleVideoBodyProps) {
  const { i18n } = useTranslation();

  // 有些源把地址写在 `<source src>` 里，`video[src]` 是空的：用第一个 source 当主地址。
  const sourceChildren = useMemo(
    () => collectSourceChildren(children),
    [children],
  );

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

  // 非视频视图宿主（列表卡片 / 正文 / 社交 / 推荐 / 通知 / 收藏）：接入全局小窗 store。
  // 视频详情 VideoDetail 不提供宿主 Context，这里为 null，只做纯展示。
  const hostEntryId = host?.entry.id;
  const entryId = entryIdProp ?? hostEntryId ?? null;
  const kind: VideoSourceKind = dash ? "bili-dash" : "direct";
  const containerRef = useRef<HTMLDivElement | null>(null);
  const stageSlotApi = useVideoStageSlotApi();

  // 滚回原位置自动归位要观察「稳定的宿主槽位」：舞台模式下播放器容器会被搬进小窗，
  // 只有槽位还留在列表/正文原位（搬走后由 :empty 占位撑住 16:9）。
  const getVisibilityTarget = useCallback((): HTMLElement | null => {
    if (stageSlotApi) return stageSlotApi.getHostSlot();
    return containerRef.current;
  }, [stageSlotApi]);

  // 宿主槽位是否仍在场（正文 / 列表内嵌被路由卸载时为 false）：
  // 常驻舞台下组件本身不会随宿主卸载，靠这个信号触发 detachEmbed / 恢复时 attachEmbed。
  const hostConnected = useVideoStageStore((s) => {
    if (!stageSlotKey) return true;
    const entry = s.entries.find((e) => e.key === stageSlotKey);
    return entry ? Boolean(entry.homeSlot) : true;
  });

  // 当前实例是否正由小窗槽位接管（同一舞台条目被搬进了小窗画面，含 FLIP 飞行中）。
  // 定义在 hook 之前：暂停兜底也要把它当成「小窗接管中」，不能误暂停共享 <video>。
  const isMiniOwnedByStage = useCallback((): boolean => {
    if (!stageSlotKey) return false;
    const entry = getStageEntry(stageSlotKey);
    if (!entry) return false;
    return entry.ownerKind === "mini";
  }, [stageSlotKey]);

  const hostBinding = useEmbeddedVideoHost({
    host,
    kind,
    src: proxiedSrc,
    poster: proxiedPoster,
    referer,
    containerRef,
    hostConnected,
    isMiniOwned: isMiniOwnedByStage,
    getVisibilityTarget,
  });

  // 最新闭包镜像：会话归属可能在 play 懒登记之后才翻转为 self，事件回调必须在发生时
  // 实时取当前绑定，不能用挂载期 / 渲染期闭包里的旧值。
  const hostRef = useRef<EntryVideoHost | null>(host);
  const bindingRef = useRef(hostBinding);
  const localManualRef = useRef(false);
  const localPlayingRef = useRef(false);
  useEffect(() => {
    hostRef.current = host;
    bindingRef.current = hostBinding;
  });

  // 同一条目可能同时挂载多个舞台实例（列表卡片 embed-card / 详情正文 embed-detail /
  // 详情面板 detail）：播放 / 点播时标记本实例为该条目当前活跃实例，并暂停同条目
  // 其他正在播放的实例；事件归属也按「当前活跃实例 key」门控，避免两个 <video> 同时
  // 出声或旧实例的 pause/timeupdate 覆盖新实例。
  const markStageActive = () => {
    if (stageSlotKey) activateStageEntry(stageSlotKey);
  };

  // 事件发生时实时判定归属：只有当前条目就是全局会话归属方，且舞台里活跃的也是本实例
  // （或尚未记录活跃实例）时，才把播放 / 进度 / 音量等事件写进全局 store。
  const resolveOwner = (): string | null => {
    const current = hostRef.current;
    if (!current || !bindingRef.current.isSelf) return null;
    if (stageSlotKey) {
      const activeKey = getActiveStageKey(current.entry.id);
      if (activeKey && activeKey !== stageSlotKey) return null;
    }
    return current.entry.id;
  };

  const isOwnedByMiniStage = isMiniOwnedByStage;

  // 本次本地 `<video>` 起播是否与既有会话冲突：
  // - 同条目小窗正浮起：内嵌卡片要点回让位，旧小窗交回内嵌；
  // - 异条目处于活跃 / 浮起态：顶替旧会话（关闭旧小窗）。
  // 详情自动续播 / 应用自身触发的 play（floating=false 且无其他活跃会话）不在此列，
  // 不得误触接管。
  const conflictingSession = (): { conflicting: boolean; entryId: string | null } => {
    const current = hostRef.current?.entry.id ?? null;
    if (!current) return { conflicting: false, entryId: null };
    const state = useVideoPlayerStore.getState();
    const sessionEntryId = state.session?.entryId ?? null;
    if (!sessionEntryId) return { conflicting: false, entryId: current };
    if (sessionEntryId === current) {
      const activeKey = stageSlotKey ? getActiveStageKey(current) : null;
      const otherInstancePlaying =
        Boolean(stageSlotKey && activeKey && activeKey !== stageSlotKey) &&
        state.playing;
      return {
        conflicting:
          (state.floating && !isOwnedByMiniStage()) ||
          otherInstancePlaying,
        entryId: current,
      };
    }
    const active =
      state.manual || state.playing || state.floating || state.detailOpen;
    return { conflicting: active, entryId: current };
  };

  // 小窗交回宿主续播：优先用 store 记录的位置，其次外层传入的 startTime。
  const resumeAt = hostBinding.resumeAt;
  const effectiveStartTime = resumeAt > 0 ? resumeAt : startTime;
  // 自动播放只跟随显式 autoPlay；续播位置（resumeAt）不强制起播。
  // 例外：详情宿主（第三栏正文 / 社交详情，非列表卡片）从小窗点回时，定位到记录进度并
  // 自动续播；列表宿主即使有续播位置也不做无手势自动播放。
  const effectiveAutoPlay =
    autoPlay || (resumeAt > 0 && host?.detail === true);

  const handlePlay: ReactEventHandler<HTMLVideoElement> = (event) => {
    localPlayingRef.current = true;
    const { conflicting, entryId: conflictEntryId } = conflictingSession();
    if (conflicting && conflictEntryId) {
      // 任何本地起播路径（点画面 click-to-toggle / 控制条播放钮 / 键盘激活）在冲突态都要
      // 先接管旧会话：同条目另一实例让位 / 小窗让位、异条目顶替并关闭旧小窗（manual=true），
      // 再按 store 实时归属补报 manual + playing。takeover 后 React 尚未重渲染，
      // bindingRef.isSelf 可能仍是旧 false，不能走 resolveOwner() 把上报丢掉。
      localManualRef.current = true;
      markStageActive();
      hostBinding.takeover();
      const after = useVideoPlayerStore.getState();
      if (after.session?.entryId === conflictEntryId) {
        markStageActive();
        useVideoPlayerStore.getState().markManual(conflictEntryId);
        useVideoPlayerStore.getState().reportPlay(conflictEntryId);
      }
      onPlay?.(event);
      return;
    }
    markStageActive();
    const owner = resolveOwner();
    if (owner) useVideoPlayerStore.getState().reportPlay(owner);
    onPlay?.(event);
  };
  const handlePause: ReactEventHandler<HTMLVideoElement> = (event) => {
    const owner = resolveOwner();
    if (owner) useVideoPlayerStore.getState().reportPause(owner);
    onPause?.(event);
  };
  const handleTimeUpdate: ReactEventHandler<HTMLVideoElement> = (event) => {
    const owner = resolveOwner();
    if (owner) {
      if (stageSlotKey && !getActiveStageKey(owner)) markStageActive();
      useVideoPlayerStore
        .getState()
        .reportTimeUpdate(
          event.currentTarget.currentTime,
          event.currentTarget.duration,
          owner,
        );
    }
    onTimeUpdate?.(event);
  };
  const handleVolumeChange: ReactEventHandler<HTMLVideoElement> = (event) => {
    const owner = resolveOwner();
    if (owner) {
      useVideoPlayerStore
        .getState()
        .reportVolume(
          event.currentTarget.muted,
          event.currentTarget.volume,
          owner,
        );
    }
    onVolumeChange?.(event);
  };
  const handleEnded: ReactEventHandler<HTMLVideoElement> = (event) => {
    const owner = resolveOwner();
    if (owner) useVideoPlayerStore.getState().reportEnded(owner);
    onEnded?.(event);
  };
  // 缓冲态上报：详情宿主不传 onWaiting/onPlaying 回调，这里统一按归属写入 store
  // （小窗共享同一实例后，缓冲旋转图标要继续准确）。
  const reportBufferingFor = (buffering: boolean) => {
    const owner = resolveOwner();
    if (owner) {
      useVideoPlayerStore.getState().reportBuffering(buffering, owner);
      return;
    }
    if (!hostRef.current && entryId) {
      const state = useVideoPlayerStore.getState();
      if (state.session?.entryId === entryId) {
        state.reportBuffering(buffering);
      }
    }
  };
  const handleWaiting: ReactEventHandler<HTMLVideoElement> = (event) => {
    reportBufferingFor(true);
    onWaiting?.(event);
  };
  const handlePlaying: ReactEventHandler<HTMLVideoElement> = (event) => {
    reportBufferingFor(false);
    onPlaying?.(event);
  };
  const handleTakeover = () => {
    localManualRef.current = true;
    // 显式点播本实例：立即仲裁为活跃实例并暂停同条目其他正在播放的实例。
    markStageActive();
    const owner = resolveOwner();
    const store = useVideoPlayerStore.getState();
    // 同条目小窗正浮起接管时：点回内嵌卡片也要走让位接管（mini 关闭、交回内嵌并
    // 保留 manual + 续播位置）。否则同条目恒为 owner，让位分支不可达 → 双实例双播。
    const yieldsToFloatingMini =
      owner !== null &&
      store.floating &&
      store.session?.entryId === owner &&
      !isOwnedByMiniStage();
    if (owner && !yieldsToFloatingMini) {
      useVideoPlayerStore.getState().markManual(owner);
    } else if (hostRef.current) {
      // 本条未登记 / 被异条目活跃会话挡住 / 同条目小窗浮起：显式点播接管旧会话，
      // 避免双声与屏外续播。
      hostBinding.takeover();
    }
    onUserTakeover?.();
  };
  const handleSourceResolved = (resolved: string) => {
    const owner = resolveOwner();
    if (owner) useVideoPlayerStore.getState().setSource(resolved, owner);
    onSourceResolved?.(resolved);
  };

  // 懒登记兜底：本地点播 / 起播发生在会话登记之前时，归属翻转为 self 后立即补报
  // manual / playing，避免登记丢失导致滚出视口不升小窗。
  const prevIsSelfRef = useRef(hostBinding.isSelf);
  useEffect(() => {
    if (hostBinding.isSelf && !prevIsSelfRef.current) {
      const owner = hostRef.current?.entry.id;
      if (owner) {
        if (localManualRef.current) useVideoPlayerStore.getState().markManual(owner);
        if (localPlayingRef.current) useVideoPlayerStore.getState().reportPlay(owner);
      }
    }
    prevIsSelfRef.current = hostBinding.isSelf;
  }, [hostBinding.isSelf]);

  // 条目切换时清掉本地点播 / 在播记录，避免旧条目的标记带到新条目。
  useEffect(() => {
    localManualRef.current = false;
    localPlayingRef.current = false;
  }, [hostEntryId]);

  if (!primarySrc) return null;

  return (
    <div
      ref={containerRef}
      data-slot={embeddedInStage ? undefined : "article-video"}
      data-entry-id={entryId ?? undefined}
      className={
        embeddedInStage
          ? "w-full"
          : cn("article-media-player not-prose my-4 w-full", className)
      }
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
            startTime={effectiveStartTime}
            autoPlay={effectiveAutoPlay}
            onTimeUpdate={handleTimeUpdate}
            onPlay={handlePlay}
            onPause={handlePause}
            onEnded={handleEnded}
            onVolumeChange={handleVolumeChange}
            onWaiting={handleWaiting}
            onPlaying={handlePlaying}
            qualityOptions={qualityOptions}
            qualityValue={qualityValue}
            onSelectQuality={onSelectQuality}
            qualityAriaLabel={qualityAriaLabel}
            wide={wide}
            onToggleWide={onToggleWide}
            wideLabel={wideLabel}
            exitWideLabel={exitWideLabel}
            dash={dash}
            onUserTakeover={handleTakeover}
            onSourceResolved={handleSourceResolved}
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
        <div data-article-video-source className="mt-2 flex justify-center">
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