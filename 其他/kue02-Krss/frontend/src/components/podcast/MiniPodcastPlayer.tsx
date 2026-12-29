import { useEffect, useMemo } from "react";
import { useTranslation } from "react-i18next";
import { useLocation, useSearch } from "wouter";
import {
  Loader2,
  Pause,
  Play,
  RotateCcw,
  RotateCw,
  SkipBack,
  SkipForward,
  X,
} from "lucide-react";
import { HeadphonesIcon } from "@/components/ui/icons";
import { Button } from "@heroui/react";
import { cn } from "@/lib/utils";
import { parseRoute } from "@/lib/router";
import { formatDuration } from "@/components/video/video-duration";
import {
  pickAdjacentPodcastTrack,
  usePodcastPlayerStore,
} from "@/stores/podcast-player-store";
import { useMobileTabBarHidden } from "@/stores/mobile-tab-bar-store";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import { PodcastAutoPlayPopover } from "./PodcastAutoPlayPopover";

/**
 * 全局底部迷你播放条（issue #13）：任何视图都在底部挂着当前这一集，
 * 顶部一条细进度线（可拖动）+ 封面/标题 + 上一集/±15 秒/播放/下一集/队列/关闭。
 * 手机端悬浮在底部 tab 栏之上，tab 收起时跟着滑到底部、tab 回来时被顶回上方；
 * 桌面端收进正文圆角面板内（同样的 12.8px 圆角与 8px 留白），不再横铺截断底边。
 * 正在看这一集的播放页时自动收起。
 */
