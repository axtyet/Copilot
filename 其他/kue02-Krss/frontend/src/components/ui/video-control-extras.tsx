import { useCallback, useEffect, useRef, useState } from "react";
import type { RefObject } from "react";
import { createPortal } from "react-dom";
import { QualityIcon } from "@videojs/react/icons";
import { cn } from "@/lib/utils";

export interface VideoQualityOption {
  qn: number;
  label: string;
}

interface VideoControlExtrasProps {
  /** 包含 Video.js 皮肤的容器；在这里面找原生控制条插入按钮。 */
  hostRef: RefObject<HTMLElement | null>;
  qualityOptions?: VideoQualityOption[];
  qualityValue?: number;
  onSelectQuality?: (qn: number) => void;
  qualityAriaLabel?: string;
  wide?: boolean;
  onToggleWide?: () => void;
  wideLabel?: string;
  exitWideLabel?: string;
}

/**
 * 「宽屏」图标：一块屏幕 + 左右箭头。
 *
 * 不是全屏的四个角（那会和旁边的全屏按钮撞脸），也不再用斜向的双箭头：
 * 宽屏是「横向变宽」，就用左右方向的箭头明确表达。宽屏已开启时箭头朝内，表示可以收回。
 */
export function WideIcon({ active }: { active?: boolean }) {
  return (
    <svg
      viewBox="0 0 24 24"
      width="18"
      height="18"
      fill="none"
      stroke="currentColor"
      strokeWidth="1.7"
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      <rect x="3" y="5.5" width="18" height="13" rx="2" />
      {active ? (
        <path d="M9.8 12H5.6M7.3 10.2 5.5 12l1.8 1.8M14.2 12h4.2M16.7 10.2 18.5 12l-1.8 1.8" />
      ) : (
        <path d="M7.4 12H4.2M5.9 10.2 4.1 12l1.8 1.8M16.6 12h3.2M18.1 10.2 19.9 12l-1.8 1.8" />
      )}
    </svg>
  );
}

/**
 * 把清晰度 / 宽屏做成 Video.js 控制条里的原生按钮（`media-button`），
 * 跟随控制条一起出现、隐藏和进入全屏。
 *
 * 打包皮肤没有公开“往控制条塞按钮”的 API，所以用 portal 挂到皮肤自己的
 * `.video-controls-content` 上；按钮样式沿用皮肤的 `media-button`。
 */
