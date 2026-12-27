import { describe, expect, it, vi, beforeEach } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";
import {
  resetPluginLoginActions,
  usePluginLoginActionForSite,
  usePluginLoginActions,
} from "./useLoginActions";
import type { PluginLoginAction } from "./types";

const mocks = vi.hoisted(() => ({
  fetchPluginLoginActions: vi.fn(),
}));

vi.mock("./api", () => ({
  fetchPluginLoginActions: mocks.fetchPluginLoginActions,
}));

function action(pluginId: string, site: string): PluginLoginAction {
  return {
    pluginId,
    pluginName: pluginId,
    action: "login.start",
    label: "扫码登录",
    site,
    pollAction: "login.poll",
  };
}

describe("useLoginActions", () => {
  beforeEach(() => {
    mocks.fetchPluginLoginActions.mockReset();
    resetPluginLoginActions();
  });

  it("拉取成功后按站点取到对应登录动作，其它站点返回 undefined", async () => {
    mocks.fetchPluginLoginActions.mockResolvedValue([
      action("bilicomments", "bilibili"),
      action("zhihucomments", "zhihu"),
    ]);

    const all = renderHook(() => usePluginLoginActions());
    await waitFor(() => expect(all.result.current).toHaveLength(2));

    const bili = renderHook(() => usePluginLoginActionForSite("bilibili"));
    await waitFor(() => expect(bili.result.current?.site).toBe("bilibili"));

    const x = renderHook(() => usePluginLoginActionForSite("x"));
    await waitFor(() => expect(x.result.current).toBeUndefined());
  });

  it("拉取失败时退化成空数组，不抛错、不出现扫码入口", async () => {
    mocks.fetchPluginLoginActions.mockRejectedValue(new Error("network down"));

    const all = renderHook(() => usePluginLoginActions());
    await waitFor(() => expect(all.result.current).toEqual([]));

    const bili = renderHook(() => usePluginLoginActionForSite("bilibili"));
    await waitFor(() => expect(bili.result.current).toBeUndefined());
  });

  it("接口返回空数组时同样为空", async () => {
    mocks.fetchPluginLoginActions.mockResolvedValue([]);

    const all = renderHook(() => usePluginLoginActions());
    await waitFor(() => expect(all.result.current).toEqual([]));
  });
});
