import { useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  AlertCircle,
  Check,
  ChevronDown,
  Download,
  ListChecks,
  ListPlus,
  Timer,
  Volume1,
  Volume2,
  VolumeX,
} from "lucide-react";
import { Button, Popover, Slider } from "@heroui/react";
import { cn } from "@/lib/utils";
import { downloadPodcastEpisode } from "@/lib/podcast-download";
import { formatDuration } from "@/components/video/video-duration";
import { usePodcastProgress } from "@/hooks/usePodcastProgress";
import { showToast } from "@/stores/toast-store";
import {
  PODCAST_RATES,
  PODCAST_SLEEP_OPTIONS,
  isPodcastCompleted,
  usePodcastPlayerStore,
} from "@/stores/podcast-player-store";
import { PodcastAutoPlayPopover } from "./PodcastAutoPlayPopover";
import { PodcastAudioPlayer } from "./PodcastAudioPlayer";
import type { Entry, Feed } from "@/types/api";

interface PodcastPlayerPanelProps {
  entry: Entry;
  feed?: Feed;
  className?: string;
}

/** 倍速手动选择（HeroUI Popover）：点当前倍速弹出 0.8×–2× 列表 */
function PodcastRatePopover() {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const rate = usePodcastPlayerStore((s) => s.rate);
  const setRate = usePodcastPlayerStore((s) => s.setRate);

  return (
    <Popover.Root isOpen={open} onOpenChange={setOpen}>
      <Popover.Trigger>
        <Button
          size="sm"
          variant="ghost"
          aria-label={t("podcast.cycle_speed")}
          className="h-8 min-w-[52px] shrink-0 gap-0.5 rounded-full px-2 text-xs font-medium tabular-nums text-muted-foreground"
        >
          {rate}×
          <ChevronDown className="size-3 shrink-0 opacity-60" />
        </Button>
      </Popover.Trigger>
      <Popover.Content
        placement="top start"
        className="w-40 p-1.5"
      >
        <div className="flex flex-col gap-0.5">
          {PODCAST_RATES.map((option) => {
            const active = Math.abs(option - rate) < 0.001;
            return (
              <Button
                key={option}
                size="sm"
                variant={active ? "secondary" : "ghost"}
                className="h-8 w-full justify-between rounded-lg px-2.5 text-xs tabular-nums"
                onPress={() => {
                  setRate(option);
                  setOpen(false);
                }}
              >
                <span>{option}×</span>
                {active && <Check className="size-3.5" />}
              </Button>
            );
          })}
        </div>
      </Popover.Content>
    </Popover.Root>
  );
}

/** 定时关闭（HeroUI Popover）：快捷档位 + 手动输入分钟数 + 关闭定时 */
function PodcastSleepTimerPopover() {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const [customMinutes, setCustomMinutes] = useState("");
  const sleepRemaining = usePodcastPlayerStore(
    (s) => s.sleepRemainingSeconds,
  );
  const setSleepTimer = usePodcastPlayerStore((s) => s.setSleepTimer);

  const parsed = Number(customMinutes.trim());
  const customValid =
    customMinutes.trim() !== "" &&
    Number.isFinite(parsed) &&
    Number.isInteger(parsed) &&
    parsed >= 1 &&
    parsed <= 1440;

  const applyCustom = () => {
    if (!customValid) return;
    setSleepTimer(parsed);
    setCustomMinutes("");
    setOpen(false);
  };

  const sleepLabel =
    sleepRemaining !== null
      ? (formatDuration(sleepRemaining) ?? "0:00")
      : t("podcast.sleep_timer");

  return (
    <Popover.Root isOpen={open} onOpenChange={setOpen}>
      <Popover.Trigger>
        <Button
          size="sm"
          variant={sleepRemaining !== null ? "secondary" : "ghost"}
          aria-label={t("podcast.sleep_timer")}
          className="h-8 min-w-0 shrink-0 gap-1.5 rounded-full px-2.5 text-xs font-medium tabular-nums text-muted-foreground"
        >
          <Timer className="size-4 shrink-0" />
          <span className="truncate">{sleepLabel}</span>
        </Button>
      </Popover.Trigger>
      <Popover.Content placement="top start" className="w-64 p-3">
        <div className="flex flex-col gap-2.5">
          <div className="flex items-center justify-between gap-2">
            <span className="text-sm font-semibold text-foreground">
              {t("podcast.sleep_timer")}
            </span>
            {sleepRemaining !== null && (
              <Button
                size="sm"
                variant="ghost"
                className="h-6 shrink-0 rounded-md px-1.5 text-[11px] text-muted-foreground"
                onPress={() => {
                  setSleepTimer(null);
                  setOpen(false);
                }}
              >
                {t("podcast.sleep_timer_off")}
              </Button>
            )}
          </div>

          {sleepRemaining !== null && (
            <p className="text-[11px] leading-none tabular-nums text-muted-foreground">
              {t("podcast.sleep_timer_remaining", {
                time: formatDuration(sleepRemaining) ?? "0:00",
              })}
            </p>
          )}

          <div className="grid grid-cols-4 gap-1.5">
            {PODCAST_SLEEP_OPTIONS.map((minutes) => {
              const active =
                sleepRemaining !== null &&
                sleepRemaining <= minutes * 60 &&
                sleepRemaining > (minutes - 1) * 60;
              return (
                <Button
                  key={minutes}
                  size="sm"
                  variant={active ? "primary" : "secondary"}
                  className="h-8 w-full rounded-lg px-1 text-xs tabular-nums"
                  onPress={() => {
                    setSleepTimer(minutes);
                    setOpen(false);
                  }}
                >
                  {t("podcast.sleep_timer_minutes_short", { count: minutes })}
                </Button>
              );
            })}
          </div>

          <form
            className="flex items-center gap-1.5"
            onSubmit={(event) => {
              event.preventDefault();
              applyCustom();
            }}
          >
            <label htmlFor="podcast-sleep-custom" className="sr-only">
              {t("podcast.sleep_timer_custom")}
            </label>
            <input
              id="podcast-sleep-custom"
              type="number"
              min={1}
              max={1440}
              step={1}
              inputMode="numeric"
              value={customMinutes}
              placeholder={t("podcast.sleep_timer_custom_placeholder")}
              onChange={(event) => setCustomMinutes(event.target.value)}
              className="h-8 w-full min-w-0 rounded-lg border border-border bg-background px-2.5 text-xs tabular-nums text-foreground outline-none placeholder:text-muted-foreground/70 focus:border-primary"
            />
            <Button
              type="submit"
              size="sm"
              variant="secondary"
              isDisabled={!customValid}
              className="h-8 shrink-0 rounded-lg px-3 text-xs"
            >
              {t("podcast.sleep_timer_apply")}
            </Button>
          </form>
        </div>
      </Popover.Content>
    </Popover.Root>
  );
}