export function VideoControlExtras({
  hostRef,
  qualityOptions,
  qualityValue,
  onSelectQuality,
  qualityAriaLabel,
  wide,
  onToggleWide,
  wideLabel,
  exitWideLabel,
}: VideoControlExtrasProps) {
  const [target, setTarget] = useState<HTMLElement | null>(null);
  const [menuOpen, setMenuOpen] = useState(false);
  const rootRef = useRef<HTMLDivElement | null>(null);
  // 挂载点：控制条里、全屏按钮前面的一个占位容器。
  // 直接 portal 到 .video-controls-content 只会追加到末尾（排到全屏按钮右边），
  // 所以这里自己插一个 holder 到 .media-fullscreen-button 之前，清晰度/宽屏就自然落在全屏前面。
  const holderRef = useRef<HTMLElement | null>(null);

  useEffect(() => {
    let raf = 0;
    let observer: MutationObserver | null = null;

    const ensureHolder = (host: HTMLElement): HTMLElement | null => {
      const controls = host.querySelector<HTMLElement>(".video-controls-content");
      if (!controls) return null;
      let holder = holderRef.current;
      if (!holder) {
        holder = document.createElement("div");
        holder.className = "video-control-extras-holder";
        holder.style.display = "inline-flex";
        holder.style.alignItems = "center";
        holderRef.current = holder;
      }
      // 放到全屏按钮所在的同一个父节点、且紧挨其前；没有全屏按钮时退回控制条末尾。
      const fullscreen = controls.querySelector<HTMLElement>(".media-fullscreen-button");
      const parent: Node = fullscreen?.parentNode ?? controls;
      const before: Node | null = fullscreen ?? null;
      // 已经就位就不再插拔，避免 MutationObserver 因自己插入又触发、形成死循环。
      if (holder.parentNode !== parent || holder.nextElementSibling !== before) {
        parent.insertBefore(holder, before);
      }
      return holder;
    };

    const find = () => {
      const host = hostRef.current;
      if (!host) {
        raf = requestAnimationFrame(find);
        return;
      }
      const holder = ensureHolder(host);
      if (holder) {
        setTarget((current) => (current === holder ? current : holder));
        return;
      }
      raf = requestAnimationFrame(find);
    };

    find();
    const host = hostRef.current;
    if (host && typeof MutationObserver !== "undefined") {
      observer = new MutationObserver(() => {
        const holder = ensureHolder(host);
        if (holder) setTarget((current) => (current === holder ? current : holder));
      });
      observer.observe(host, { childList: true, subtree: true });
    }

    return () => {
      cancelAnimationFrame(raf);
      observer?.disconnect();
      const holder = holderRef.current;
      if (holder && holder.parentNode) holder.parentNode.removeChild(holder);
      holderRef.current = null;
    };
  }, [hostRef]);

  useEffect(() => {
    if (!menuOpen) return;
    const onPointerDown = (event: PointerEvent) => {
      if (!rootRef.current?.contains(event.target as Node)) setMenuOpen(false);
    };
    document.addEventListener("pointerdown", onPointerDown, true);
    return () => document.removeEventListener("pointerdown", onPointerDown, true);
  }, [menuOpen]);

  const toggleMenu = useCallback(() => setMenuOpen((value) => !value), []);

  if (!target) return null;

  const hasQuality = Boolean(
    qualityOptions && qualityOptions.length > 1 && onSelectQuality,
  );
  if (!hasQuality && !onToggleWide) return null;

  return createPortal(
    <>
      {hasQuality ? (
        <div ref={rootRef} className="relative flex items-center">
          <button
            type="button"
            className="media-button video-control-extras-button inline-flex items-center justify-center"
            aria-label={qualityAriaLabel}
            aria-haspopup="menu"
            aria-expanded={menuOpen}
            title={qualityAriaLabel}
            onClick={toggleMenu}
          >
            <QualityIcon className="size-[18px]" aria-hidden="true" />
          </button>
          {menuOpen ? (
            <div
              role="menu"
              className="absolute right-0 bottom-[calc(100%+10px)] z-50 min-w-24 overflow-hidden rounded-lg border border-white/10 bg-black/85 p-1 text-xs text-white shadow-xl backdrop-blur-md max-[32rem]:bottom-auto max-[32rem]:top-[calc(100%+10px)]"
            >
              {qualityOptions?.map((option) => (
                <button
                  key={option.qn}
                  type="button"
                  role="menuitemradio"
                  aria-checked={option.qn === qualityValue}
                  onClick={() => {
                    setMenuOpen(false);
                    if (option.qn !== qualityValue) onSelectQuality?.(option.qn);
                  }}
                  className={cn(
                    "flex w-full items-center justify-between gap-3 rounded px-2 py-1.5 text-left transition-colors",
                    option.qn === qualityValue
                      ? "bg-white text-black"
                      : "text-white/85 hover:bg-white/15 hover:text-white",
                  )}
                >
                  <span>{option.label || `qn${option.qn}`}</span>
                  {option.qn === qualityValue ? <span aria-hidden="true">✓</span> : null}
                </button>
              ))}
            </div>
          ) : null}
        </div>
      ) : null}

      {onToggleWide ? (
        <button
          type="button"
          className="media-button video-control-extras-button inline-flex items-center justify-center"
          aria-label={wide ? exitWideLabel : wideLabel}
          aria-pressed={wide}
          title={wide ? exitWideLabel : wideLabel}
          onClick={onToggleWide}
        >
          <WideIcon active={wide} />
        </button>
      ) : null}
    </>,
    target,
  );
}
