import { afterEach, describe, expect, it, vi } from "vitest";
import { dispatchPluginResultNavigate, registerPluginHostNavigate } from "./plugin-navigate-host";
import type { PluginInvokeResult } from "./types";

describe("dispatchPluginResultNavigate", () => {
  afterEach(() => {
    registerPluginHostNavigate(null);
  });

  it("合法回执目标交给已注册宿主处理器并带上归属插件", () => {
    const host = vi.fn();
    registerPluginHostNavigate(host);

    dispatchPluginResultNavigate({ navigate: { viewId: " stats ", entryId: "" } }, "demo");

    expect(host).toHaveBeenCalledTimes(1);
    expect(host).toHaveBeenCalledWith({ viewId: "stats" }, "demo");
  });

  it("无 navigate / 坏形状 / 未注册处理器都不抛错也不派发", () => {
    const host = vi.fn();
    registerPluginHostNavigate(host);
    dispatchPluginResultNavigate({}, "demo");
    dispatchPluginResultNavigate(null, "demo");
    dispatchPluginResultNavigate(
      { navigate: { viewId: "   ", entryId: 42 } } as unknown as Pick<PluginInvokeResult, "navigate">,
      "demo",
    );
    expect(host).not.toHaveBeenCalled();

    registerPluginHostNavigate(null);
    expect(() => dispatchPluginResultNavigate({ navigate: { settings: true } }, "demo")).not.toThrow();
  });
});
