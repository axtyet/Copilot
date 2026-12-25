import { Loader2, Pause, Play, RotateCcw, RotateCw } from "lucide-react";
import { Button, Slider } from "@heroui/react";
import { cn } from "@/lib/utils";
import { formatDuration } from "@/components/video/video-duration";

/**
 * 播客详情播放器主控制条（issue #13）：
 * 快退 ±15s / 播放 / 快进 ±15s 固定一组（移动端居中、桌面端靠左），
 * 细线进度占满剩余宽度，当前/总时长放在进度条下方两端。
 * 音量统一收进播放器下方的次级操作行，这里不再占一格。
 * 图标沿用迷你条的后退/前进（RotateCcw/RotateCw），上/下一集搬到迷你条。
 * 颜色全部走 Krss 主题 token，跟随换肤与深浅色。
 */

export interface PodcastAudioPlayerProps {
  playing: boolean;
  buffering?: boolean;
  currentTime: number;
  duration: number;
  playDisabled?: boolean;
  seekDisabled?: boolean;
  playLabel: string;
  progressLabel: string;
  skipBackLabel: string;
  skipForwardLabel: string;
  className?: string;
  onTogglePlay?: () => void;
  onSeek?: (seconds: number) => void;
  onSkipBack?: () => void;
  onSkipForward?: () => void;
}

export function PodcastAudioPlayer({
  playing,
  buffering = false,
  currentTime,
  duration,
  playDisabled = false,
  seekDisabled = false,
  playLabel,
  progressLabel,
  skipBackLabel,
  skipForwardLabel,
  className,
  onTogglePlay,
  onSeek,
  onSkipBack,
  onSkipForward,
}: PodcastAudioPlayerProps) {
  const safeTime = Number.isFinite(currentTime) ? Math.max(0, currentTime) : 0;
  const safeDuration = Number.isFinite(duration) ? Math.max(0, duration) : 0;
  const maxValue = safeDuration > 0 ? safeDuration : 1;
  const sliderValue = Math.max(0, Math.min(safeTime, maxValue));
  const sliderDisabled = seekDisabled || safeDuration <= 0;

  const currentText = formatDuration(safeTime) ?? "0:00";
  const totalText =
    safeDuration > 0 ? (formatDuration(safeDuration) ?? "--:--") : "--:--";

  return (
    <div
      data-testid="podcast-audio-player"
      className={cn(
        // 移动端按草图上下叠放：三键居中在上，进度条占满宽度在下；桌面端恢复一行。
        "grid w-full min-w-0 grid-cols-1 gap-y-2 sm:grid-cols-[auto_minmax(0,1fr)] sm:items-center sm:gap-x-4 sm:gap-y-0",
        className,
      )}
    >
      {/* 快退 15s / 播放 / 快进 15s：移动端居中一行在上，桌面端靠左 */}
      <div className="col-start-1 row-start-1 flex shrink-0 items-center justify-center gap-4 sm:justify-start sm:gap-2">
        <Button
          isIconOnly
          size="sm"
          variant="ghost"
          aria-label={skipBackLabel}
          isDisabled={seekDisabled}
          className="size-10 shrink-0 rounded-full text-foreground/80 sm:size-9"
          onPress={onSkipBack}
        >
          <RotateCcw className="size-5 sm:size-5" strokeWidth={1.9} />
        </Button>
        <Button
          isIconOnly
          size="md"
          variant="primary"
          aria-label={playLabel}
          isDisabled={playDisabled}
          className="size-14 shrink-0 rounded-full shadow-sm sm:size-12"
          onPress={onTogglePlay}
        >
          {buffering && playing ? (
            <Loader2 className="size-6 animate-spin motion-reduce:animate-none sm:size-5" />
          ) : playing ? (
            <Pause className="size-6 fill-current sm:size-5" />
          ) : (
            <Play className="size-6 fill-current sm:size-5" />
          )}
        </Button>
        <Button
          isIconOnly
          size="sm"
          variant="ghost"
          aria-label={skipForwardLabel}
          isDisabled={seekDisabled}
          className="size-10 shrink-0 rounded-full text-foreground/80 sm:size-9"
          onPress={onSkipForward}
        >
          <RotateCw className="size-5 sm:size-5" strokeWidth={1.9} />
        </Button>
      </div>

      {/* 细线进度 + 下方起止时间：移动端占满下一行，桌面端回到右侧 */}
      <div className="col-start-1 row-start-2 min-w-0 sm:col-start-2 sm:row-start-1">
        <Slider
          className="min-w-0 gap-0"
          style={{ gridTemplateRows: "0 auto" }}
          minValue={0}
          maxValue={maxValue}
          step={1}
          value={sliderValue}
          isDisabled={sliderDisabled}
          aria-label={progressLabel}
          onChange={(next) => {
            const value = Array.isArray(next) ? next[0] : next;
            if (typeof value === "number" && onSeek) onSeek(value);
          }}
        >
          <Slider.Track className="h-5 border-x-0 bg-transparent">
            <span
              aria-hidden="true"
              className="pointer-events-none absolute inset-x-0 top-1/2 h-1 -translate-y-1/2 rounded-full bg-foreground/15"
            />
            <Slider.Fill className="top-1/2 h-1 -translate-y-1/2 rounded-full bg-foreground" />
            {/* RAC 自带 transform: translate(-50%, -50%)，只保留 top-1/2 就能贴住轨道中心。 */}
            <Slider.Thumb className="top-1/2 size-4 rounded-full border border-foreground/25 bg-background shadow-[0_1px_4px_rgba(0,0,0,0.16)] [&::after]:hidden" />
          </Slider.Track>
        </Slider>
        <div className="mt-1 flex items-center justify-between text-[11px] leading-none tabular-nums text-muted-foreground">
          <span>{currentText}</span>
          <span>{totalText}</span>
        </div>
      </div>
    </div>
  );
}
