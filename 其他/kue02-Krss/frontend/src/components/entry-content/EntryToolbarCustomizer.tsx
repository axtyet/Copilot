import {
  Fragment,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type MutableRefObject,
  type PointerEvent as ReactPointerEvent,
} from "react";
import { createPortal } from "react-dom";
import {
  Baseline,
  CircleCheck,
  ExternalLink,
  FileText,
  Globe,
  Languages,
  Lightbulb,
  PanelTop,
  Radar,
  RotateCcw,
  Share2,
  Sparkles,
  Star,
  Volume2,
  X,
  type LucideIcon,
} from "lucide-react";
import { Button } from "@heroui/react";
import { useTranslation } from "react-i18next";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  defaultEntryToolbar,
  groupEntryToolbar,
  moveEntryToolbarItem,
  normalizeEntryToolbar,
  type EntryToolbarItem,
  type EntryToolbarItemId,
  type EntryToolbarPlacement,
} from "@/lib/entry-toolbar";
import { useUISettingActions, useUISettingKey } from "@/hooks/useUISettings";
import { InfoHint } from "@/components/settings/settings-primitives";
import { cn } from "@/lib/utils";

/**
 * 正文栏「自定义工具栏」：
 * 不再逐项配三档分段控件，而是三行去向（工具栏 / 收起 / 隐藏）直接拖图标。
 * 拖动整块图标即可跨行移动或同行排序；没有独立手柄，指针捕获后实时显示落点。
 */
const PLACEMENTS: readonly EntryToolbarPlacement[] = [
  "toolbar",
  "more",
  "hidden",
];

const ITEM_LABEL_KEYS: Record<EntryToolbarItemId, string> = {
  star: "appearance_reading.entry_toolbar_item_star",
  read: "appearance_reading.entry_toolbar_item_read",
  summary: "appearance_reading.entry_toolbar_item_summary",
  quality: "appearance_reading.entry_toolbar_item_quality",
  similar: "appearance_reading.entry_toolbar_item_similar",
  translate: "appearance_reading.entry_toolbar_item_translate",
  speak: "appearance_reading.entry_toolbar_item_speak",
  originalsite: "appearance_reading.entry_toolbar_item_originalsite",
  readable: "appearance_reading.entry_toolbar_item_readable",
  openexternal: "appearance_reading.entry_toolbar_item_openexternal",
  share: "appearance_reading.entry_toolbar_item_share",
  appearance: "appearance_reading.entry_toolbar_item_appearance",
};

const ITEM_ICONS: Record<EntryToolbarItemId, LucideIcon> = {
  star: Star,
  read: CircleCheck,
  summary: Lightbulb,
  quality: Sparkles,
  similar: Radar,
  translate: Languages,
  speak: Volume2,
  originalsite: Globe,
  readable: FileText,
  openexternal: ExternalLink,
  share: Share2,
  appearance: Baseline,
};

const PLACEMENT_LABEL_KEYS: Record<EntryToolbarPlacement, string> = {
  toolbar: "appearance_reading.entry_toolbar_place_toolbar",
  more: "appearance_reading.entry_toolbar_place_more",
  hidden: "appearance_reading.entry_toolbar_place_hidden",
};

const PLACEMENT_HINT_KEYS: Record<EntryToolbarPlacement, string> = {
  toolbar: "appearance_reading.entry_toolbar_place_toolbar_hint",
  more: "appearance_reading.entry_toolbar_place_more_hint",
  hidden: "appearance_reading.entry_toolbar_place_hidden_hint",
};

interface DropTarget {
  placement: EntryToolbarPlacement;
  index: number;
}

interface DragState {
  id: EntryToolbarItemId;
  x: number;
  y: number;
}

interface DragCandidate {
  id: EntryToolbarItemId;
  pointerId: number;
  startX: number;
  startY: number;
}

interface PressedPointer {
  id: EntryToolbarItemId;
  pointerId: number;
}

const DRAG_START_DISTANCE = 4;

