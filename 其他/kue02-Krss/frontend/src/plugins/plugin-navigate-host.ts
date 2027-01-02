import { parsePluginNavigateTarget } from "./plugin-navigate";
import type { PluginInvokeResult, PluginNavigateTarget } from "./types";

/**
 * 宿主 navigate 注册点（声明式动作链路）。
 *
 * 声明式 area 动作没有沙箱 iframe，导航目标走动作回执 `result.navigate`，不经 bridge 报文；
 * AreaHost / 旧轨动作链路调到这里，真正的 `selectEntry` / `openView` 依赖只有 App 根节点拿得到，
 * 启动时注册一次。挂点侧保持纯函数，不引路由 / 查询 hook，单测里没注册就是静默忽略，
 * 与旧「没接 onNavigate 就丢掉」的行为一致。
 *
 * `ownerPluginId` = 贡献归属插件：注册方补 owner 前缀（`<plugin>:<viewId>`）并校验该视图确实
 * 属于本插件；越权 / 未知视图不进宿主路由。
 */
type HostNavigate = (target: PluginNavigateTarget, ownerPluginId?: string) => void;

let hostNavigate: HostNavigate | null = null;

/** App 根节点注册宿主导航处理器；传 null 解绑（热更新 / 卸载场景）。 */
export function registerPluginHostNavigate(fn: HostNavigate | null): void {
  hostNavigate = fn;
}

/** 动作链路请求宿主跳转；没有注册处理器时静默忽略。 */
export function requestPluginNavigate(
  target: PluginNavigateTarget,
  ownerPluginId?: string,
): void {
  hostNavigate?.(target, ownerPluginId);
}

/**
 * 消费动作回执里的 `navigate`：形状边界与 owner 校验统一走这里。
 * AreaHost runner/formModal、旧轨 useInvokePluginAction 以及直接调用 invokePluginAction
 * 的声明式面板 / 设置表单 / 结果弹窗 / 收藏扫码入口都调用它，避免某条旧轨静默丢弃回执导航。
 */
export function dispatchPluginResultNavigate(
  result: Pick<PluginInvokeResult, "navigate"> | null | undefined,
  ownerPluginId?: string,
): void {
  const navigate = parsePluginNavigateTarget(result?.navigate);
  if (navigate) requestPluginNavigate(navigate, ownerPluginId);
}
