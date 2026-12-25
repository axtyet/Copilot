import { useEffect, useState } from "react";
import { createPortal } from "react-dom";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { X } from "lucide-react";

import { ReadingAppearanceEditor } from "@/components/settings/ReadingAppearanceEditor";
import type { ReadingRole } from "@/lib/reading-style";

/**
 * 正文就地编辑的外壳（与设置页共用同一个 `ReadingAppearanceEditor`）。
 *
 * 桌面：贴着被点元素浮出的小面板（不遮挡太多内容，改完随手点别处即可切换角色）；
 * 窄屏（<640px）：底部 Sheet。
 *
 * 这里只负责外壳；角色栏、控件、恢复默认都在编辑器里。
 */
export interface InlineAnchor {
  left: number;
  top: number;
  right: number;
  bottom: number;
  width: number;
  height: number;
}

const PANEL_WIDTH = 360;
const GAP = 8;
const MAX_PANEL_HEIGHT = 480;

function useIsNarrow(): boolean {
  const [narrow, setNarrow] = useState(() =>
    typeof window !== "undefined" ? window.innerWidth < 640 : false,
  );
  useEffect(() => {
    const onResize = () => setNarrow(window.innerWidth < 640);
    window.addEventListener("resize", onResize);
    return () => window.removeEventListener("resize", onResize);
  }, []);
  return narrow;
}

function useViewport(): { vw: number; vh: number } {
  const [size, setSize] = useState(() =>
    typeof window !== "undefined"
      ? { vw: window.innerWidth, vh: window.innerHeight }
      : { vw: 1024, vh: 768 },
  );
  useEffect(() => {
    const onResize = () => setSize({ vw: window.innerWidth, vh: window.innerHeight });
    window.addEventListener("resize", onResize);
    return () => window.removeEventListener("resize", onResize);
  }, []);
  return size;
}

export function ReadingInlineInspector({
  role,
  anchor,
  onClose,
}: {
  role: ReadingRole;
  anchor?: InlineAnchor | null;
  onClose: () => void;
}) {
  const { t } = useTranslation();
  const narrow = useIsNarrow();
  const { vw, vh } = useViewport();
  const titleId = "reading-inline-title";

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  const header = (
    <div className="flex shrink-0 items-center justify-between gap-2 border-b border-border/60 px-4 py-3">
      <div id={titleId} className="text-sm font-semibold text-foreground">
        {t("appearance_reading.role_editor_title")}
      </div>
      <Button
        size="sm"
        variant="ghost"
        isIconOnly
        autoFocus
        aria-label={t("appearance_reading.inline_close")}
        onPress={onClose}
      >
        <X className="size-4" />
      </Button>
    </div>
  );

  const renderDesktop = () => {
    let left: number;
    let top: number;
    let maxHeight: number;

    if (anchor) {
      left = Math.min(Math.max(GAP, anchor.left), Math.max(GAP, vw - PANEL_WIDTH - GAP));
      const belowTop = anchor.bottom + GAP;
      const spaceBelow = vh - belowTop - GAP;
      const spaceAbove = anchor.top - GAP * 2;
      if (spaceBelow >= 280 || spaceBelow >= spaceAbove) {
        top = belowTop;
        maxHeight = Math.min(MAX_PANEL_HEIGHT, Math.max(200, spaceBelow));
      } else {
        maxHeight = Math.min(MAX_PANEL_HEIGHT, Math.max(200, spaceAbove));
        top = Math.max(GAP, anchor.top - GAP - maxHeight);
      }
    } else {
      left = Math.max(GAP, (vw - PANEL_WIDTH) / 2);
      top = Math.max(GAP, Math.min(120, vh * 0.12));
      maxHeight = Math.min(MAX_PANEL_HEIGHT, vh - GAP * 2);
    }

    return (
      <div
        role="dialog"
        aria-modal="false"
        aria-labelledby={titleId}
        className="fixed z-[61] flex flex-col overflow-hidden rounded-xl border border-border/60 bg-popover shadow-2xl"
        style={{ left, top, width: PANEL_WIDTH, maxHeight }}
      >
        {header}
        <div className="min-h-0 flex-1 overflow-y-auto p-3">
          <ReadingAppearanceEditor initialRole={role} />
        </div>
      </div>
    );
  };

  return createPortal(
    <>
      {narrow && (
        <div
          className="fixed inset-0 z-[60] bg-black/30"
          onClick={onClose}
          aria-hidden
        />
      )}
      {narrow ? (
        <div
          role="dialog"
          aria-modal="true"
          aria-labelledby={titleId}
          className="fixed inset-x-0 bottom-0 z-[61] flex max-h-[80vh] flex-col rounded-t-2xl border-t border-border/60 bg-popover shadow-lg [padding-bottom:calc(0.5rem+env(safe-area-inset-bottom))]"
        >
          <div className="mx-auto mt-2 h-1 w-10 shrink-0 rounded-full bg-border" />
          {header}
          <div className="min-h-0 flex-1 overflow-y-auto px-3 py-3">
            <ReadingAppearanceEditor initialRole={role} />
          </div>
        </div>
      ) : (
        renderDesktop()
      )}
    </>,
    document.body,
  );
}