/** 根据指针位置计算落点：先选最近的一行，再在该行内按几何位置找插入位。 */
function resolveDropTarget(
  pointerX: number,
  pointerY: number,
  activeId: EntryToolbarItemId,
  rowRefs: MutableRefObject<
    Record<EntryToolbarPlacement, HTMLDivElement | null>
  >,
): DropTarget | null {
  const rows = PLACEMENTS.map((placement) => ({
    placement,
    el: rowRefs.current[placement],
  })).filter(
    (row): row is { placement: EntryToolbarPlacement; el: HTMLDivElement } =>
      row.el != null,
  );
  const firstRow = rows[0];
  if (!firstRow) return null;

  let nearest = firstRow;
  let nearestDistance = Number.POSITIVE_INFINITY;
  for (const row of rows) {
    const rect = row.el.getBoundingClientRect();
    const distance =
      pointerY < rect.top
        ? rect.top - pointerY
        : pointerY > rect.bottom
          ? pointerY - rect.bottom
          : 0;
    if (distance < nearestDistance) {
      nearestDistance = distance;
      nearest = row;
    }
  }
  if (nearestDistance > 160) return null;

  const tiles = Array.from(
    nearest.el.querySelectorAll<HTMLElement>("[data-toolbar-tile]"),
  )
    .filter((el) => el.dataset.toolbarTile !== activeId)
    .map((el, index) => ({
      index,
      rect: el.getBoundingClientRect(),
    }));
  if (tiles.length === 0) {
    return { placement: nearest.placement, index: 0 };
  }

  // 按视觉行分组：每块 tile 按自身高度一半做容差，避免换行后被当成同一行。
  const lines: {
    top: number;
    bottom: number;
    items: typeof tiles;
  }[] = [];
  for (const tile of tiles) {
    const tolerance = Math.max(8, tile.rect.height * 0.5);
    const line = lines.find(
      (candidate) => Math.abs(candidate.top - tile.rect.top) < tolerance,
    );
    if (line) {
      line.items.push(tile);
      line.bottom = Math.max(line.bottom, tile.rect.bottom);
    } else {
      lines.push({
        top: tile.rect.top,
        bottom: tile.rect.bottom,
        items: [tile],
      });
    }
  }
  lines.sort((a, b) => a.top - b.top);
  const firstLine = lines[0];
  const lastLine = lines[lines.length - 1];
  if (!firstLine || !lastLine) return null;

  if (pointerY < firstLine.top - 4) {
    return { placement: nearest.placement, index: 0 };
  }
  if (pointerY > lastLine.bottom + 4) {
    return { placement: nearest.placement, index: tiles.length };
  }

  let targetLine = firstLine;
  let closest = Number.POSITIVE_INFINITY;
  for (const line of lines) {
    const center = (line.top + line.bottom) / 2;
    const distance = Math.abs(pointerY - center);
    if (distance < closest) {
      closest = distance;
      targetLine = line;
    }
  }
  for (const tile of targetLine.items) {
    if (pointerX < tile.rect.left + tile.rect.width / 2) {
      return { placement: nearest.placement, index: tile.index };
    }
  }
  const lastInLine = targetLine.items[targetLine.items.length - 1];
  if (!lastInLine) return null;
  return { placement: nearest.placement, index: lastInLine.index + 1 };
}

function ToolbarTile({
  item,
  label,
  placementLabel,
  dragging = false,
  ghost = false,
  onPointerDown,
  onKeyDown,
}: {
  item: EntryToolbarItem;
  label: string;
  placementLabel: string;
  dragging?: boolean;
  ghost?: boolean;
  onPointerDown?: (event: ReactPointerEvent<HTMLButtonElement>) => void;
  onKeyDown?: (event: ReactKeyboardEvent<HTMLButtonElement>) => void;
}) {
  const { t } = useTranslation();
  const Icon = ITEM_ICONS[item.id];
  const tileClass = cn(
    "group flex w-[70px] shrink-0 touch-none select-none flex-col items-center gap-1 rounded-xl border border-transparent bg-transparent px-1 pb-1.5 pt-1.5 text-center text-foreground outline-none sm:w-[76px]",
    !ghost &&
      "cursor-grab transition-[border-color,transform,box-shadow] duration-150 ease-out hover:border-border active:scale-[0.98] active:cursor-grabbing",
    !ghost &&
      "focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background",
    dragging && "border-primary/50 shadow-nf-md",
  );
  const content = (
    <>
      <span className="flex size-8 items-center justify-center rounded-lg text-foreground">
        <Icon className="size-4" strokeWidth={1.75} aria-hidden="true" />
      </span>
      <span className="flex min-h-8 w-full items-center justify-center text-[12px] font-medium leading-4 break-words text-foreground">
        {label}
      </span>
    </>
  );
  if (ghost) {
    return <div className={tileClass}>{content}</div>;
  }
  return (
    <button
      type="button"
      data-toolbar-tile={item.id}
      data-testid={`entry-toolbar-item-${item.id}`}
      aria-label={`${label} · ${placementLabel}`}
      aria-roledescription={t("settings.appearance_drag")}
      title={label}
      onPointerDown={onPointerDown}
      onKeyDown={onKeyDown}
      className={tileClass}
    >
      {content}
    </button>
  );
}

