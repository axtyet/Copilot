import { describe, it, expect, vi, beforeEach } from "vitest";
import { createPluginNavigate, parsePluginNavigateTarget } from "./plugin-navigate";
import { useSettingsModalStore } from "@/stores/settings-modal-store";

/**
 * 共享 navigate 工厂：主视图 / 面板 / 页面模态框共用同一套优先级与分流逻辑。
 * settings 分支纯走设置弹窗 store；entryId / viewId 由调用方注入对应依赖，
 * 没有列表上下文的入口不传依赖时，这两类导航静默忽略。
 */
describe("createPluginNavigate", () => {
  beforeEach(() => {
    useSettingsModalStore.setState({ open: false, initialTab: null, focusPluginId: null });
  });

  it("settings: true 打开宿主设置弹窗的插件标签页", () => {
    const selectEntry = vi.fn();
    const openView = vi.fn();
    const navigate = createPluginNavigate({ selectEntry, openView });

    navigate({ settings: true });

    expect(useSettingsModalStore.getState().open).toBe(true);
    expect(useSettingsModalStore.getState().initialTab).toBe("plugins");
    expect(selectEntry).not.toHaveBeenCalled();
    expect(openView).not.toHaveBeenCalled();
  });

  it("entryId 走宿主选中；同请求里优先级高于 settings / viewId", () => {
    const selectEntry = vi.fn();
    const openView = vi.fn();
    const navigate = createPluginNavigate({ selectEntry, openView });

    navigate({ entryId: "e9", settings: true, viewId: "stats" });

    expect(selectEntry).toHaveBeenCalledWith("e9");
    expect(openView).not.toHaveBeenCalled();
    expect(useSettingsModalStore.getState().open).toBe(false);
  });

  it("viewId 走宿主切视图；不带其它目标时不开设置、不选中条目", () => {
    const selectEntry = vi.fn();
    const openView = vi.fn();
    const navigate = createPluginNavigate({ selectEntry, openView });

    navigate({ viewId: "stats" });

    expect(openView).toHaveBeenCalledWith("stats");
    expect(selectEntry).not.toHaveBeenCalled();
    expect(useSettingsModalStore.getState().open).toBe(false);
  });

  it("缺列表依赖时 entryId / viewId 静默忽略，settings 仍可打开设置", () => {
    const navigate = createPluginNavigate({});

    expect(() => navigate({ entryId: "e9", viewId: "stats" })).not.toThrow();
    expect(useSettingsModalStore.getState().open).toBe(false);

    navigate({ settings: true });
    expect(useSettingsModalStore.getState().open).toBe(true);
  });
});

describe("parsePluginNavigateTarget", () => {
  it("只认 viewId / entryId / settings，去空白、丢空串", () => {
    expect(parsePluginNavigateTarget({ viewId: "  stats ", entryId: "", settings: true })).toEqual({
      viewId: "stats",
      settings: true,
    });
    expect(parsePluginNavigateTarget({ entryId: "1024" })).toEqual({ entryId: "1024" });
  });

  it("非对象 / 三类全空 / 坏类型 ⇒ null，不进导航工厂", () => {
    expect(parsePluginNavigateTarget(null)).toBeNull();
    expect(parsePluginNavigateTarget("stats")).toBeNull();
    expect(parsePluginNavigateTarget({})).toBeNull();
    expect(parsePluginNavigateTarget({ viewId: "   ", entryId: 42, settings: 1 })).toBeNull();
    // 未知键（url / href 等）不被带入目标
    const target = parsePluginNavigateTarget({ entryId: "7", url: "https://evil.example" });
    expect(target).toEqual({ entryId: "7" });
    expect(target).not.toHaveProperty("url");
  });
});
