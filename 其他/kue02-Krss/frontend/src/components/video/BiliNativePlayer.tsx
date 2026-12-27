import { useCallback, useEffect, useRef, useState } from "react";
import type { SyntheticEvent } from "react";
import { useTranslation } from "react-i18next";
import { request } from "@/api";
import { onPluginSettingsChanged } from "@/plugins/settingsEvents";
import { ArticleVideo } from "@/components/ui/article-video";
import {
  useEntryVideoHost,
  type EntryVideoHost,
} from "@/components/ui/entry-video-context";
import { cn } from "@/lib/utils";
import { resolveMpdBaseUrls } from "@/lib/mpd-base-url";
import { useVideoPlayerStore } from "@/stores/video-player-store";
import { VideoStageSlot } from "@/components/video/video-stage";
import {
  useVideoStageAvailable,
} from "@/components/video/video-stage-hooks";

interface BilibiliQualityOption {
  qn: number;
  label: string;
}

interface BilibiliPlayResponse {
  url: string;
  quality: number;
  qualityLabel: string;
  options: BilibiliQualityOption[];
  cid: number;
  cookieUsed: boolean;
  /** DASH 模式：mpd 为后端合成好的单档 MPD 文本（BaseURL 仍是站内相对路径）。 */
  dash?: boolean;
  mpd?: string;
}

interface BiliNativePlayerProps {
  entryUrl: string;
  feedId?: string | number;
  /** 显式会话条目 id（视频详情页视频使用）；不传则取 EntryVideoContext 宿主条目。 */
  entryId?: string;
  poster?: string;
  className?: string;
  wide?: boolean;
  onToggleWide?: () => void;
  /** 视频真正播放结束（播放器 ended）时通知宿主，用于「播完自动标已读」。 */
  onEnded?: () => void;
  /** 起播位置（秒）：从小窗交回详情合并时续播。 */
  startTime?: number;
  /** 挂载后是否自动继续播放（合并回详情时为 true）。 */
  autoPlay?: boolean;
  onTimeUpdate?: (event: SyntheticEvent<HTMLVideoElement>) => void;
  onPlay?: () => void;
  onPause?: () => void;
  /** 静音态 / 音量变化时上报 */
  onVolumeChange?: (event: SyntheticEvent<HTMLVideoElement>) => void;
  /** 用户在播放器内手动点播（点播放键 / Enter / Space）时回调 */
  onUserTakeover?: () => void;
  /** DASH 加载成功后回填原始 MPD 文本（小窗据此重建 blob URL） */
  onDashResolved?: (mpd: string) => void;
  /** 解析出可重载的媒体地址后回填 */
  onSourceResolved?: (src: string) => void;
}

// 「未配置 Cookie」提示：本次会话内每个视频只在**第一次起播**时闪一次。
// 提示持续 3s 后淡出（300ms 过渡），之后重播 / 切清晰度都不再出现。
// 用 sessionStorage 按视频地址记忆；换视频（或换浏览器标签）才重新给一次，
// 同一会话内刷新不重给。
const NO_COOKIE_HINT_KEY_PREFIX = "krss:bili-no-cookie-hint:";
const NO_COOKIE_HINT_VISIBLE_MS = 3000;
const NO_COOKIE_HINT_FADE_MS = 300;

function readHintShown(url: string): boolean {
  try {
    return window.sessionStorage.getItem(NO_COOKIE_HINT_KEY_PREFIX + url) === "1";
  } catch {
    return false;
  }
}

function markHintShown(url: string): void {
  try {
    window.sessionStorage.setItem(NO_COOKIE_HINT_KEY_PREFIX + url, "1");
  } catch {
    /* 隐私模式下 storage 可能不可用，忽略即可 */
  }
}

type HintState = { url: string; stage: "shown" | "leaving" };

/**
 * B 站「应用内播放」：后端带着评论插件里保存的 Cookie 去换一条 MP4 直链，
 * 再交给原生 <video>（媒体代理补 Referer）。
 *
 * 为什么不用官方 iframe：iframe 跑在 bilibili.com 源里，第三方 Cookie 注入不进去，
 * 所以登录态和清晰度都只能靠浏览器自身；这里换直链才能真正用上我们存的 Cookie。
 */