export function EntryToolbarCustomizer({
  items,
  onChange,
}: {
  items: EntryToolbarItem[];
  onChange: (items: EntryToolbarItem[]) => void;
}) {
  const { t } = useTranslation();
  const groups = useMemo(() => groupEntryToolbar(items), [items]);

  const rowRefs = useRef<Record<EntryToolbarPlacement, HTMLDivElement | null>>({
    toolbar: null,
    more: null,
    hidden: null,
  });
  const panelRef = useRef<HTMLDivElement>(null);
  const candidateRef = useRef<DragCandidate | null>(null);
  const activeIdRef = useRef<EntryToolbarItemId | null>(null);
  const [pressed, setPressed] = useState<PressedPointer | null>(null);
  const [drag, setDrag] = useState<DragState | null>(null);
  const [dropTarget, setDropTarget] = useState<DropTarget | null>(null);

  const placementLabels = useMemo<Record<EntryToolbarPlacement, string>>(
    () => ({
      toolbar: t(PLACEMENT_LABEL_KEYS.toolbar),
      more: t(PLACEMENT_LABEL_KEYS.more),
      hidden: t(PLACEMENT_LABEL_KEYS.hidden),
    }),
    [t],
  );

  const commitMove = useCallback(
    (
      id: EntryToolbarItemId,
      placement: EntryToolbarPlacement,
      index: number,
    ) => {
      const before = items;
      const currentIndex = before
        .filter((item) => item.placement === placement)
        .findIndex((item) => item.id === id);
      if (currentIndex === index) return;
      onChange(moveEntryToolbarItem(before, id, placement, index));
    },
    [items, onChange],
  );
  const handlePointerDown = useCallback(
    (item: EntryToolbarItem) =>
      (event: ReactPointerEvent<HTMLButtonElement>) => {
        if (event.pointerType === "mouse" && event.button !== 0) return;
        event.preventDefault();
        event.currentTarget.focus({ preventScroll: true });
        // 指针捕获挂在一直存在的面板上：被拖图标移出原行后，拖出窗口松手仍能收到 pointerup。
        const panel = panelRef.current;
        if (panel?.setPointerCapture) {
          try {
            panel.setPointerCapture(event.pointerId);
          } catch {
            // 合成事件或不支持捕获时退回 window 监听。
          }
        }
        candidateRef.current = {
          id: item.id,
          pointerId: event.pointerId,
          startX: event.clientX,
          startY: event.clientY,
        };
        setPressed({ id: item.id, pointerId: event.pointerId });
      },
    [],
  );

  // 拖拽期间监听 window：图标被移出原行（只留浮影）后，指针事件也不会丢。
  useEffect(() => {
    if (!pressed) return;
    const pointerId = pressed.pointerId;
    const itemId = pressed.id;

    const handleMove = (event: PointerEvent) => {
      if (event.pointerId !== pointerId) return;
      const candidate = candidateRef.current;
      if (activeIdRef.current !== itemId) {
        if (!candidate || candidate.id !== itemId) return;
        const distance = Math.hypot(
          event.clientX - candidate.startX,
          event.clientY - candidate.startY,
        );
        if (distance < DRAG_START_DISTANCE) return;
        activeIdRef.current = itemId;
        candidateRef.current = null;
        setDrag({ id: itemId, x: event.clientX, y: event.clientY });
      } else {
        setDrag((current) =>
          current && current.id === itemId
            ? { ...current, x: event.clientX, y: event.clientY }
            : current,
        );
      }
      const next = resolveDropTarget(event.clientX, event.clientY, itemId, rowRefs);
      setDropTarget((current) =>
        current?.placement === next?.placement && current?.index === next?.index
          ? current
          : next,
      );
    };

    const finish = (event: PointerEvent, cancelled: boolean) => {
      if (event.pointerId !== pointerId) return;
      const panel = panelRef.current;
      if (panel?.hasPointerCapture?.(pointerId)) {
        try {
          panel.releasePointerCapture(pointerId);
        } catch {
          // 浏览器已自动释放时忽略。
        }
      }
      const wasActive = activeIdRef.current === itemId;
      activeIdRef.current = null;
      candidateRef.current = null;
      if (wasActive) {
        const target = cancelled
          ? null
          : resolveDropTarget(event.clientX, event.clientY, itemId, rowRefs);
        setDrag(null);
        setDropTarget(null);
        if (target) {
          commitMove(itemId, target.placement, target.index);
        }
      }
      setPressed(null);
    };

    const handleUp = (event: PointerEvent) => finish(event, false);
    const handleCancel = (event: PointerEvent) => finish(event, true);
    window.addEventListener("pointermove", handleMove);
    window.addEventListener("pointerup", handleUp);
    window.addEventListener("pointercancel", handleCancel);
    return () => {
      window.removeEventListener("pointermove", handleMove);
      window.removeEventListener("pointerup", handleUp);
      window.removeEventListener("pointercancel", handleCancel);
    };
  }, [pressed, commitMove]);

  const handleKeyDown = useCallback(
    (item: EntryToolbarItem) =>
      (event: ReactKeyboardEvent<HTMLButtonElement>) => {
        if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
          const groupItems = groups[item.placement];
          const currentIndex = groupItems.findIndex((entry) => entry.id === item.id);
          const delta = event.key === "ArrowLeft" ? -1 : 1;
          const nextIndex = Math.max(
            0,
            Math.min(groupItems.length - 1, currentIndex + delta),
          );
          if (nextIndex === currentIndex) return;
          event.preventDefault();
          onChange(
            moveEntryToolbarItem(items, item.id, item.placement, nextIndex),
          );
          return;
        }
        if (event.key === "ArrowUp" || event.key === "ArrowDown") {
          const placementIndex = PLACEMENTS.indexOf(item.placement);
          const nextPlacement =
            PLACEMENTS[placementIndex + (event.key === "ArrowDown" ? 1 : -1)];
          if (!nextPlacement) return;
          event.preventDefault();
          onChange(
            moveEntryToolbarItem(
              items,
              item.id,
              nextPlacement,
              groups[nextPlacement].length,
            ),
          );
        }
      },
    [groups, items, onChange],
  );

  const activeItem = drag
    ? items.find((item) => item.id === drag.id) ?? null
    : null;

  return (
    <div ref={panelRef} className="space-y-3">
      {PLACEMENTS.map((placement) => {
        const groupItems = groups[placement];
        const isTarget = dropTarget?.placement === placement;
        const renderedItems = drag
          ? groupItems.filter((item) => item.id !== drag.id)
          : groupItems;
        const insertionIndex = isTarget
          ? Math.max(0, Math.min(dropTarget.index, renderedItems.length))
          : -1;
        const isDropActive = isTarget && drag !== null;
        return (
          <section
            key={placement}
            data-testid={`entry-toolbar-group-${placement}`}
            className={cn(
              "rounded-2xl border border-border/60 bg-secondary/25 p-2.5 transition-colors duration-150 sm:p-3",
              isDropActive && "border-primary/35 bg-primary/[0.04]",
            )}
          >
            <header className="mb-2 flex items-baseline justify-between gap-2 px-1">
              <div className="flex min-w-0 items-center gap-2">
                <h3 className="text-[13px] font-semibold leading-5 text-foreground">
                  {placementLabels[placement]}
                </h3>
                <span
                  data-testid={`entry-toolbar-count-${placement}`}
                  className="rounded-full border border-border/60 bg-card px-1.5 py-0.5 text-[11px] tabular-nums leading-none text-muted-foreground"
                >
                  {groupItems.length}
                </span>
              </div>
              <span className="truncate text-[11px] leading-4 text-muted-foreground">
                {t(PLACEMENT_HINT_KEYS[placement])}
              </span>
            </header>

            <div
              ref={(el) => {
                rowRefs.current[placement] = el;
              }}
              data-testid={`entry-toolbar-dropzone-${placement}`}
              data-drop-active={isDropActive ? "true" : "false"}
              className={cn(
                "flex min-h-[72px] flex-wrap content-start items-stretch gap-1.5 rounded-xl border border-dashed p-2 transition-colors duration-150 sm:gap-2 sm:p-2.5",
                isDropActive
                  ? "border-primary/40 bg-card/65"
                  : "border-border/70 bg-card/30",
              )}
            >
              {renderedItems.length === 0 && insertionIndex < 0 && (
                <div className="flex w-full items-center justify-center py-3 text-xs text-muted-foreground">
                  {t("appearance_reading.entry_toolbar_empty")}
                </div>
              )}
              {renderedItems.map((item, index) => (
                <Fragment key={item.id}>
                  {insertionIndex === index && (
                    <span
                      aria-hidden="true"
                      data-testid="entry-toolbar-drop-indicator"
                      className="my-1 inline-block w-0.5 shrink-0 self-stretch rounded-full bg-primary/70"
                    />
                  )}
                  <ToolbarTile
                    item={item}
                    label={t(ITEM_LABEL_KEYS[item.id])}
                    placementLabel={placementLabels[item.placement]}
                    dragging={drag?.id === item.id}
                    onPointerDown={handlePointerDown(item)}
                    onKeyDown={handleKeyDown(item)}
                  />
                </Fragment>
              ))}
              {insertionIndex === renderedItems.length && (
                <span
                  aria-hidden="true"
                  data-testid="entry-toolbar-drop-indicator"
                  className="my-1 inline-block w-0.5 shrink-0 self-stretch rounded-full bg-primary/70"
                />
              )}
            </div>
          </section>
        );
      })}

      {drag &&
        activeItem &&
        typeof document !== "undefined" &&
        createPortal(
          <div
            aria-hidden="true"
            data-testid="entry-toolbar-drag-ghost"
            className="pointer-events-none fixed z-[400] -translate-x-1/2 -translate-y-1/2"
            style={{ left: drag.x, top: drag.y }}
          >
            <ToolbarTile
              item={activeItem}
              label={t(ITEM_LABEL_KEYS[activeItem.id])}
              placementLabel={placementLabels[activeItem.placement]}
              dragging
              ghost
            />
          </div>,
          document.body,
        )}
    </div>
  );
}

