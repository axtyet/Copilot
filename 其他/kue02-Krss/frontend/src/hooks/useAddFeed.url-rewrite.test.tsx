import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, waitFor, act } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useAddFeed } from "./useAddFeed";
import * as api from "@/api";
import type { PluginMeta } from "@/plugins/types";

const mocks = vi.hoisted(() => ({
  fetchPlugins: vi.fn(),
  invokePluginAction: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/api", () => ({
  ApiError: class ApiError extends Error {
    status: number;
    constructor(message: string, status: number) {
      super(message);
      this.status = status;
    }
  },
  createFeed: vi.fn(),
  createFolder: vi.fn(),
  listFolders: vi.fn(),
  listFeeds: vi.fn().mockResolvedValue([]),
  previewFeed: vi.fn(),
  getSyncAddPolicy: vi.fn().mockResolvedValue({
    active: false,
    allowNestedFolders: true,
    feedOperations: [],
    feedFields: [],
  }),
}));

vi.mock("@/plugins/api", () => ({
  fetchPlugins: mocks.fetchPlugins,
  invokePluginAction: mocks.invokePluginAction,
}));

function rewritePlugin(): PluginMeta {
  return {
    id: "rsshub",
    name: "RSSHub",
    description: "",
    version: "1.0.0",
    builtin: false,
    transport: "http",
    enabled: true,
    actions: [],
    sections: [],
    schema: {
      groups: [
        {
          id: "g",
          title: "实例",
          actions: [{ id: "url.rewrite", result: "urlRewrite" }],
        },
      ],
    },
  };
}

function wrapper({ children }: { children: React.ReactNode }) {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
  });
  return (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );
}

describe("useAddFeed 地址改写链路", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.fetchPlugins.mockResolvedValue([rewritePlugin()]);
    mocks.invokePluginAction.mockResolvedValue({
      kind: "urlRewrite",
      payload: { url: "https://rsshub.mine.dev/twitter/user/x" },
    });
    vi.mocked(api.previewFeed).mockResolvedValue({
      url: "https://rsshub.mine.dev/twitter/user/x",
      title: "Preview",
      type: "article",
    } as never);
  });

  it("预览前把地址交给插件改写，rewrittenFrom 记下原地址", async () => {
    const { result } = renderHook(() => useAddFeed("article"), { wrapper });
    await waitFor(() => expect(mocks.fetchPlugins).toHaveBeenCalled());
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
    });

    await act(async () => {
      await result.current.discoverFeed("https://rsshub.app/twitter/user/x");
    });

    expect(api.previewFeed).toHaveBeenCalledWith("https://rsshub.mine.dev/twitter/user/x");
    expect(result.current.rewrittenFrom).toBe("https://rsshub.app/twitter/user/x");
  });

  it("订阅时同样先改写地址再创建 feed", async () => {
    vi.mocked(api.listFolders).mockResolvedValue([]);
    vi.mocked(api.createFeed).mockResolvedValue({
      id: "1",
      url: "https://rsshub.mine.dev/twitter/user/x",
      title: "Feed",
      type: "article",
    } as never);

    const { result } = renderHook(() => useAddFeed("article"), { wrapper });
    await waitFor(() => expect(mocks.fetchPlugins).toHaveBeenCalled());
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
    });

    let ok = false;
    await act(async () => {
      ok = await result.current.subscribeFeed("https://rsshub.app/twitter/user/x", {});
    });

    expect(ok).toBe(true);
    expect(api.createFeed).toHaveBeenCalledWith(
      expect.objectContaining({ url: "https://rsshub.mine.dev/twitter/user/x" }),
    );
  });

  it("插件未命中（返回 null）：按原地址预览/订阅，不记录 rewrittenFrom", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "urlRewrite", payload: { url: "" } });

    const { result } = renderHook(() => useAddFeed("article"), { wrapper });
    await waitFor(() => expect(mocks.fetchPlugins).toHaveBeenCalled());
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
    });

    await act(async () => {
      await result.current.discoverFeed("https://sspai.com/feed");
    });

    expect(api.previewFeed).toHaveBeenCalledWith("https://sspai.com/feed");
    expect(result.current.rewrittenFrom).toBeNull();
  });
});
