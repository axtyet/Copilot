import type { Entry } from "@/types/api";
import { AreaMount, type AreaEntryVariant } from "@/plugins/AreaHost";

/**
 * `entry.list.actions` 挂点的统一封装：文章行 / 社媒卡 / 推荐流卡片 / 移动端面板共用同一套
 * 选择上下文与变体，避免每张卡片各写一遍 selection 拼装。
 *
 * selection 只带当前条目 id；variant 跟所在布局（`row` = 行内图标按钮，`menu` = 菜单项）。
 * 该 area 没有贡献时 `AreaMount` 零残留，不占布局、不撑操作栏。
 */
export function EntryListPluginActions({
  entry,
  variant = "row",
  className,
}: {
  entry: Entry;
  variant?: AreaEntryVariant;
  className?: string;
}) {
  return (
    <AreaMount
      area="entry.list.actions"
      variant={variant}
      selection={{ entryIds: [entry.id] }}
      className={className}
    />
  );
}
