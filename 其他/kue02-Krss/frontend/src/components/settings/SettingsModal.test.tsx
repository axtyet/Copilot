import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";

import { SettingsModal } from "./SettingsModal";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import { useUpdateCheckStore } from "@/stores/update-check-store";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
    i18n: { language: "zh" },
  }),
}));

/**
 * 只测「打开时落在哪个页」这条路径 —— 各 tab 的内容由它们自己的测试覆盖。
 * 所有 tab 组件都打桩成带 id 的空节点，避免把整个设置面板的依赖拖进来。
 */
vi.mock("./tabs/GeneralSettings", () => ({ GeneralSettings: () => <div>tab-general</div> }));
vi.mock("./tabs/AboutSettings", () => ({ AboutSettings: () => <div>tab-about</div> }));
vi.mock("./tabs/AppearanceSettings", () => ({ AppearanceSettings: () => <div>tab-appearance</div> }));
vi.mock("./tabs/NetworkSettings", () => ({ NetworkSettings: () => <div>tab-network</div> }));
vi.mock("./tabs/AISettings", () => ({ AISettings: () => <div>tab-ai</div> }));
vi.mock("./tabs/PluginsSettings", () => ({ PluginsSettings: () => <div>tab-plugins</div> }));
vi.mock("./tabs/DataSettings", () => ({ DataSettings: () => <div>tab-data</div> }));
vi.mock("./tabs/FeedsSettings", () => ({ FeedsSettings: () => <div>tab-feeds</div> }));
vi.mock("./tabs/FoldersSettings", () => ({ FoldersSettings: () => <div>tab-folders</div> }));
vi.mock("./tabs/AutomationSettings", () => ({ AutomationSettings: () => <div>tab-automation</div> }));
vi.mock("./tabs/AdvancedSettings", () => ({ AdvancedSettings: () => <div>tab-advanced</div> }));
// 「订阅与文件夹」分段标签需要真实数量；测试里给稳定数据，避免依赖 QueryClientProvider。
vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({
    data: [{ id: "feed-1" }, { id: "feed-2" }],
    isPending: false,
  }),
}));
vi.mock("@/hooks/useFolders", () => ({
  useFolders: () => ({
    data: [{ id: "folder-1" }],
    isPending: false,
  }),
}));

