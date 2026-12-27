import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { PluginTasksPanel } from "./PluginTasksPanel";
import type { PluginTask } from "./types";

const mocks = vi.hoisted(() => ({
  fetchPluginTasks: vi.fn(),
  cancelPluginTask: vi.fn(),
  showToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));
vi.mock("@/stores/toast-store", () => ({ showToast: mocks.showToast }));
vi.mock("./api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./api")>()),
  fetchPluginTasks: mocks.fetchPluginTasks,
  cancelPluginTask: mocks.cancelPluginTask,
}));

function task(over: Partial<PluginTask>): PluginTask {
  return {
    id: "t1",
    pluginId: "p1",
    handler: "summarize",
    status: "running",
    progress: 40,
    createdAt: "",
    updatedAt: "",
    ...over,
  };
}

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("PluginTasksPanel", () => {
  it("空任务清单时不渲染面板", async () => {
    mocks.fetchPluginTasks.mockResolvedValue([]);
    render(<PluginTasksPanel pluginId="p1" />);
    await waitFor(() => expect(mocks.fetchPluginTasks).toHaveBeenCalledWith("p1"));
    // 等首屏查询 settle 后面板仍为空：轮询断言而非同步取节点
    await waitFor(() =>
      expect(document.querySelector('[data-slot="plugin-tasks"]')).toBeNull(),
    );
  });

  it("拉取失败（插件已卸载 / 404）时不渲染面板、不卡住错误态", async () => {
    mocks.fetchPluginTasks.mockRejectedValue(new Error("404 not found"));
    render(<PluginTasksPanel pluginId="p1" />);
    await waitFor(() => expect(mocks.fetchPluginTasks).toHaveBeenCalled());
    await waitFor(() =>
      expect(document.querySelector('[data-slot="plugin-tasks"]')).toBeNull(),
    );
    expect(screen.queryByText("boom")).toBeNull();
  });

  it("展示任务状态、进度与错误，可取消运行中的任务", async () => {
    mocks.fetchPluginTasks.mockResolvedValue([
      task({ id: "t1", status: "running", progress: 40 }),
      task({ id: "t2", status: "failed", error: "boom", handler: "fix" }),
    ]);
    mocks.cancelPluginTask.mockResolvedValue(undefined);

    render(<PluginTasksPanel pluginId="p1" />);

    // 等面板触发器真正挂载后再点开（首屏查询未 settle 时面板不渲染，同步 getBy 会抢跑）
    const trigger = await screen.findByLabelText("plugins.tasks_title");
    fireEvent.click(trigger);

    // 行节点挂在 Disclosure 展开后的下一帧，轮询等待而非同步取节点
    await waitFor(() =>
      expect(
        document.querySelectorAll('[data-slot="plugin-task-row"]').length,
      ).toBe(2),
    );
    expect(screen.getByText("boom")).toBeTruthy();

    const cancelButtons = screen.getAllByText("plugins.tasks_cancel");
    expect(cancelButtons.length).toBe(1); // 仅运行中可取消
    const [firstCancel] = cancelButtons;
    fireEvent.click(firstCancel!);

    await waitFor(() =>
      expect(mocks.cancelPluginTask).toHaveBeenCalledWith("p1", "t1"),
    );
  });

  it("取消失败时弹 toast，不抛错", async () => {
    mocks.fetchPluginTasks.mockResolvedValue([
      task({ id: "t1", status: "queued" }),
    ]);
    mocks.cancelPluginTask.mockRejectedValue(new Error("409 conflict"));

    render(<PluginTasksPanel pluginId="p1" />);
    const trigger = await screen.findByLabelText("plugins.tasks_title");
    fireEvent.click(trigger);
    await waitFor(() =>
      expect(
        document.querySelector('[data-slot="plugin-task-row"]'),
      ).toBeTruthy(),
    );

    fireEvent.click(screen.getByText("plugins.tasks_cancel"));
    await waitFor(() => expect(mocks.showToast).toHaveBeenCalled());
  });
});
