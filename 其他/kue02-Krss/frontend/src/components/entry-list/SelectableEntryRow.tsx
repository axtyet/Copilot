import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Checkbox } from "@heroui/react";
import { cn } from "@/lib/utils";
import { showToast } from "@/stores/toast-store";
import {
  ENTRY_SELECTION_LIMIT,
  useFilterEntrySelectionStore,
} from "@/stores/filter-entry-selection-store";
import type { Entry } from "@/types/api";

interface SelectableEntryRowProps {
  entry: Entry;
  children: ReactNode;
  /** 整行（复选框 + 内容）外层类 */
  className?: string;
  /** 复选框所在列的类：决定与卡片 / 紧凑行的垂直对齐 */
  checkboxClassName?: string;
}

/**
 * 页面内「选择条目」模式下的列表行包装：
 *   - 非选择模式：原样返回 children，零布局影响（列表所有形态一行不动）；
 *   - 选择模式：在条目前面加一颗 HeroUI Checkbox，内容列 min-w-0 flex-1 保持原宽度收缩；
 *     复选框是条目的兄弟节点，点它不会触发打开正文 / 切已读。
 *
 * 直接用 store selector 订阅「这一条是否选中」，勾选别的条目不会让整列重渲染。
 */
export function SelectableEntryRow({
  entry,
  children,
  className,
  checkboxClassName,
}: SelectableEntryRowProps) {
  const { t } = useTranslation();
  const active = useFilterEntrySelectionStore((state) => state.active);
  const checked = useFilterEntrySelectionStore((state) =>
    state.selected.has(entry.id),
  );
  const toggleEntry = useFilterEntrySelectionStore((state) => state.toggleEntry);

  if (!active) return <>{children}</>;

  return (
    <div
      data-entry-selection-row={entry.id}
      className={cn("flex min-w-0 items-start gap-1", className)}
    >
      <div
        className={cn(
          "flex shrink-0 items-center justify-center",
          checkboxClassName ?? "ml-1.5 mt-2",
        )}
      >
        <Checkbox
          isSelected={checked}
          onChange={() => {
            const result = toggleEntry(entry);
            if (result === "limit") {
              showToast(
                t("automation.preview_selection_max_reached", {
                  max: ENTRY_SELECTION_LIMIT,
                }),
              );
            }
          }}
          aria-label={t("automation.preview_selection_checkbox_aria", {
            title: entry.title || t("automation.preview_untitled"),
          })}
          className="flex items-center"
        >
          <Checkbox.Content className="-m-1.5 flex items-center justify-center p-1.5">
            <Checkbox.Control className="shrink-0">
              <Checkbox.Indicator />
            </Checkbox.Control>
          </Checkbox.Content>
        </Checkbox>
      </div>
      <div className="min-w-0 flex-1">{children}</div>
    </div>
  );
}