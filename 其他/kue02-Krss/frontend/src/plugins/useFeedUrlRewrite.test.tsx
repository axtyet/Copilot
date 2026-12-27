import { describe, expect, it, vi, beforeEach } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import {
  findUrlRewriteActions,
  useFeedUrlRewrite,
  URL_REWRITE_RESULT,
} from "./useFeedUrlRewrite";
import type { PluginMeta } from "./types";

const mocks = vi.hoisted(() => ({
  fetchPlugins: vi.fn(),
  invokePluginAction: vi.fn(),
}));

vi.mock("./api", () => ({
  fetchPlugins: mocks.fetchPlugins,
  invokePluginAction: mocks.invokePluginAction,
}));

function makePlugin(
  id: string,
  enabled: boolean,
  actionId = "url.rewrite",
): PluginMeta {
  return {
    id,
    name: id,
    description: "",
    version: "1.0.0",
    builtin: false,
    transport: "http",
    enabled,
    actions: [],
    sections: [],
    schema: {
      groups: [
        {
          id: "g",
          title: "t",
          actions: [{ id: actionId, result: URL_REWRITE_RESULT }],
        },
      ],
    },
  };
}

function wrapper({ children }: { children: React.ReactNode }) {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  return <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>;
}

describe("findUrlRewriteActions", () => {
  it("只收已启用且声明了 urlRewrite 动作的插件（目录顺序即顺序）", () => {
    const list = [
      makePlugin("rsshub", true),
      makePlugin("my-mirror", true, "mirror.rewrite"),
      makePlugin("disabled", false),
    ];
    const targets = findUrlRewriteActions(list);
    expect(targets.map((t) => t.pluginId)).toEqual(["rsshub", "my-mirror"]);
    expect(targets[0]).toMatchObject({ actionId: "url.rewrite" });
    expect(targets[1]).toMatchObject({ pluginId: "my-mirror", actionId: "mirror.rewrite" });
  });

  it("不匹配其它 result 种类的动作", () => {
    const plugin = makePlugin("x", true);
    plugin.schema!.groups[0]!.actions = [
      { id: "preview", result: "preview" },
      { id: "apply", result: "hostOps" },
    ];
    expect(findUrlRewriteActions([plugin])).toEqual([]);
  });
});

describe("useFeedUrlRewrite", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("官方 rsshub 形状插件命中：返回改写后的地址与原地址", async () => {
    mocks.fetchPlugins.mockResolvedValue([makePlugin("rsshub", true)]);
    mocks.invokePluginAction.mockResolvedValue({
      kind: "urlRewrite",
      payload: { url: "https://rsshub.mine.dev/twitter/user/x" },
    });

    const { result } = renderHook(() => useFeedUrlRewrite(), { wrapper });
    await waitFor(() => expect(result.current.candidates.length).toBe(1));

    const out = await result.current.rewrite("https://rsshub.app/twitter/user/x");
    expect(out).toMatchObject({
      original: "https://rsshub.app/twitter/user/x",
      url: "https://rsshub.mine.dev/twitter/user/x",
      pluginId: "rsshub",
    });
    expect(mocks.invokePluginAction).toHaveBeenCalledWith(
      "rsshub",
      "url.rewrite",
      expect.objectContaining({
        surface: "settings.section",
        selection: {},
        params: { url: "https://rsshub.app/twitter/user/x" },
      }),
    );
  });

  it("第三方插件（不同 id / 动作 id）声明同一 result 也能 1:1 生效", async () => {
    mocks.fetchPlugins.mockResolvedValue([makePlugin("my-mirror", true, "mirror.rewrite")]);
    mocks.invokePluginAction.mockResolvedValue({
      kind: "urlRewrite",
      payload: { url: "https://mirror.example.com/feed" },
    });

    const { result } = renderHook(() => useFeedUrlRewrite(), { wrapper });
    await waitFor(() => expect(result.current.candidates.length).toBe(1));

    const out = await result.current.rewrite("https://example.com/feed");
    expect(out).toMatchObject({
      original: "https://example.com/feed",
      url: "https://mirror.example.com/feed",
      pluginId: "my-mirror",
    });
  });

  it("多个候选：第一个命中即生效，不再问后面的", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      makePlugin("first", true, "a.rewrite"),
      makePlugin("second", true, "b.rewrite"),
    ]);
    mocks.invokePluginAction.mockResolvedValueOnce({
      kind: "urlRewrite",
      payload: { url: "https://first.example.com/x" },
    });

    const { result } = renderHook(() => useFeedUrlRewrite(), { wrapper });
    await waitFor(() => expect(result.current.candidates.length).toBe(2));

    const out = await result.current.rewrite("https://raw.example.com/x");
    expect(out?.pluginId).toBe("first");
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);
  });

  it("前一个 invoke 失败（403/超时/停用）：跳过并回落给下一家，后者命中则生效", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      makePlugin("first", true, "a.rewrite"),
      makePlugin("second", true, "b.rewrite"),
    ]);
    mocks.invokePluginAction
      .mockRejectedValueOnce(new Error("403 forbidden"))
      .mockResolvedValueOnce({
        kind: "urlRewrite",
        payload: { url: "https://second.example.com/x" },
      });

    const { result } = renderHook(() => useFeedUrlRewrite(), { wrapper });
    await waitFor(() => expect(result.current.candidates.length).toBe(2));

    const out = await result.current.rewrite("https://raw.example.com/x");
    expect(out).toMatchObject({ pluginId: "second", url: "https://second.example.com/x" });
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(2);
  });

  it("结果种类不符 / 地址为空 / 等于原地址：都不算命中，继续问下一家", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      makePlugin("a", true, "a.rewrite"),
      makePlugin("b", true, "b.rewrite"),
      makePlugin("c", true, "c.rewrite"),
    ]);
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "preview", payload: {} })
      .mockResolvedValueOnce({ kind: "urlRewrite", payload: { url: "" } })
      .mockResolvedValueOnce({
        kind: "urlRewrite",
        payload: { url: "https://raw.example.com/x" },
      });

    const { result } = renderHook(() => useFeedUrlRewrite(), { wrapper });
    await waitFor(() => expect(result.current.candidates.length).toBe(3));

    const out = await result.current.rewrite("https://raw.example.com/x");
    expect(out).toBeNull();
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(3);
  });

  it("全部失败：回落原地址，返回 null 且不抛错", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      makePlugin("a", true, "a.rewrite"),
      makePlugin("b", true, "b.rewrite"),
    ]);
    mocks.invokePluginAction.mockRejectedValue(new Error("502 unreachable"));

    const { result } = renderHook(() => useFeedUrlRewrite(), { wrapper });
    await waitFor(() => expect(result.current.candidates.length).toBe(2));

    await expect(result.current.rewrite("https://raw.example.com/x")).resolves.toBeNull();
  });

  it("没有任何候选：直接返回 null，不发 invoke", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    const { result } = renderHook(() => useFeedUrlRewrite(), { wrapper });
    await waitFor(() => expect(result.current.candidates.length).toBe(0));

    await expect(result.current.rewrite("https://raw.example.com/x")).resolves.toBeNull();
    expect(mocks.invokePluginAction).not.toHaveBeenCalled();
  });
});