export function MiniPodcastPlayer() {
  const { t } = useTranslation();
  const tabHidden = useMobileTabBarHidden();
  const [location, navigate] = useLocation();
  const search = useSearch();

  const track = usePodcastPlayerStore((s) => s.track);
  const playing = usePodcastPlayerStore((s) => s.playing);
  const buffering = usePodcastPlayerStore((s) => s.buffering);
  const currentTime = usePodcastPlayerStore((s) => s.currentTime);
  const duration = usePodcastPlayerStore((s) => s.duration);
  const sleepRemaining = usePodcastPlayerStore((s) => s.sleepRemainingSeconds);
  const contextTracks = usePodcastPlayerStore((s) => s.contextTracks);
  const toggle = usePodcastPlayerStore((s) => s.toggle);
  const seek = usePodcastPlayerStore((s) => s.seek);
  const seekBy = usePodcastPlayerStore((s) => s.seekBy);
  const playPrevious = usePodcastPlayerStore((s) => s.playPrevious);
  const playNext = usePodcastPlayerStore((s) => s.playNext);
  const requestLocateCurrent = usePodcastPlayerStore(
    (s) => s.requestLocateCurrent,
  );
  const close = usePodcastPlayerStore((s) => s.close);
  const init = usePodcastPlayerStore((s) => s.init);
  // 封面走统一鉴权/并发调度（Web 预载命中浏览器缓存，App 转 blob），不直连代理地址
  const authedCover = useAuthedImageUrl(track?.coverUrl);

  useEffect(() => {
    init();
  }, [init]);

  const trackId = track?.entryId ?? null;
  const canGoPrevious = useMemo(
    () =>
      Boolean(
        pickAdjacentPodcastTrack({
          direction: -1,
          currentId: trackId,
          contextTracks,
        }),
      ),
    [trackId, contextTracks],
  );
  const canGoNext = useMemo(
    () =>
      Boolean(
        pickAdjacentPodcastTrack({
          direction: 1,
          currentId: trackId,
          contextTracks,
        }),
      ),
    [trackId, contextTracks],
  );

  if (!track) return null;

  // 正在看这一集的播客播放页：大播放器已在眼前，迷你条让位
  const params = new URLSearchParams(search);
  const segments = location.replace(/^\//, "").split("/").filter(Boolean);
  const lastSegment = segments[segments.length - 1] ?? "";
  const onSameDetail =
    params.get("type") === "podcast" && lastSegment === track.entryId;
  if (onSameDetail) return null;

  const totalDuration =
    duration > 0 ? duration : Math.max(track.duration, 0);
  const max = totalDuration > 0 ? totalDuration : 1;
  const value = Math.max(0, Math.min(currentTime, max));
  const percent = totalDuration > 0 ? (value / totalDuration) * 100 : 0;

  const openDetail = () => {
    navigate(`/all/${track.entryId}?type=podcast`);
  };

  // 刷新后从底部条点播放：让列表滚到当前集那一行（同一集已暂停时就是继续播）
  const handleToggle = () => {
    const starting = !playing;
    toggle();
    if (starting) requestLocateCurrent();
  };

  // 移动端详情页盖在底栏之上（z-30 > z-20），tab 栏实际不可见，但 store 里的
  // tabHidden 只记录滚动方向；这里把「有 entryId 的详情路由」也视为底栏已收起，
  // 让迷你条滑到底部，而不是悬在底栏高度处压着正文。桌面端由 md:translate-y-0 抵消。
  const mobileDetailOpen = Boolean(parseRoute(location, search, false).entryId);
  const dockToBottom = tabHidden || mobileDetailOpen;

  return (
    <div
      data-testid="mini-podcast-player"
      data-tab-hidden={dockToBottom ? "true" : "false"}
      className={cn(
        "pointer-events-none fixed left-0 right-0 bottom-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom))] z-40 px-2 pb-1 transition-transform duration-300 ease-out motion-reduce:transition-none",
        // 移动端 tab 收起（或详情页盖住底栏）：整条往下滑一个底栏高度落到底部安全区上方；tab 回来再滑回去
        dockToBottom && "translate-y-[var(--mobile-tab-bar-h)]",
        // 桌面端：收进正文栏（第三栏）里面，四周留 8px，跟正文面板同样的圆角卡片
        "md:bottom-2 md:left-[calc(var(--app-content-left,var(--app-sidebar-width,0px))+env(safe-area-inset-left,0px)+0.5rem)] md:right-2 md:translate-y-0 md:px-0 md:pb-0",
      )}
    >
      <div
        className={cn(
          "pointer-events-auto relative mx-auto flex h-16 w-full max-w-4xl items-center gap-2 overflow-hidden rounded-2xl border border-border bg-card/95 px-2.5 shadow-lg backdrop-blur-md sm:gap-3 sm:px-3",
          "md:max-w-none md:rounded-[12.8px] md:border-border/60 md:bg-card md:shadow-nf md:backdrop-blur-none md:px-4 lg:px-6",
        )}
      >
        {/* 顶部细进度条（可拖动） */}
        <div className="absolute inset-x-0 top-0 h-1.5 bg-secondary/70">
          <div
            className="h-full bg-primary/70"
            style={{ width: `${percent}%` }}
          />
          <input
            type="range"
            min={0}
            max={max}
            step={1}
            value={value}
            aria-label={t("podcast.title")}
            onChange={(event) => seek(Number(event.target.value))}
            className="absolute inset-0 h-full w-full cursor-pointer appearance-none bg-transparent opacity-0"
          />
        </div>

        {/* 封面 + 标题（点进播放页） */}
        <button
          type="button"
          onClick={openDetail}
          title={t("podcast.open_now_playing")}
          className="flex min-w-0 flex-1 items-center gap-2.5 pr-1 text-left sm:gap-3"
        >
          <span className="relative flex size-10 shrink-0 items-center justify-center overflow-hidden rounded-xl bg-secondary shadow-sm ring-1 ring-black/5 sm:size-11">
            {authedCover ? (
              <img
                src={authedCover}
                alt=""
                className="size-full object-cover"
                loading="lazy"
              />
            ) : (
              <HeadphonesIcon className="size-5 text-muted-foreground/50" />
            )}
          </span>
          <span className="flex min-w-0 flex-1 flex-col leading-tight">
            <span className="truncate text-sm font-semibold text-foreground">
              {track.title}
            </span>
            <span className="mt-1 flex min-w-0 items-center gap-1.5 truncate text-xs text-muted-foreground sm:gap-2">
              <span className="truncate">{track.feedTitle}</span>
              <span className="shrink-0 tabular-nums">
                {formatDuration(currentTime) ?? "0:00"} /{" "}
                {totalDuration > 0
                  ? (formatDuration(totalDuration) ?? "--:--")
                  : "--:--"}
              </span>
              {sleepRemaining !== null && (
                <span className="hidden shrink-0 items-center gap-1 text-primary sm:inline-flex">
                  {t("podcast.sleep_timer_remaining", {
                    time: formatDuration(sleepRemaining) ?? "0:00",
                  })}
                </span>
              )}
            </span>
          </span>
        </button>

        {/* 控制区：上一集 / 倒退 / 播放 / 前进 / 下一集 / 播放队列 / 关闭 */}
        <div className="flex shrink-0 items-center gap-0.5 sm:gap-1">
          <Button
            isIconOnly
            size="sm"
            variant="ghost"
            aria-label={t("podcast.previous_episode")}
            isDisabled={!canGoPrevious}
            className="size-8 rounded-full text-foreground/80 sm:size-9"
            onPress={playPrevious}
          >
            <SkipBack className="size-4" />
          </Button>
          <Button
            isIconOnly
            size="sm"
            variant="ghost"
            aria-label={t("podcast.skip_back")}
            className="hidden size-9 rounded-full text-foreground/80 sm:inline-flex"
            onPress={() => seekBy(-15)}
          >
            <RotateCcw className="size-4" />
          </Button>
          <Button
            isIconOnly
            size="sm"
            variant="primary"
            aria-label={playing ? t("podcast.pause") : t("podcast.play")}
            className="size-9 rounded-full sm:size-10"
            onPress={handleToggle}
          >
            {buffering && playing ? (
              <Loader2 className="size-4 animate-spin motion-reduce:animate-none" />
            ) : playing ? (
              <Pause className="size-4 fill-current" />
            ) : (
              <Play className="size-4 fill-current" />
            )}
          </Button>
          <Button
            isIconOnly
            size="sm"
            variant="ghost"
            aria-label={t("podcast.skip_forward")}
            className="hidden size-9 rounded-full text-foreground/80 sm:inline-flex"
            onPress={() => seekBy(15)}
          >
            <RotateCw className="size-4" />
          </Button>
          <Button
            isIconOnly
            size="sm"
            variant="ghost"
            aria-label={t("podcast.next_episode")}
            isDisabled={!canGoNext}
            className="size-8 rounded-full text-foreground/80 sm:size-9"
            onPress={playNext}
          >
            <SkipForward className="size-4" />
          </Button>
          {/* 队列入口挪到关闭 × 前面 */}
          <PodcastAutoPlayPopover compact className="h-8 sm:h-9" />
          <Button
            isIconOnly
            size="sm"
            variant="ghost"
            aria-label={t("podcast.close_player")}
            className="size-8 rounded-full text-muted-foreground sm:size-9"
            onPress={close}
          >
            <X className="size-4" />
          </Button>
        </div>
      </div>
    </div>
  );
}
