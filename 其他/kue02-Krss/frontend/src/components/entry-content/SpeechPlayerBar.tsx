/**
 * 朗读播放条（56 批 · 文本朗读）。
 *
 * 悬浮在正文底部居中的胶囊条：上一段 / 播放暂停 / 下一段 / 停止 / 进度 / 段序号 / 倍速。
 * 只在「正在朗读 / 已暂停」时由 EntryContent 渲染（status 非 idle）。
 */
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { Pause, Play, SkipBack, SkipForward, Square } from "lucide-react";

import { Select } from "@/components/ui/select";
import { cn } from "@/lib/utils";
import type { TtsStatus } from "@/hooks/useTextToSpeech";
import { SPEECH_RATES } from "@/lib/speech/rate";

interface SpeechPlayerBarProps {
  status: TtsStatus;
  index: number;
  total: number;
  progress: number;
  rate: number;
  /** 当前路由可选的语速列表（Realtime 路径上限 1.5×，其他路径沿用全量）。 */
  rates?: readonly number[];
  supported: boolean;
  /** 移动端：避让底部安全区，并收窄信息区避免溢出。 */
  mobile?: boolean;
  /** 播放（已暂停时恢复）。 */
  onPlay: () => void;
  onPause: () => void;
  onStop: () => void;
  onPrev: () => void;
  onNext: () => void;
  onRateChange: (rate: number) => void;
}


export function SpeechPlayerBar({
  status,
  index,
  total,
  progress,
  rate,
  rates = SPEECH_RATES,
  supported,
  mobile = false,
  onPlay,
  onPause,
  onStop,
  onPrev,
  onNext,
  onRateChange,
}: SpeechPlayerBarProps) {
  const { t } = useTranslation();
  const playing = status === "playing";
  const overall = total > 0 ? Math.max(0, Math.min(1, (index + progress) / total)) : 0;

  return (
    <div
      className={cn(
        "pointer-events-none absolute left-1/2 z-20 flex w-full -translate-x-1/2 justify-center px-4",
        mobile ? undefined : "bottom-4",
      )}
      style={
        mobile
          ? // 正文底部已无常驻前后文章胶囊，播放条直接落在安全区上方即可。
            { bottom: "calc(env(safe-area-inset-bottom) + 0.75rem)" }
          : undefined
      }
    >
      <div
        className={cn(
          "pointer-events-auto flex items-center gap-1 rounded-full border border-border/60",
          "bg-overlay/90 px-2 py-1.5 shadow-nf backdrop-blur-xl",
          "max-w-[calc(100vw-2rem)]",
        )}
      >
        {!supported ? (
          <span className="px-3 text-sm text-muted-foreground">
            {t("entry.tts_unsupported")}
          </span>
        ) : (
          <>
            <Button
              isIconOnly
              size="sm"
              variant="ghost"
              aria-label={t("entry.tts_prev")}
              onPress={onPrev}
            >
              <SkipBack className="size-4" />
            </Button>

            <Button
              isIconOnly
              size="sm"
              variant="primary"
              aria-label={playing ? t("entry.tts_pause") : t("entry.tts_play")}
              onPress={playing ? onPause : onPlay}
            >
              {playing ? <Pause className="size-4" /> : <Play className="size-4" />}
            </Button>

            <Button
              isIconOnly
              size="sm"
              variant="ghost"
              aria-label={t("entry.tts_next")}
              onPress={onNext}
            >
              <SkipForward className="size-4" />
            </Button>

            <Button
              isIconOnly
              size="sm"
              variant="ghost"
              aria-label={t("entry.tts_stop")}
              onPress={onStop}
            >
              <Square className="size-3.5" />
            </Button>

            <div className={cn("mx-1 flex min-w-0 flex-col gap-1", mobile && "max-w-16")}>
              <div className="min-w-0 truncate text-xs text-muted-foreground">
                {t("entry.tts_segment", { i: index + 1, n: total })}
              </div>
              <div className={cn("h-1 overflow-hidden rounded-full bg-default-200", mobile ? "w-16" : "w-24")}>
                <div
                  className="h-full rounded-full bg-primary transition-[width] duration-200"
                  style={{ width: `${Math.round(overall * 100)}%` }}
                />
              </div>
            </div>

            <div className={cn("w-20", mobile && "hidden")}>
              <Select
                ariaLabel={t("entry.tts_rate")}
                value={String(rate)}
                onChange={(value) => onRateChange(Number.parseFloat(value))}
                options={rates.map((r) => ({ value: String(r), label: `${r}×` }))}
              />
            </div>
          </>
        )}
      </div>
    </div>
  );
}
