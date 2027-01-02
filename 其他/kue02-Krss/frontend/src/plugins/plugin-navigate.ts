import { useSettingsModalStore } from "@/stores/settings-modal-store";
import type { PluginNavigateTarget } from "./types";

export type { PluginNavigateTarget };

export interface PluginNavigateDeps {
  /** 选中条目（主内容区列表上下文；面板 / 页面模态框这类没有列表的入口可不传） */
  selectEntry?: (entryId: string) => void;
  /** 切到同插件的另一个视图；宿主先补 owner 前缀再交给路由 */
  openView?: (viewId: string) => void;
}

/**
 * 解析动作回执 / bridge 报文里的导航目标：只认 viewId / entryId / settings 三个键，
 * 去空白、丢掉空串；三类都空 ⇒ null（视同没带导航）。后端已做过形状与归属校验，
 * 这里是前端第二道类型边界，坏形状不会漏进导航工厂。
 */
export function parsePluginNavigateTarget(
  raw: unknown,
): PluginNavigateTarget | null {
  if (typeof raw !== "object" || raw === null) return null;
  const record = raw as Record<string, unknown>;
  const viewId =
    typeof record.viewId === "string" ? record.viewId.trim() : "";
  const entryId =
    typeof record.entryId === "string" ? record.entryId.trim() : "";
  const settings = record.settings === true;
  if (viewId === "" && entryId === "" && !settings) return null;
  const target: PluginNavigateTarget = {};
  if (viewId) target.viewId = viewId;
  if (entryId) target.entryId = entryId;
  if (settings) target.settings = true;
  return target;
}

/**
 * 主视图 / 面板 / 页面模态框共用的 navigate 处理器。
 *
 * 优先级：entryId → settings → viewId（这是共享工厂的既有行为；沙箱 bridge 的
 * `handleNavigate` 历史顺序为 viewId → entryId → settings，两套入口分别保持各自语义）。
 * 没有列表上下文的入口只接 settings 这条 store 调用；entryId / viewId 在该上下文
 * 没有对应依赖时静默忽略，与旧「没接 onNavigate 就丢掉」的行为一致。
 */
export function createPluginNavigate(deps: PluginNavigateDeps) {
  return (target: PluginNavigateTarget): void => {
    if (target.entryId) {
      deps.selectEntry?.(target.entryId);
      return;
    }
    if (target.settings) {
      useSettingsModalStore.getState().openWithTab("plugins");
      return;
    }
    if (target.viewId) {
      deps.openView?.(target.viewId);
    }
  };
}
