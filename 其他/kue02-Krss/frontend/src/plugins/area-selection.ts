import type { AreaContribution } from "./areas";
import type { PluginSelection } from "./types";

/**
 * 贡献要求的选区是否满足（与旧轨 `PluginSlot` 同口径）。
 *
 * 单独放一个模块：`AreaHost.tsx` 只导出组件，react-refresh 不喜欢同一文件里
 * 既导出组件又导出别的东西。
 */
export function fitsAreaSelection(
  contribution: AreaContribution,
  selection: PluginSelection,
): boolean {
  const kind = contribution.selection ?? "none";
  if (kind === "none") return true;
  const count = (selection.entryIds?.length ?? 0) + (selection.feedIds?.length ?? 0);
  if (kind === "single") return count === 1;
  if (kind === "multi") return count >= 1;
  return true;
}
