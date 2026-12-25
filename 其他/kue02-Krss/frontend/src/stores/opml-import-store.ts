import { create } from "zustand";

/**
 * 「导入订阅源」（OPML）弹窗开关。
 *
 * 入口在侧栏加号菜单里（SidebarHeader），弹窗挂在 App 顶层 —— 和设置/编辑订阅弹窗
 * 同一套做法：桌面端侧栏只在第一栏、移动端侧栏装在 Sheet 里，挂侧栏内部会跟着卸载。
 */
interface OpmlImportStore {
  open: boolean;
  openDialog: () => void;
  setOpen: (open: boolean) => void;
}

export const useOpmlImportStore = create<OpmlImportStore>((set) => ({
  open: false,
  openDialog: () => set({ open: true }),
  setOpen: (open) => set({ open }),
}));
