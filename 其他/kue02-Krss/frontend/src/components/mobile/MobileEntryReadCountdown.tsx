import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";

interface MobileEntryReadCountdownProps {
  /** 倒计时总时长（ms），默认 5000 */
  durationMs?: number;
  /** 朗读条同时可见时上移一层，避免两条底部浮层重叠 */
  raised?: boolean;
  onComplete: () => void;
}

const DEFAULT_DURATION_MS = 5000;
const BOTTOM_GAP = "calc(env(safe-area-inset-bottom) + 0.75rem)";
const RAISED_BOTTOM_GAP = "calc(env(safe-area-inset-bottom) + 0.75rem + 4rem)";

/**
 * 滑入切换文章后的 5 秒已读倒计时。
 *
 * 与朗读条同一视觉家族：底部居中的细胶囊（hairline 边框、overlay 底、轻阴影、磨砂），
 * 一行弱化文案 + 2px 墨色进度线；不引入强调色、图标或关闭按钮。
 * 进度线用 rAF 直接改 `scaleX`，文案按整秒递减；到点由 `setTimeout` 触发 `onComplete`。
 * 组件卸载即取消（滑走 / 关闭 / 被其它方式标为已读时保持原状）。
 */
export function MobileEntryReadCountdown({
  durationMs = DEFAULT_DURATION_MS,
  raised = false,
  onComplete,
}: MobileEntryReadCountdownProps) {
  const { t } = useTranslation();
  const totalSeconds = Math.max(1, Math.round(durationMs / 1000));
  const [seconds, setSeconds] = useState(totalSeconds);
  const fillRef = useRef<HTMLDivElement>(null);
  const onCompleteRef = useRef(onComplete);
  useEffect(() => {
    onCompleteRef.current = onComplete;
  });

  useEffect(() => {
    const start = Date.now();
    let rafId = 0;
    let finished = false;

    const update = () => {
      if (finished) return;
      const elapsed = Math.min(
        durationMs,
        Math.max(0, Date.now() - start),
      );
      const progress = durationMs > 0 ? elapsed / durationMs : 1;
      if (fillRef.current) {
        fillRef.current.style.transform = `scaleX(${progress})`;
      }
      const nextSeconds = Math.max(
        1,
        Math.ceil((durationMs - elapsed) / 1000),
      );
      setSeconds((current) => (current === nextSeconds ? current : nextSeconds));
      return progress;
    };

    // rAF 驱动进度线，保证 60fps 平滑；100ms 定时兜底同步文案与进度（后台标签页 rAF 停摆时也不跳变）
    const tick = () => {
      if (finished) return;
      const progress = update();
      if (progress !== undefined && progress < 1) {
        rafId = requestAnimationFrame(tick);
      }
    };
    rafId = requestAnimationFrame(tick);
    const interval = window.setInterval(update, 100);

    const timer = window.setTimeout(() => {
      finished = true;
      window.clearInterval(interval);
      if (rafId) cancelAnimationFrame(rafId);
      if (fillRef.current) fillRef.current.style.transform = "scaleX(1)";
      onCompleteRef.current();
    }, durationMs);

    return () => {
      finished = true;
      window.clearTimeout(timer);
      window.clearInterval(interval);
      if (rafId) cancelAnimationFrame(rafId);
    };
  }, [durationMs]);

  return (
    <div
      className="pointer-events-none absolute inset-x-0 z-20 flex justify-center px-4"
      style={{ bottom: raised ? RAISED_BOTTOM_GAP : BOTTOM_GAP }}
    >
      <div
        data-mobile-read-countdown="true"
        role="progressbar"
        aria-valuemin={0}
        aria-valuemax={totalSeconds}
        aria-valuenow={seconds}
        aria-label={t("entry.read_countdown_aria")}
        className={cn(
          "flex w-fit min-w-[152px] max-w-[calc(100vw-2rem)] flex-col gap-1.5 rounded-full",
          "border border-border/60 bg-overlay/90 px-3.5 py-2 shadow-nf backdrop-blur-xl",
        )}
      >
        <span className="whitespace-nowrap text-center text-[11px] font-medium leading-none text-muted-foreground tabular-nums">
          {t("entry.read_countdown", { count: seconds })}
        </span>
        <div className="h-[2px] w-full overflow-hidden rounded-full bg-foreground/12">
          <div
            ref={fillRef}
            data-mobile-read-countdown-fill="true"
            className="h-full w-full origin-left rounded-full bg-foreground"
            style={{ transform: "scaleX(0)" }}
          />
        </div>
      </div>
    </div>
  );
}