import { useMemo } from "react";
import { PluginPanel } from "./PluginPanel";
import { PluginSlot } from "./PluginSlot";
import { useContributions } from "./useContributions";
import type { PluginPanelEntry } from "./panelSpec";
import type { PluginBridgeFeed } from "./bridge";
import type { PluginSelection } from "./types";
import type { Surface } from "./surfaces";

export interface PluginSidebarProps {
  /** 挂点名（reader.sidebar / entry.detail.sidebar / add-feed.source 等） */
  surface: Surface;
  /** 富面板 match 谓词用的当前条目身份；无条目上下文的挂点传空对象 */
  entry: PluginPanelEntry;
  /** 动作入口的选中态上下文；无选中对象传 `{}` */
  selection?: PluginSelection;
  /** 订阅上下文（可选，随 host:init 带给沙箱面板） */
  feed?: PluginBridgeFeed;
}

/**
 * 通用「侧栏区块」挂点容器（add-feed.source / reader.sidebar / entry.detail.sidebar）。
 *
 * 一个 surface 上的贡献按既有两类拆分渲染，不引入新的贡献协议：
 *   - 带 `page` 的沙箱面板 → {@link PluginPanel}（match 谓词 / order / 高度沿用既有口径）；
 *   - 其余动作贡献 → {@link PluginSlot} 工具栏按钮（参数表单 / 确认 / 声明式 Modal /
 *     页面模态都走既有动作结果链，宿主不写死任何插件逻辑）。
 *
 * 两类都没有时整块返回 null：不画容器、不留占位、不改变宿主现有布局。
 */
export function PluginSidebar({ surface, entry, selection, feed }: PluginSidebarProps) {
  const contributions = useContributions(surface);

  const { hasActions, hasPanels } = useMemo(() => {
    let actions = false;
    let panels = false;
    for (const item of contributions) {
      // 与 PluginSlot 同口径：`op` 为 hide / replace 的项是「顶掉宿主控件」，不在此追加渲染。
      if (item.page) {
        panels = true;
      } else if (!item.op) {
        actions = true;
      }
    }
    return { hasActions: actions, hasPanels: panels };
  }, [contributions]);

  if (!hasActions && !hasPanels) return null;

  return (
    <div className="flex flex-col gap-3">
      {hasActions && (
        <div className="flex flex-wrap items-center gap-2">
          <PluginSlot
            surface={surface}
            variant="toolbar"
            selection={selection ?? {}}
          />
        </div>
      )}
      {hasPanels && <PluginPanel surface={surface} entry={entry} feed={feed} />}
    </div>
  );
}
