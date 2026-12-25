import { useEffect } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { ListChecks } from "lucide-react";
import {
  ENTRY_SELECTION_LIMIT,
  useFilterEntrySelectionStore,
} from "@/stores/filter-entry-selection-store";

/**
 * 页面内选条目模式的底部常驻浮条：已选 N 条 · 用所选预览 · 取消（Esc 等价取消）。
 *
 * 挂在 App 顶层（Router 内），所以无论当前在哪个视图 / 文件夹 / 订阅 / 内容类型下，
 * 甚至打开了搜索弹窗，浮条都常驻；具体条目勾选状态在 filter-entry-selection-store 里跨视图累积。
 */
export function FilterEntrySelectionBar() {
  const { t } = useTranslation();
  const active = useFilterEntrySelectionStore((state) => state.active);
  const count = useFilterEntrySelectionStore((state) => state.selected.size);
  const confirmSelection = useFilterEntrySelectionStore(
    (state) => state.confirmSelection,
  );
  const cancelSelection = useFilterEntrySelectionStore(
    (state) => state.cancelSelection,
  );

  useEffect(() => {
    if (!active) return;
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== "Escape" || event.defaultPrevented) return;
      // 输入框 / 已打开的弹窗（如搜索）先处理自己的 Esc，别把选择模式一起退掉
      const target = event.target as HTMLElement | null;
      if (
        target?.closest(
          'input, textarea, select, [contenteditable="true"], [role="dialog"]',
        )
      ) {
        return;
      }
      if (document.querySelector('[role="dialog"]')) return;
      event.preventDefault();
      cancelSelection();
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [active, cancelSelection]);

  if (!active) return null;

  const atLimit = count >= ENTRY_SELECTION_LIMIT;

  return (
    <div
      className="pointer-events-none fixed inset-x-0 bottom-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom)+0.5rem)] z-[60] flex justify-center px-3 md:bottom-4"
      data-testid="entry-selection-bar"
    >
      <div
        role="region"
        aria-label={t("automation.preview_selection_bar_label")}
        className="pointer-events-auto flex w-full max-w-[560px] items-center gap-2 rounded-2xl border border-border/70 bg-overlay/95 px-3 py-2.5 shadow-nf backdrop-blur-xl"
      >
        <div className="min-w-0 flex-1">
          <div className="text-sm font-medium tabular-nums text-foreground">
            {t("automation.preview_selection_bar_count", {
              count,
              max: ENTRY_SELECTION_LIMIT,
            })}
          </div>
          <div className="mt-0.5 flex flex-wrap items-center gap-x-2 text-[11px] leading-4 text-muted-foreground">
            {atLimit ? (
              <span className="text-warning" data-testid="entry-selection-limit-hint">
                {t("automation.preview_selection_bar_limit_hint", {
                  max: ENTRY_SELECTION_LIMIT,
                })}
              </span>
            ) : (
              <span className="tabular-nums">
                {count} / {ENTRY_SELECTION_LIMIT}
              </span>
            )}
            <span className="hidden sm:inline">
              {t("automation.preview_selection_bar_esc_hint")}
            </span>
          </div>
        </div>
        <Button
          size="sm"
          variant="ghost"
          onPress={cancelSelection}
          data-testid="entry-selection-cancel"
        >
          {t("automation.preview_selection_cancel")}
        </Button>
        <Button
          size="sm"
          variant="primary"
          isDisabled={count === 0}
          onPress={confirmSelection}
          data-testid="entry-selection-confirm"
        >
          <ListChecks className="size-3.5" />
          {t("automation.preview_selection_confirm")}
        </Button>
      </div>
    </div>
  );
}