describe("SettingsModal 打开时落在哪个 tab", () => {
  beforeEach(() => {
    useSettingsModalStore.setState({ open: false, initialTab: null });
    useUpdateCheckStore.getState().reset();
  });

  afterEach(() => {
    cleanup();
    useSettingsModalStore.setState({ open: false, initialTab: null });
    useUpdateCheckStore.getState().reset();
  });

  it("默认打开「通用」", async () => {
    render(<SettingsModal open onOpenChange={() => {}} />);
    expect(await screen.findByText("tab-general")).toBeTruthy();
  });

  it("openWithTab 让弹窗直接落在指定页（右下角提示点一次就到位）", async () => {
    useSettingsModalStore.getState().openWithTab("about");

    render(<SettingsModal open onOpenChange={() => {}} />);

    expect(await screen.findByText("tab-about")).toBeTruthy();
    expect(screen.queryByText("tab-general")).toBeNull();
  });

  it("预置的 tab 是一次性的：消费掉之后再次打开回到「通用」", async () => {
    useSettingsModalStore.getState().openWithTab("about");
    const view = render(<SettingsModal open onOpenChange={() => {}} />);
    await screen.findByText("tab-about");
    expect(useSettingsModalStore.getState().initialTab).toBeNull();

    view.rerender(<SettingsModal open={false} onOpenChange={() => {}} />);
    view.rerender(<SettingsModal open onOpenChange={() => {}} />);

    expect(await screen.findByText("tab-general")).toBeTruthy();
  });

  it("弹窗已经开着时再请求切页，也会切过去（点提示前用户可能正开着设置）", async () => {
    const view = render(<SettingsModal open onOpenChange={() => {}} />);
    await screen.findByText("tab-general");

    // 模拟 toast 的 onPress：open 已经是 true，只有 initialTab 变化
    useSettingsModalStore.getState().openWithTab("about");
    view.rerender(<SettingsModal open onOpenChange={() => {}} />);

    await waitFor(() => expect(screen.getByText("tab-about")).toBeTruthy());
  });

  it("关闭时顺手收掉更新详情弹窗（否则下次进关于页会自己弹出来）", async () => {
    useUpdateCheckStore.getState().setDetailOpen(true);
    const view = render(<SettingsModal open onOpenChange={() => {}} />);

    view.rerender(<SettingsModal open={false} onOpenChange={() => {}} />);

    await waitFor(() => expect(useUpdateCheckStore.getState().detailOpen).toBe(false));
  });

  it("「订阅与文件夹」合并页：侧栏一个入口，顶部两分段切换", async () => {
    render(<SettingsModal open onOpenChange={() => {}} />);
    await screen.findByText("tab-general");

    // 侧栏只剩合并后的一个入口
    expect(screen.queryByText("settings.subscriptions")).toBeNull();
    expect(screen.queryByText("settings.folders")).toBeNull();
    const mergedTab = screen.getByText("settings.subscriptions_and_folders");
    fireEvent.click(mergedTab);
    expect(await screen.findByText("tab-feeds")).toBeTruthy();

    // 顶部通栏分段带真实数量，且内容区交给分栏布局（固定子标签 + 独立滚动）
    expect(screen.getByRole("tab", { name: "settings.subscriptions 2" })).toBeTruthy();
    expect(screen.getByRole("tab", { name: "settings.folders 1" })).toBeTruthy();
    expect(screen.getByTestId("settings-content").getAttribute("data-layout")).toBe("split");

    // 切到文件夹分段
    fireEvent.click(screen.getByRole("tab", { name: "settings.folders 1" }));
    expect(await screen.findByText("tab-folders")).toBeTruthy();
    fireEvent.click(screen.getByRole("tab", { name: "settings.subscriptions 2" }));
    expect(await screen.findByText("tab-feeds")).toBeTruthy();
  });

  it("旧深链 feeds / folders 落到合并页并切到对应分段", async () => {
    useSettingsModalStore.getState().openWithTab("folders");
    const view = render(<SettingsModal open onOpenChange={() => {}} />);
    expect(await screen.findByText("tab-folders")).toBeTruthy();
    expect(
      screen.getByRole("tab", { name: "settings.folders 1" }).getAttribute("data-state"),
    ).toBe("active");

    view.unmount();
    useSettingsModalStore.setState({ open: false, initialTab: null });
    useSettingsModalStore.getState().openWithTab("feeds");
    render(<SettingsModal open onOpenChange={() => {}} />);
    expect(await screen.findByText("tab-feeds")).toBeTruthy();
    expect(
      screen.getByRole("tab", { name: "settings.subscriptions 2" }).getAttribute("data-state"),
    ).toBe("active");
  });

  it("外观 / 订阅与文件夹用分栏内容区，其余页签仍走整页滚动", async () => {
    useSettingsModalStore.getState().openWithTab("appearance");
    const view = render(<SettingsModal open onOpenChange={() => {}} />);
    expect(await screen.findByText("tab-appearance")).toBeTruthy();
    expect(screen.getByTestId("settings-content").getAttribute("data-layout")).toBe("split");

    view.unmount();
    useSettingsModalStore.setState({ open: false, initialTab: null });
    useSettingsModalStore.getState().openWithTab("general");
    render(<SettingsModal open onOpenChange={() => {}} />);
    expect(await screen.findByText("tab-general")).toBeTruthy();
    const content = screen.getByTestId("settings-content");
    expect(content.getAttribute("data-layout")).toBe("scroll");
    expect(content.className).toContain("overflow-auto");
  });

  it("点侧栏切页仍然有效（预置逻辑不能盖掉手动切换）", async () => {
    render(<SettingsModal open onOpenChange={() => {}} />);
    await screen.findByText("tab-general");

    const aboutTab = screen.getAllByText("settings.about")[0];
    expect(aboutTab).toBeTruthy();
    if (aboutTab) fireEvent.click(aboutTab);

    await waitFor(() => expect(screen.getByText("tab-about")).toBeTruthy());
  });
});