/** 音量：静音钮 + 细线滑杆，和倍速 / 队列 / 定时关闭同一行 */
function PodcastVolumeControl() {
  const { t } = useTranslation();
  const muted = usePodcastPlayerStore((s) => s.muted);
  const volume = usePodcastPlayerStore((s) => s.volume);
  const toggleMute = usePodcastPlayerStore((s) => s.toggleMute);
  const setVolume = usePodcastPlayerStore((s) => s.setVolume);
  const sliderValue = muted ? 0 : Math.max(0, Math.min(1, volume));
  const silent = muted || volume <= 0;
  const VolumeIcon = silent ? VolumeX : volume < 0.5 ? Volume1 : Volume2;

  return (
    <div className="order-4 ml-auto hidden shrink-0 items-center gap-0.5 sm:order-none sm:flex sm:gap-1">
      <Button
        isIconOnly
        size="sm"
        variant="ghost"
        aria-label={muted ? t("podcast.unmute") : t("podcast.mute")}
        className="size-8 shrink-0 rounded-full text-muted-foreground"
        onPress={toggleMute}
      >
        <VolumeIcon className="size-[18px]" />
      </Button>
      <Slider
        className="w-12 min-w-0 shrink-0 gap-0 sm:w-20"
        style={{ gridTemplateRows: "0 auto" }}
        minValue={0}
        maxValue={1}
        step={0.01}
        value={sliderValue}
        aria-label={t("podcast.volume")}
        onChange={(next) => {
          const value = Array.isArray(next) ? next[0] : next;
          if (typeof value === "number") setVolume(value);
        }}
      >
        <Slider.Track className="h-4 border-x-0 bg-transparent">
          <span
            aria-hidden="true"
            className="pointer-events-none absolute inset-x-0 top-1/2 h-1 -translate-y-1/2 rounded-full bg-foreground/15"
          />
          <Slider.Fill className="top-1/2 h-1 -translate-y-1/2 rounded-full bg-foreground/70" />
          <Slider.Thumb className="top-1/2 size-3 rounded-full border border-foreground/25 bg-background shadow-[0_1px_3px_rgba(0,0,0,0.14)] [&::after]:hidden" />
        </Slider.Track>
      </Slider>
    </div>
  );
}

/**
 * 播客详情页的播放器面板（issue #13）：
 * 快退 / 播放 / 快进固定一组（桌面靠左、移动居中置顶），细线进度占满宽度、时间放在进度条下方两端；
 * 底部一行：倍速、自动续播、定时、队列、下载、音量（移动端隐藏音量，五项按钮沿用同一 ghost 风格）。
 * 播放状态由全局 store 驱动。
 */
