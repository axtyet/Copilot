import { create } from "zustand";
import type { AreaContribution, DataPayload, ModalSpec, PageModalSpec } from "./areas";
import type { FormSpec, LinkResultSpec, PanelSpec } from "./declarative";
import type { ActionResponse, PluginSelection } from "./types";

/**
 * K0 · F1 area 宿主的「当前弹出的那几层」。
 *
 * 为什么必须是全局 store 而不是挂在触发器自己的 `useState` 上：贡献最常出现在
 * **右键菜单**里 —— 菜单一点就关、整棵子树被 Radix `Presence` 卸载（与旧轨
 * `pendingAction.ts` 踩的是同一个坑）。挂在触发器里的模态框会跟着菜单一起消失，
 * 用户点了「订阅源健康检查」什么也看不到。所以触发器只负责往这里压一层，
 * 真正的容器由 App 顶层的 `AreaHostDialog` 画。
 *
 * 用**栈**而不是单值：数据源面板（模态框）里的行内动作还可能再弹一层模态框 / 确认框，
 * 关掉上面那层要回到下面的数据源面板，而不是整个收工。
 */
export type AreaView =
  /** 插件贡献的模态框 / 动作返回 `kind: "modal"` */
  | { kind: "modal"; plugin: string; spec: ModalSpec }
  /** 动作返回 `kind: "pageModal"`：顶层 PluginModal + 沙箱页面（插件 ui 目录相对页） */
  | {
      kind: "pageModal";
      plugin: string;
      spec: PageModalSpec;
      /** 插件声明的权限（后端 `Meta.Permissions`）：沙箱页的 bridge 靠它过 `can()` 声明闸 */
      permissions?: readonly string[];
    }
  /** 动作返回 `kind: "formModal"`：顶层 PluginModal + 宿主原生动态表单，提交沿用触发时的 surface/selection */
  | {
      kind: "formModal";
      plugin: string;
      spec: FormSpec;
      surface: string;
      selection: PluginSelection;
      permissions?: readonly string[];
    }
  /** 动作返回 `kind: "linkResult"`：顶层 PluginModal + 宿主原生链接结果（复制/安全打开） */
  | { kind: "linkResult"; plugin: string; spec: LinkResultSpec }
  /** 动作返回 `kind: "panel"`：顶层模态框里渲染宿主声明式面板（设置卡片内嵌不走这条栈） */
  | {
      kind: "panel";
      plugin: string;
      spec: PanelSpec;
      action: string;
      surface: string;
      selection: PluginSelection;
    }
  /** 数据源面板（贡献带 `query`） */
  | { kind: "query"; plugin: string; contribution: AreaContribution; selection: PluginSelection }
  /** 旧轨认识的结果（`ActionResultView` 画），含宿主不认识的 kind */
  | { kind: "result"; plugin: string; response: ActionResponse }
  /** 动作返回 `kind: "data"`，但当前不在数据源面板里：只把这批行画出来 */
  | { kind: "data"; plugin: string; payload: DataPayload }
  /** 宿主的提示 / 错误态（文案已在压栈前解析好） */
  | { kind: "notice"; title: string; description?: string; tone: "info" | "danger" }
  /** 宿主确认框（贡献 / 行内动作带 `confirm`） */
  | { kind: "confirm"; message: string; onConfirm: () => void }
  /** 参数表单（贡献带 `fields`） */
  | { kind: "form"; plugin: string; contribution: AreaContribution; selection: PluginSelection };

interface AreaHostStore {
  stack: AreaView[];
  push: (view: AreaView) => void;
  pop: () => void;
  clear: () => void;
}

export const useAreaHostStore = create<AreaHostStore>((set) => ({
  stack: [],
  push: (view) => set((state) => ({ stack: [...state.stack, view] })),
  pop: () => set((state) => ({ stack: state.stack.slice(0, -1) })),
  clear: () => set({ stack: [] }),
}));

/** 给菜单项 / 按钮这类「不在 React 事件回调里也能拿 store」的地方用 */
export function openAreaView(view: AreaView) {
  useAreaHostStore.getState().push(view);
}

export function closeAreaView() {
  useAreaHostStore.getState().pop();
}
