import { create } from "zustand";

/**
 * 条目栏「查看选项」浮层的打开状态与锚点。
 *
 * 之前浮层挂在 `EntryViewOptions`（EntryListHeader 内）里：文章视图切布局 / 切推入方向 /
 * 拨「正文覆盖条目栏」会触发 ThreeColumnLayout 换分支，EntryList 整棵卸载重挂，
 * 浮层也跟着卸载，只能靠短窗口「续开」补偿，仍会关闭/闪动。
 *
 * 现在按本项目弹层的既有做法（filter-editor-store / settings-modal-store）把打开状态
 * 提到 zustand store，浮层本体常驻挂载在 App 顶层（`EntryViewOptionsPanel`），
 * 触发按钮只负责登记锚点与开关：
 * - 触发按钮重挂不会卸载浮层；新实例 mount 时 `register` 递增代数并清掉孤儿清理定时器，
 *   浮层沿用同一份打开状态与固定坐标；
 * - 锚点在打开瞬间按触发按钮的 viewport rect 算成 fixed 坐标并夹在视口内，之后内容怎么变
 *   都不重算，x/y 不跳；宽度固定 `ENTRY_VIEW_OPTIONS_PANEL_WIDTH`，高度随视图选项自适应并设上限。
 */

export type EntryViewOptionsView =
  | "recommended"
  | "allview"
  | "article"
  | "picture"
  | "notification"
  | "social"
  | "video"
  | "podcast"
  | "favorites";

/** 浮层固定宽度（px）：既是 inline width，也是打开时把浮层夹在视口内的计算基准 */
export const ENTRY_VIEW_OPTIONS_PANEL_WIDTH = 300;

/** 浮层顶边与触发按钮底边的间隙（px） */
const PANEL_GAP = 4;
/** 与视口左右边缘的最小留白（px） */
const VIEWPORT_MARGIN = 8;

/**
 * 触发按钮真正离开页面（不是布局重排重挂）后的孤儿兜底关闭延迟。
 * EntryList 重挂时新实例会在 400ms 内 `register`（实测约 16ms），定时器被清掉、面板不动；
 * 只有整块列表导航走、没有新实例接替时才靠它收掉浮层。外部点击/切视图另有即时关闭路径。
 */
const ORPHAN_CLOSE_MS = 400;

export interface EntryViewOptionsAnchor {
  /** fixed 定位的 left（px），打开瞬间按触发按钮 rect 与视口宽度算出 */
  left: number;
  /** fixed 定位的 top（px），触发按钮底边 + 间隙 */
  top: number;
}

interface EntryViewOptionsStore {
  open: boolean;
  view: EntryViewOptionsView | null;
  order: readonly string[];
  anchor: EntryViewOptionsAnchor | null;
  triggerEl: HTMLButtonElement | null;
  /** 触发按钮挂载实例代数：`register` 递增，用来判断上一实例的孤儿清理是否已过时 */
  registration: number;
  openPanel: (
    view: EntryViewOptionsView,
    order: readonly string[],
    triggerEl: HTMLButtonElement,
  ) => void;
  closePanel: () => void;
  register: (
    view: EntryViewOptionsView,
    triggerEl?: HTMLButtonElement | null,
  ) => void;
  unregister: (view: EntryViewOptionsView) => void;
}

let orphanTimer: ReturnType<typeof setTimeout> | null = null;

function clearOrphanTimer() {
  if (orphanTimer !== null) {
    clearTimeout(orphanTimer);
    orphanTimer = null;
  }
}

const CLOSED_STATE = {
  open: false,
  view: null,
  order: [] as readonly string[],
  anchor: null,
  triggerEl: null,
} as const;

export const useEntryViewOptionsStore = create<EntryViewOptionsStore>(
  (set, get) => ({
    ...CLOSED_STATE,
    registration: 0,

    openPanel: (view, order, triggerEl) => {
      clearOrphanTimer();
      const rect = triggerEl.getBoundingClientRect();
      const viewportWidth =
        typeof window !== "undefined" ? window.innerWidth : 0;
      const maxLeft =
        viewportWidth > 0
          ? Math.max(
              VIEWPORT_MARGIN,
              viewportWidth - ENTRY_VIEW_OPTIONS_PANEL_WIDTH - VIEWPORT_MARGIN,
            )
          : rect.left;
      const left = Math.max(VIEWPORT_MARGIN, Math.min(rect.left, maxLeft));
      set({
        open: true,
        view,
        order: [...order],
        anchor: { left, top: rect.bottom + PANEL_GAP },
        triggerEl,
      });
    },

    closePanel: () => {
      clearOrphanTimer();
      set({ ...CLOSED_STATE });
    },

    register: (view, triggerEl) => {
      clearOrphanTimer();
      const state = get();
      const registration = state.registration + 1;
      if (state.open && state.view !== view) {
        // 真的切了视图（新视图的条目栏挂上来了）：旧视图的浮层直接收掉
        set({ ...CLOSED_STATE, registration });
        return;
      }
      // 重挂后的新按钮接替 anchor 元素引用（Esc 关闭时把焦点还给它）
      if (state.open && state.view === view && triggerEl) {
        set({ registration, triggerEl });
        return;
      }
      set({ registration });
    },

    unregister: (view) => {
      const state = get();
      if (!state.open || state.view !== view) return;
      const registration = state.registration;
      clearOrphanTimer();
      orphanTimer = setTimeout(() => {
        orphanTimer = null;
        const current = get();
        if (
          current.open &&
          current.view === view &&
          current.registration === registration
        ) {
          set({ ...CLOSED_STATE });
        }
      }, ORPHAN_CLOSE_MS);
    },
  }),
);