export function BiliNativePlayer(props: BiliNativePlayerProps) {
  const host = useEntryVideoHost();
  const stageAvailable = useVideoStageAvailable();
  const entryId = props.entryId ?? host?.entry.id ?? null;
  if (!stageAvailable || !entryId) {
    return <BiliNativePlayerBody {...props} host={host} />;
  }
  const role = props.entryId
    ? "detail"
    : host?.detail === true
      ? "embed-detail"
      : "embed-card";
  const slotKey = `video:${role}:${entryId}:bili:${props.entryUrl}`;
  return (
    <VideoStageSlot slotKey={slotKey} entryId={entryId}>
      <BiliNativePlayerBody
        {...props}
        host={host}
        entryId={entryId}
        stageSlotKey={slotKey}
      />
    </VideoStageSlot>
  );
}

type BiliNativePlayerBodyProps = BiliNativePlayerProps & {
  host: EntryVideoHost | null;
  stageSlotKey?: string;
};

function BiliNativePlayerBody({
  entryUrl,
  feedId,
  poster,
  className,
  wide,
  onToggleWide,
  onEnded,
  startTime,
  autoPlay: autoPlayProp,
  onTimeUpdate,
  onPlay,
  onPause,
  onVolumeChange,
  onUserTakeover,
  onDashResolved,
  onSourceResolved,
  entryId: entryIdProp,
  host,
  stageSlotKey,
}: BiliNativePlayerBodyProps) {
  const { t } = useTranslation();
  // 内嵌宿主上下文：登记会话归属方 entryId，回填 store 时按条目门控（详情路径无上下文，不传即通过）。
  const hostEntryId = host?.entry.id;
  const entryId = entryIdProp ?? hostEntryId ?? null;
  const currentTimeRef = useRef(0);
  const playingRef = useRef(false);
  const firstLoadRef = useRef(true);
  // autoPlay 由外层显式传入（详情 ↔ 小窗恢复）或由加载流程（换清晰度续播）覆盖：
  // override 只在「产生它的 autoPlay prop 与当前一致」时生效，否则退回当前 prop
  // （小窗合并回详情时 resumeAt>0 让 prop 变 true，旧 override 自然失效）。
  // 首次 load 把 override 固定为当时的 prop 值；之后用户暂停再切清晰度时
  // keepPosition 写入 false 能压过恒为 true 的 prop，保持暂停。
  const autoPlayPropRef = useRef(Boolean(autoPlayProp));
  const [autoPlayState, setAutoPlayState] = useState<{
    prop: boolean;
    override: boolean | null;
  }>(() => ({ prop: Boolean(autoPlayProp), override: null }));
  const override =
    autoPlayState.prop === Boolean(autoPlayProp) ? autoPlayState.override : null;
  const autoPlay = override ?? Boolean(autoPlayProp);
  const [data, setData] = useState<BilibiliPlayResponse | null>(null);
  const [qn, setQn] = useState(112);
  const [startAt, setStartAt] = useState(startTime ?? 0);
  const [dashSrc, setDashSrc] = useState<string | undefined>(undefined);
  const [status, setStatus] = useState<"loading" | "ready" | "error">("loading");
  const dashUrlRef = useRef<string | undefined>(undefined);

  // 回调 / 归属镜像：稳定 load 的身份，详情 ↔ 小窗恢复挂载换新 props 时不重新换直链。
  const onDashResolvedRef = useRef(onDashResolved);
  const hostEntryIdRef = useRef(hostEntryId);
  useEffect(() => {
    onDashResolvedRef.current = onDashResolved;
    hostEntryIdRef.current = hostEntryId;
    autoPlayPropRef.current = Boolean(autoPlayProp);
  });

  // 把后端合成的 MPD 文本转成 blob URL 交给 dash-video；仅相对 BaseURL 补 origin，
  // 已是绝对地址的保持原样。
  const applyDashMpd = useCallback((mpd?: string) => {
    if (dashUrlRef.current) {
      URL.revokeObjectURL(dashUrlRef.current);
      dashUrlRef.current = undefined;
    }
    if (!mpd) {
      setDashSrc(undefined);
      return;
    }
    const xml = resolveMpdBaseUrls(mpd, window.location.origin);
    const url = URL.createObjectURL(new Blob([xml], { type: "application/dash+xml" }));
    dashUrlRef.current = url;
    setDashSrc(url);
  }, []);

  useEffect(
    () => () => {
      if (dashUrlRef.current) {
        URL.revokeObjectURL(dashUrlRef.current);
        dashUrlRef.current = undefined;
      }
    },
    [],
  );

  // 提示状态里带上视频地址：entryUrl 一变（复用实例换了视频）旧状态自然失效，
  // 新视频即可各自闪一次，无需在 effect 里 setState 重置。
  const [hint, setHint] = useState<HintState | null>(null);
  const hintTriggeredUrlRef = useRef<string | null>(null);
  const hintTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const hintFadeTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);


  const load = useCallback(
    async (nextQn: number, keepPosition: boolean) => {
      if (keepPosition) {
        setStartAt(currentTimeRef.current);
        setAutoPlayState({
          prop: autoPlayPropRef.current,
          override: playingRef.current,
        });
      } else if (!firstLoadRef.current) {
        setStartAt(0);
        setAutoPlayState({ prop: autoPlayPropRef.current, override: false });
      } else {
        // 首次 load 把 override 固定为当前 autoPlay prop，后续换清晰度才能独立覆盖。
        setAutoPlayState({
          prop: autoPlayPropRef.current,
          override: autoPlayPropRef.current,
        });
      }
      // 首次挂载保留传入的 startTime / autoPlay（从小窗合并回详情时续播）。
      firstLoadRef.current = false;
      setStatus("loading");
      const body = JSON.stringify({
        url: entryUrl,
        feedId: Number(feedId) > 0 ? Number(feedId) : undefined,
        qn: nextQn,
      });
      try {
        // 先探渐进式：拿到是否带 Cookie、有哪些清晰度档。
        const prog = await request<BilibiliPlayResponse>("/api/video/bilibili/playurl", {
          method: "POST",
          body,
        });
        // 有 Cookie 且该视频支持 >720P（options 含更高档）、且用户选了 >720P，才走 DASH。
        const wantDash =
          nextQn > 64 && prog.cookieUsed && prog.options.some((o) => o.qn > 64);
        if (wantDash) {
          try {
            const dash = await request<BilibiliPlayResponse>("/api/video/bilibili/dash", {
              method: "POST",
              body,
            });
            if (dash.mpd) {
              applyDashMpd(dash.mpd);
              setData({
                ...prog,
                url: "",
                dash: true,
                mpd: dash.mpd,
                quality: dash.quality,
                qualityLabel: dash.qualityLabel,
                options: dash.options,
                cookieUsed: dash.cookieUsed,
              });
              setQn(dash.quality || nextQn);
              setStatus("ready");
              onDashResolvedRef.current?.(dash.mpd);
              useVideoPlayerStore
                .getState()
                .setDash(dash.mpd, hostEntryIdRef.current);
              useVideoPlayerStore
                .getState()
                .reportKind("bili-dash", hostEntryIdRef.current);
              return;
            }
          } catch {
            // DASH 失败就退回渐进式，至少能播 720P。
          }
        }
        applyDashMpd(undefined);
        setData(prog);
        setQn(prog.quality || nextQn);
        setStatus("ready");
        useVideoPlayerStore
          .getState()
          .reportKind("bili-progressive", hostEntryIdRef.current);
      } catch {
        setStatus("error");
      }
    },
    [entryUrl, feedId, applyDashMpd],
  );

  useEffect(() => {
    void load(112, false);
  }, [load]);

  // Cookie 变更后重取流：站点凭证 site.bilibili.cookie（或旧插件键 bili_cookie）一变化，
  // 就以当前清晰度、保留播放进度重新加载，让新登录的 Cookie 立刻生效。
  // 这取代了旧逻辑里「bridge 写死 bilicomments + 整页刷新」——播放器自己认识自己依赖的站点键，
  // 宿主不再需要认识任何插件 id。
  useEffect(() => {
    return onPluginSettingsChanged((detail) => {
      if (
        detail.keys.some(
          (key) => key === "site.bilibili.cookie" || key === "bili_cookie",
        )
      ) {
        void load(qn, true);
      }
    });
  }, [load, qn]);

  // 卸载时清掉提示相关的计时器，避免在已卸载组件上 setState。
  useEffect(() => {
    return () => {
      if (hintTimerRef.current) clearTimeout(hintTimerRef.current);
      if (hintFadeTimerRef.current) clearTimeout(hintFadeTimerRef.current);
    };
  }, []);

  const handleTimeUpdate = (event: SyntheticEvent<HTMLVideoElement>) => {
    const time = event.currentTarget.currentTime;
    currentTimeRef.current = time;
    onTimeUpdate?.(event);

    // 首次起播（currentTime 越过 0 且视频确实在播放）且没用到 Cookie 时才闪一次。
    // 加 !paused：拖动进度条到 >0 但暂停时也会触发 timeupdate，不该算「首次起播」。
    // 用 timeupdate 而不是 onPlay：ArticleVideo 当前只透传了 onTimeUpdate。
    if (
      time > 0 &&
      !event.currentTarget.paused &&
      data &&
      !data.cookieUsed &&
      hintTriggeredUrlRef.current !== entryUrl &&
      !readHintShown(entryUrl)
    ) {
      hintTriggeredUrlRef.current = entryUrl;
      markHintShown(entryUrl);
      setHint({ url: entryUrl, stage: "shown" });
      if (hintTimerRef.current) clearTimeout(hintTimerRef.current);
      if (hintFadeTimerRef.current) clearTimeout(hintFadeTimerRef.current);
      hintTimerRef.current = setTimeout(() => {
        setHint((prev) =>
          prev && prev.url === entryUrl ? { url: entryUrl, stage: "leaving" } : prev,
        );
        hintFadeTimerRef.current = setTimeout(() => {
          setHint((prev) => (prev && prev.url === entryUrl ? null : prev));
        }, NO_COOKIE_HINT_FADE_MS);
      }, NO_COOKIE_HINT_VISIBLE_MS);
    }
  };

  const playableSrc = data ? (data.dash ? dashSrc : data.url) : undefined;

  return (
    <div className={cn("relative aspect-video w-full overflow-hidden rounded-xl bg-black", className)}>
      {data && playableSrc ? (
        <ArticleVideo
          src={playableSrc}
          entryId={entryId ?? undefined}
          persist={false}
          stageSlotKey={stageSlotKey}
          dash={data.dash}
          poster={poster}
          referer="https://www.bilibili.com/"
          startTime={startAt}
          autoPlay={autoPlay}
          onTimeUpdate={handleTimeUpdate}
          onEnded={onEnded}
          onPlay={() => {
            playingRef.current = true;
            onPlay?.();
          }}
          onPause={() => {
            playingRef.current = false;
            onPause?.();
          }}
          onVolumeChange={onVolumeChange}
          onUserTakeover={onUserTakeover}
          onSourceResolved={onSourceResolved}
          showSource={false}
          qualityOptions={data.options}
          qualityValue={qn}
          onSelectQuality={(nextQn) => {
            if (nextQn !== qn) void load(nextQn, true);
          }}
          qualityAriaLabel={t("video.quality")}
          wide={wide}
          onToggleWide={onToggleWide}
          wideLabel={t("video.wide")}
          exitWideLabel={t("video.exit_wide")}
          className="my-0"
        />
      ) : (
        <div className="flex size-full items-center justify-center text-sm text-white/70">
          {status === "error" ? t("video.bili_play_failed") : t("video.bili_play_loading")}
        </div>
      )}

      {data && !data.cookieUsed && hint && hint.url === entryUrl ? (
        <div
          data-bili-hint=""
          className={cn(
            "pointer-events-none absolute bottom-24 left-2 z-20 rounded bg-black/55 px-2 py-1 text-[11px] text-white/80 transition-opacity duration-300",
            hint.stage === "shown" ? "opacity-100" : "opacity-0",
          )}
        >
          {t("video.bili_no_cookie_hint")}
        </div>
      ) : null}
    </div>
  );
}
