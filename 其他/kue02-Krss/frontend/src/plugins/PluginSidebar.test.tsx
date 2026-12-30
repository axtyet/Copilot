import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, render } from "@testing-library/react";
import { PluginSidebar } from "./PluginSidebar";
import type { PluginContribution } from "./types";

/**
 * `PluginSidebar` 通用侧栏/来源区块挂点容器：
 *  - 无贡献时整块返回 null，不画容器、不挂载 Slot/Panel；
 *  - 动作贡献交给 `PluginSlot`，沙箱面板交给 `PluginPanel`，两类口径各自沿用既有实现。
 */

const state = vi.hoisted(() => ({
  contributions: [] as PluginContribution[],
  slotMock: vi.fn(),
  panelMock: vi.fn(),
}));

vi.mock("./useContributions", () => ({
  useContributions: () => state.contributions,
}));

vi.mock("./PluginSlot", () => ({
  PluginSlot: (props: unknown) => {
    state.slotMock(props);
    return null;
  },
}));

vi.mock("./PluginPanel", () => ({
  PluginPanel: (props: unknown) => {
    state.panelMock(props);
    return null;
  },
}));

afterEach(() => {
  cleanup();
  state.contributions = [];
  state.slotMock.mockClear();
  state.panelMock.mockClear();
});

function actionContribution(overrides: Partial<PluginContribution> = {}): PluginContribution {
  return {
    plugin: "demo",
    id: "open",
    surface: "reader.sidebar",
    action: "open",
    label: "打开",
    selection: "none",
    ...overrides,
  };
}

describe("PluginSidebar", () => {
  it("无贡献 → 整块返回 null，不挂载 Slot/Panel", () => {
    const { container } = render(
      <PluginSidebar surface="reader.sidebar" entry={{ id: "e1" }} />,
    );

    expect(container.innerHTML).toBe("");
    expect(state.slotMock).not.toHaveBeenCalled();
    expect(state.panelMock).not.toHaveBeenCalled();
  });

  it("只有动作贡献 → 只挂 PluginSlot，透传 surface 与 selection", () => {
    state.contributions = [actionContribution({ surface: "add-feed.source" })];

    render(
      <PluginSidebar surface="add-feed.source" entry={{ id: "" }} selection={{}} />,
    );

    expect(state.slotMock).toHaveBeenCalledTimes(1);
    expect(state.panelMock).not.toHaveBeenCalled();
    expect(state.slotMock.mock.calls[0]?.[0]).toMatchObject({
      surface: "add-feed.source",
      selection: {},
    });
  });

  it("只有沙箱面板贡献 → 只挂 PluginPanel，透传 entry 与 surface", () => {
    state.contributions = [
      {
        plugin: "demo",
        id: "panel",
        surface: "entry.detail.sidebar",
        action: "",
        label: "面板",
        selection: "none",
        page: "panel.html",
      },
    ];

    render(
      <PluginSidebar
        surface="entry.detail.sidebar"
        entry={{ id: "e9" }}
        selection={{ entryIds: ["e9"] }}
      />,
    );

    expect(state.panelMock).toHaveBeenCalledTimes(1);
    expect(state.slotMock).not.toHaveBeenCalled();
    expect(state.panelMock.mock.calls[0]?.[0]).toMatchObject({
      surface: "entry.detail.sidebar",
      entry: { id: "e9" },
    });
  });

  it("两类都有 → Slot 与 Panel 都挂", () => {
    state.contributions = [
      actionContribution({ id: "act" }),
      {
        plugin: "demo",
        id: "panel",
        surface: "reader.sidebar",
        action: "",
        label: "面板",
        selection: "none",
        page: "panel.html",
      },
    ];

    render(<PluginSidebar surface="reader.sidebar" entry={{ id: "e1" }} />);

    expect(state.slotMock).toHaveBeenCalledTimes(1);
    expect(state.panelMock).toHaveBeenCalledTimes(1);
  });

  it("op 为 hide / replace 的项不算动作贡献，整块不挂 Slot", () => {
    state.contributions = [
      {
        plugin: "demo",
        id: "hide",
        surface: "reader.sidebar",
        action: "",
        label: "顶掉宿主控件",
        selection: "none",
        op: "hide",
      },
    ];

    render(<PluginSidebar surface="reader.sidebar" entry={{ id: "e1" }} />);

    expect(state.slotMock).not.toHaveBeenCalled();
    expect(state.panelMock).not.toHaveBeenCalled();
  });
});
