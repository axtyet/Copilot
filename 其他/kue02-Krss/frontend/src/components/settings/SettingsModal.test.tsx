import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";

import {
  SETTINGS_TAB_GROUPS,
  SETTINGS_TAB_ORDER,
  SettingsModal,
} from "./SettingsModal";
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
vi.mock("./tabs/AboutDataSettings", () => ({ AboutDataSettings: () => <div>tab-about-data</div> }));
vi.mock("./tabs/AppearanceSettings", () => ({ AppearanceSettings: () => <div>tab-appearance</div> }));
vi.mock("./tabs/NetworkSettings", () => ({ NetworkSettings: () => <div>tab-network</div> }));
vi.mock("./tabs/AISettings", () => ({ AISettings: () => <div>tab-ai</div> }));
vi.mock("./tabs/PluginsSettings", () => ({ PluginsSettings: () => <div>tab-plugins</div> }));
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
    useSettingsModalStore.getState().openWithTab("about-data");

    render(<SettingsModal open onOpenChange={() => {}} />);

    expect(await screen.findByText("tab-about-data")).toBeTruthy();
    expect(screen.queryByText("tab-general")).toBeNull();
  });

  it("旧深链 about / data 都落到合并页「关于与数据」", async () => {
    useSettingsModalStore.getState().openWithTab("about");
    render(<SettingsModal open onOpenChange={() => {}} />);
    expect(await screen.findByText("tab-about-data")).toBeTruthy();

    cleanup();
    useSettingsModalStore.setState({ open: false, initialTab: null });
    useSettingsModalStore.getState().openWithTab("data");
    render(<SettingsModal open onOpenChange={() => {}} />);
    expect(await screen.findByText("tab-about-data")).toBeTruthy();
  });

  it("预置的 tab 是一次性的：消费掉之后再次打开回到「通用」", async () => {
    useSettingsModalStore.getState().openWithTab("about-data");
    const view = render(<SettingsModal open onOpenChange={() => {}} />);
    await screen.findByText("tab-about-data");
    expect(useSettingsModalStore.getState().initialTab).toBeNull();

    view.rerender(<SettingsModal open={false} onOpenChange={() => {}} />);
    view.rerender(<SettingsModal open onOpenChange={() => {}} />);

    expect(await screen.findByText("tab-general")).toBeTruthy();
  });

  it("弹窗已经开着时再请求切页，也会切过去（点提示前用户可能正开着设置）", async () => {
    const view = render(<SettingsModal open onOpenChange={() => {}} />);
    await screen.findByText("tab-general");

    // 模拟 toast 的 onPress：open 已经是 true，只有 initialTab 变化
    useSettingsModalStore.getState().openWithTab("about-data");
    view.rerender(<SettingsModal open onOpenChange={() => {}} />);

    await waitFor(() => expect(screen.getByText("tab-about-data")).toBeTruthy());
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

  it("外观 / 订阅与文件夹 / AI 用分栏内容区，其余页签仍走整页滚动", async () => {
    useSettingsModalStore.getState().openWithTab("appearance");
    const view = render(<SettingsModal open onOpenChange={() => {}} />);
    expect(await screen.findByText("tab-appearance")).toBeTruthy();
    expect(screen.getByTestId("settings-content").getAttribute("data-layout")).toBe("split");

    view.unmount();
    useSettingsModalStore.setState({ open: false, initialTab: null });
    useSettingsModalStore.getState().openWithTab("ai");
    const aiView = render(<SettingsModal open onOpenChange={() => {}} />);
    expect(await screen.findByText("tab-ai")).toBeTruthy();
    expect(screen.getByTestId("settings-content").getAttribute("data-layout")).toBe("split");
    aiView.unmount();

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

    const aboutTab = screen.getByText("settings.about_data");
    fireEvent.click(aboutTab);

    await waitFor(() => expect(screen.getByText("tab-about-data")).toBeTruthy());
  });

  it("侧栏按偏好 / 内容 / 系统三组渲染，组标题不可点选、与组容器关联", async () => {
    render(<SettingsModal open onOpenChange={() => {}} />);
    await screen.findByText("tab-general");

    const groups = screen.getAllByRole("group");
    expect(groups).toHaveLength(3);

    const expectedHeadings = [
      { id: "preferences", label: "settings.nav_group_preferences", buttons: ["settings.appearance", "settings.general", "settings.ai"] },
      { id: "content", label: "settings.nav_group_content", buttons: ["settings.subscriptions_and_folders", "settings.recommend_tags", "automation.title", "plugins.title", "settings.credentials"] },
      { id: "system", label: "settings.nav_group_system", buttons: ["settings.network", "settings.advanced", "settings.about_data"] },
    ];

    expectedHeadings.forEach((expected, index) => {
      const group = groups[index];
      expect(group).toBeDefined();
      if (!group) return;
      expect(group.getAttribute("aria-labelledby")).toBe(
        `settings-nav-group-${expected.id}`,
      );
      const heading = screen.getByText(expected.label);
      // 组标题只是分组标识：不是按钮、不可聚焦、不带交互角色
      expect(heading.tagName).not.toBe("BUTTON");
      expect(heading.getAttribute("role")).toBeNull();
      expect(heading.hasAttribute("tabindex")).toBe(false);

      const labels = within(group).getAllByRole("button").map((btn) => btn.textContent);
      expect(labels).toEqual(expected.buttons);
    });
  });

  it("子级 HeroUI AlertDialog 打开时按 Esc 先不关闭设置窗", async () => {
    const onOpenChange = vi.fn();
    render(<SettingsModal open onOpenChange={onOpenChange} />);
    await screen.findByText("tab-general");

    // 模拟设置页内 HeroUI AlertDialog（如清理缓存弹层）portal 到 body 的节点
    const alertDialog = document.createElement("div");
    alertDialog.setAttribute("role", "alertdialog");
    alertDialog.textContent = "清理缓存…";
    document.body.appendChild(alertDialog);

    fireEvent.keyDown(document, { key: "Escape" });

    expect(onOpenChange).not.toHaveBeenCalled();

    alertDialog.remove();
    fireEvent.keyDown(document, { key: "Escape" });
    await waitFor(() => expect(onOpenChange).toHaveBeenCalledWith(false));
  });

  it("子级 react-aria 弹层（宿主声明式下拉）打开时按 Esc 先不关闭设置窗", async () => {
    const onOpenChange = vi.fn();
    render(<SettingsModal open onOpenChange={onOpenChange} />);
    await screen.findByText("tab-general");

    const ariaDialog = document.createElement("div");
    ariaDialog.setAttribute("role", "dialog");
    ariaDialog.setAttribute("data-rac", "");
    ariaDialog.textContent = "选择分享目标…";
    document.body.appendChild(ariaDialog);

    fireEvent.keyDown(document, { key: "Escape" });
    expect(onOpenChange).not.toHaveBeenCalled();

    ariaDialog.remove();
    fireEvent.keyDown(document, { key: "Escape" });
    await waitFor(() => expect(onOpenChange).toHaveBeenCalledWith(false));
  });
});

describe("设置标签分组与顺序", () => {
  it("SETTINGS_TAB_ORDER 由三组 flatten 得到，共 11 个标签", () => {
    expect(SETTINGS_TAB_ORDER).toEqual([
      "appearance",
      "general",
      "ai",
      "feeds-folders",
      "recommend-tags",
      "automation",
      "plugins",
      "credentials",
      "network",
      "advanced",
      "about-data",
    ]);
    expect(SETTINGS_TAB_GROUPS.flatMap((group) => group.tabs)).toEqual(SETTINGS_TAB_ORDER);
  });
});