function sameToolbarItems(
  a: readonly EntryToolbarItem[],
  b: readonly EntryToolbarItem[],
) {
  return (
    a.length === b.length &&
    a.every(
      (item, index) =>
        item.id === b[index]?.id && item.placement === b[index]?.placement,
    )
  );
}

export function CustomEntryToolbarDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const { t } = useTranslation();
  const stored = useUISettingKey("entryToolbar");
  const { setEntryToolbar } = useUISettingActions();
  const storedItems = useMemo(() => normalizeEntryToolbar(stored), [stored]);
  // 草稿只在编辑时存在；关闭后清空，下次打开直接读最新已保存配置。
  const [draft, setDraft] = useState<EntryToolbarItem[] | null>(null);
  const [baseline, setBaseline] = useState<EntryToolbarItem[] | null>(null);
  const [confirmOpen, setConfirmOpen] = useState(false);

  const items = draft ?? storedItems;
  const baselineItems = baseline ?? storedItems;
  const dirty = draft !== null && !sameToolbarItems(draft, baselineItems);
  const resetDisabled = sameToolbarItems(items, defaultEntryToolbar());

  const handleDraftChange = (next: EntryToolbarItem[]) => {
    if (draft === null) setBaseline(storedItems);
    setDraft(next);
  };

  const handleReset = () => {
    if (draft === null) setBaseline(storedItems);
    setDraft(defaultEntryToolbar());
  };

  const clearDraft = () => {
    setDraft(null);
    setBaseline(null);
  };

  const requestClose = () => {
    if (dirty) {
      setConfirmOpen(true);
      return;
    }
    clearDraft();
    onOpenChange(false);
  };

  const discardAndClose = () => {
    clearDraft();
    setConfirmOpen(false);
    onOpenChange(false);
  };

  const saveAndClose = () => {
    if (draft) setEntryToolbar(draft);
    clearDraft();
    setConfirmOpen(false);
    onOpenChange(false);
  };

  return (
    <>
      <Dialog
        open={open}
        onOpenChange={(next) => {
          if (!next) requestClose();
          else onOpenChange(next);
        }}
      >
        <DialogContent
          data-testid="entry-toolbar-dialog"
          className="flex max-h-[85vh] w-[600px] max-w-[92vw] flex-col gap-0 overflow-hidden p-0 max-sm:top-auto max-sm:bottom-0 max-sm:left-0 max-sm:max-h-[85dvh] max-sm:w-full max-sm:max-w-none max-sm:translate-x-0 max-sm:translate-y-0 max-sm:rounded-b-none"
        >
          <div className="flex shrink-0 items-center gap-2 border-b border-border/50 px-4 py-4 sm:gap-3 sm:px-5">
            <span className="hidden size-10 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary sm:flex">
              <PanelTop
                className="size-5"
                strokeWidth={1.75}
                aria-hidden="true"
              />
            </span>
            <div className="flex min-w-0 flex-1 items-center gap-2">
              <DialogTitle className="flex min-w-0 items-center gap-1 text-base font-semibold">
                <span className="truncate">
                  {t("appearance_reading.entry_toolbar_title")}
                </span>
                <InfoHint
                  className="-ml-0.5 translate-y-0"
                  text={t("appearance_reading.entry_toolbar_description")}
                />
              </DialogTitle>
            </div>
            <div className="flex shrink-0 items-center gap-1.5">
              <Button
                size="sm"
                variant="ghost"
                isDisabled={resetDisabled}
                data-testid="entry-toolbar-reset"
                className="shrink-0 gap-1.5 rounded-full border border-border"
                onPress={handleReset}
              >
                <RotateCcw className="size-3.5" aria-hidden="true" />
                {t("appearance_reading.entry_toolbar_reset")}
              </Button>
              <Button
                isIconOnly
                size="sm"
                variant="ghost"
                aria-label={t("actions.close")}
                data-testid="entry-toolbar-close"
                className="size-8 min-w-8 shrink-0 rounded-full"
                onPress={requestClose}
              >
                <X className="size-4" aria-hidden="true" />
              </Button>
            </div>
          </div>
          <div
            className="min-h-0 flex-1 overflow-y-auto px-4 py-4 sm:px-5"
            data-testid="entry-toolbar-customizer"
          >
            <EntryToolbarCustomizer
              items={items}
              onChange={handleDraftChange}
            />
          </div>
        </DialogContent>
      </Dialog>

      <Dialog open={confirmOpen} onOpenChange={setConfirmOpen}>
        <DialogContent
          data-testid="entry-toolbar-save-dialog"
          className="w-[380px] max-w-[90vw] gap-0 overflow-hidden p-0"
        >
          <div className="px-5 pb-4 pt-5">
            <DialogTitle className="text-base font-semibold">
              {t("appearance_reading.entry_toolbar_unsaved_title")}
            </DialogTitle>
            <DialogDescription className="mt-2 text-sm leading-relaxed text-muted-foreground">
              {t("appearance_reading.entry_toolbar_unsaved_description")}
            </DialogDescription>
          </div>
          <div className="flex justify-end gap-2 border-t border-border/50 px-5 py-3">
            <Button
              variant="ghost"
              data-testid="entry-toolbar-cancel"
              onPress={() => setConfirmOpen(false)}
            >
              {t("actions.cancel")}
            </Button>
            <Button
              variant="ghost"
              data-testid="entry-toolbar-discard"
              onPress={discardAndClose}
            >
              {t("appearance_reading.entry_toolbar_discard")}
            </Button>
            <Button
              variant="primary"
              data-testid="entry-toolbar-save"
              onPress={saveAndClose}
            >
              {t("actions.save")}
            </Button>
          </div>
        </DialogContent>
      </Dialog>
    </>
  );
}