export function PodcastPlayerPanel({
  entry,
  feed,
  className,
}: PodcastPlayerPanelProps) {
  const { t } = useTranslation();
  const track = usePodcastPlayerStore((s) => s.track);
  const playing = usePodcastPlayerStore((s) => s.playing);
  const buffering = usePodcastPlayerStore((s) => s.buffering);
  const liveTime = usePodcastPlayerStore((s) => s.currentTime);
  const liveDuration = usePodcastPlayerStore((s) => s.duration);
  const error = usePodcastPlayerStore((s) => s.error);
  const playEntry = usePodcastPlayerStore((s) => s.playEntry);
  const toggle = usePodcastPlayerStore((s) => s.toggle);
  const seek = usePodcastPlayerStore((s) => s.seek);
  const seekBy = usePodcastPlayerStore((s) => s.seekBy);
  const retry = usePodcastPlayerStore((s) => s.retry);
  const toggleQueue = usePodcastPlayerStore((s) => s.toggleQueue);
  const inQueue = usePodcastPlayerStore((s) =>
    s.queue.some((item) => item.entryId === entry.id),
  );

  const { data: progressData } = usePodcastProgress();
  const saved = progressData?.progress?.[entry.id];

  const isCurrent = track?.entryId === entry.id;
  const savedDuration = saved?.duration ?? 0;
  const fallbackDuration = entry.durationSeconds ?? 0;
  const effectiveDuration = isCurrent
    ? liveDuration > 0
      ? liveDuration
      : savedDuration || fallbackDuration
    : savedDuration || fallbackDuration;
  const effectivePosition = isCurrent ? liveTime : (saved?.position ?? 0);
  const completed =
    !isCurrent &&
    saved &&
    isPodcastCompleted(saved.position, saved.duration);

  const canPlay = Boolean(entry.enclosureUrl);
  const durationSec = Math.max(effectiveDuration, 0);

  const playLabel = useMemo(() => {
    if (!isCurrent) {
      if (saved && saved.position > 1 && !completed) return t("podcast.resume");
      return t("podcast.play_episode");
    }
    return playing ? t("podcast.pause_episode") : t("podcast.resume");
  }, [isCurrent, playing, saved, completed, t]);

  const handleMainAction = () => {
    if (!canPlay) return;
    if (isCurrent) {
      toggle();
    } else {
      playEntry(entry, feed ?? null);
    }
  };

  return (
    <div
      data-testid="podcast-player-panel"
      className={cn(
        "flex flex-col gap-4 rounded-2xl border border-border bg-card p-4 shadow-sm sm:p-5",
        className,
      )}
    >
      <PodcastAudioPlayer
        playing={isCurrent && playing}
        buffering={buffering}
        currentTime={effectivePosition}
        duration={durationSec}
        playDisabled={!canPlay}
        seekDisabled={!isCurrent || !canPlay || durationSec <= 0}
        playLabel={playLabel}
        progressLabel={t("podcast.title")}
        skipBackLabel={t("podcast.skip_back")}
        skipForwardLabel={t("podcast.skip_forward")}
        onTogglePlay={handleMainAction}
        onSeek={seek}
        onSkipBack={() => seekBy(-15)}
        onSkipForward={() => seekBy(15)}
      />

      {/* 次级操作：倍速、自动续播、定时关闭、队列/下载、音量；移动端放不下时自动折成两行 */}
      <div className="flex min-w-0 flex-wrap items-center gap-x-1 gap-y-2 sm:flex-nowrap sm:gap-1.5">
        <PodcastRatePopover />
        <PodcastAutoPlayPopover compact className="h-8" />
        <PodcastSleepTimerPopover />
        {entry.enclosureUrl && (
          <div className="order-5 flex shrink-0 items-center gap-1 sm:order-none sm:gap-1.5">
            <Button
              size="sm"
              variant={inQueue ? "secondary" : "ghost"}
              aria-label={
                inQueue
                  ? t("podcast.remove_from_queue")
                  : t("podcast.add_to_queue")
              }
              className={cn(
                "h-8 shrink-0 gap-1.5 rounded-full px-2.5 text-xs font-medium",
                !inQueue && "text-muted-foreground",
              )}
              onPress={() => {
                const result = toggleQueue(entry, feed);
                if (result === "added") showToast(t("podcast.added_to_queue"));
                else if (result === "removed")
                  showToast(t("podcast.removed_from_queue"));
              }}
            >
              {inQueue ? (
                <ListChecks className="size-4 shrink-0" />
              ) : (
                <ListPlus className="size-4 shrink-0" />
              )}
              <span>
                {inQueue ? t("podcast.in_queue") : t("podcast.add_to_queue")}
              </span>
            </Button>
            <Button
              size="sm"
              variant="ghost"
              aria-label={t("podcast.download")}
              className="h-8 shrink-0 gap-1.5 rounded-full px-2.5 text-xs font-medium text-muted-foreground"
              onPress={() => {
                if (downloadPodcastEpisode(entry)) {
                  showToast(t("podcast.download_started"));
                }
              }}
            >
              <Download className="size-4 shrink-0" />
              <span>{t("podcast.download")}</span>
            </Button>
          </div>
        )}
        <PodcastVolumeControl />
      </div>

      {error && (
        <div className="flex items-center gap-2 rounded-xl border border-destructive/40 bg-destructive/10 px-3 py-2 text-xs text-destructive">
          <AlertCircle className="size-4 shrink-0" />
          <span className="min-w-0 flex-1">{t("podcast.error_playback")}</span>
          <Button
            size="sm"
            variant="ghost"
            className="h-7 rounded-lg px-2 text-xs"
            onPress={retry}
          >
            {t("podcast.retry")}
          </Button>
        </div>
      )}
    </div>
  );
}
