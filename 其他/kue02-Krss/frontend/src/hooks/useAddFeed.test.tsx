import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, waitFor, act } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useAddFeed } from "./useAddFeed";
import * as api from "@/api";
import type { Folder } from "@/types/api";

// Mock i18n
vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

const { ApiError } = vi.hoisted(() => ({
  ApiError: class ApiError extends Error {
    status: number;
    constructor(message: string, status: number) {
      super(message);
      this.status = status;
    }
  },
}));

// Mock API functions
vi.mock("@/api", () => ({
  ApiError,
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
  getGeneralSettings: vi.fn().mockResolvedValue({
    fallbackUserAgent: "",
    autoReadability: false,
    markReadOnScroll: false,
  }),
}));

// 地址改写 hook：目录里没有候选插件时不触发改写；这些用例不测改写，给空目录即可
vi.mock("@/plugins/api", () => ({
  fetchPluginSettings: vi.fn().mockResolvedValue({}),
  savePluginSettings: vi.fn(),
  testPluginAction: vi.fn(),
  fetchPlugins: vi.fn().mockResolvedValue([]),
  invokePluginAction: vi.fn(),
  setPluginEnabled: vi.fn(),
  rescanPlugins: vi.fn(),
}));

describe("useAddFeed", () => {
  let queryClient: QueryClient;

  beforeEach(() => {
    queryClient = new QueryClient({
      defaultOptions: {
        queries: { retry: false },
        mutations: { retry: false },
      },
    });
    vi.clearAllMocks();
  });

  const wrapper = ({ children }: { children: React.ReactNode }) => (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );

  describe("subscribeFeed - cross-view folder selection", () => {
    it("should use folder type when subscribing to existing folder", async () => {
      const mockFolders: Folder[] = [
        {
          id: "1",
          name: "Tech",
          type: "article",
          createdAt: "2024-01-01T00:00:00Z",
          updatedAt: "2024-01-01T00:00:00Z",
        },
        {
          id: "2",
          name: "Photos",
          type: "picture",
          createdAt: "2024-01-01T00:00:00Z",
          updatedAt: "2024-01-01T00:00:00Z",
        },
      ];

      vi.mocked(api.listFolders).mockResolvedValue(mockFolders);
      vi.mocked(api.createFeed).mockResolvedValue({
        id: "123",
        url: "https://example.com/feed",
        title: "Test Feed",
        type: "article",
        folderId: "1",
        createdAt: "2024-01-01T00:00:00Z",
        updatedAt: "2024-01-01T00:00:00Z",
      });

      // User is in picture view but selects an article folder
      const { result } = renderHook(() => useAddFeed("picture"), { wrapper });

      await waitFor(() => {
        expect(result.current).toBeDefined();
      });

      // Subscribe with article folder selected
      let success: boolean = false;
      await act(async () => {
        success = await result.current.subscribeFeed(
          "https://example.com/feed",
          {
            folderName: "Tech",
            targetFolderType: "article",
          },
        );
      });

      expect(success).toBe(true);
      expect(api.createFeed).toHaveBeenCalledWith({
        url: "https://example.com/feed",
        folderId: "1",
        title: undefined,
        type: "article", // Should follow folder type, not view type
      });
    });

    it("should create new folder with target type when folder does not exist", async () => {
      const mockFolders: Folder[] = [
        {
          id: "1",
          name: "Existing",
          type: "article",
          createdAt: "2024-01-01T00:00:00Z",
          updatedAt: "2024-01-01T00:00:00Z",
        },
      ];

      vi.mocked(api.listFolders).mockResolvedValue(mockFolders);
      vi.mocked(api.createFolder).mockResolvedValue({
        id: "2",
        name: "NewFolder",
        type: "picture",
        createdAt: "2024-01-01T00:00:00Z",
        updatedAt: "2024-01-01T00:00:00Z",
      });
      vi.mocked(api.createFeed).mockResolvedValue({
        id: "123",
        url: "https://example.com/feed",
        title: "Test Feed",
        type: "picture",
        folderId: "2",
        createdAt: "2024-01-01T00:00:00Z",
        updatedAt: "2024-01-01T00:00:00Z",
      });

      const { result } = renderHook(() => useAddFeed("article"), { wrapper });

      await waitFor(() => {
        expect(result.current).toBeDefined();
      });

      // Create new folder with picture type
      let success: boolean = false;
      await act(async () => {
        success = await result.current.subscribeFeed(
          "https://example.com/feed",
          {
            folderName: "NewFolder",
            targetFolderType: "picture",
          },
        );
      });

      expect(success).toBe(true);
      expect(api.createFolder).toHaveBeenCalledWith({
        name: "NewFolder",
        type: "picture",
      });
      expect(api.createFeed).toHaveBeenCalledWith({
        url: "https://example.com/feed",
        folderId: "2",
        title: undefined,
        type: "picture",
      });
    });

    it("should use default contentType when no folder is selected", async () => {
      vi.mocked(api.createFeed).mockResolvedValue({
        id: "123",
        url: "https://example.com/feed",
        title: "Test Feed",
        type: "notification",
        createdAt: "2024-01-01T00:00:00Z",
        updatedAt: "2024-01-01T00:00:00Z",
      });

      const { result } = renderHook(() => useAddFeed("notification"), {
        wrapper,
      });

      await waitFor(() => {
        expect(result.current).toBeDefined();
      });

      // Subscribe without folder
      let success: boolean = false;
      await act(async () => {
        success = await result.current.subscribeFeed(
          "https://example.com/feed",
          {},
        );
      });

      expect(success).toBe(true);
      expect(api.createFeed).toHaveBeenCalledWith({
        url: "https://example.com/feed",
        folderId: undefined,
        title: undefined,
        type: "notification", // Should use default contentType
      });
    });

    it("should handle API errors gracefully", async () => {
      const mockFolders: Folder[] = [
        {
          id: "1",
          name: "Tech",
          type: "article",
          createdAt: "2024-01-01T00:00:00Z",
          updatedAt: "2024-01-01T00:00:00Z",
        },
      ];

      vi.mocked(api.listFolders).mockResolvedValue(mockFolders);
      vi.mocked(api.createFeed).mockRejectedValue(new Error("API Error"));

      const { result } = renderHook(() => useAddFeed("article"), { wrapper });

      await waitFor(() => {
        expect(result.current).toBeDefined();
      });

      let success: boolean = false;
      await act(async () => {
        success = await result.current.subscribeFeed(
          "https://example.com/feed",
          {
            folderName: "Tech",
            targetFolderType: "article",
          },
        );
      });

      expect(success).toBe(false);

      // Wait for error state to be updated
      await waitFor(() => {
        expect(result.current.error).toBeTruthy();
      });
    });

    it("策略开启且不允许嵌套文件夹：多层路径被拦截，不创建订阅", async () => {
      vi.mocked(api.getSyncAddPolicy).mockResolvedValueOnce({
        active: true,
        pluginId: "miniflux",
        pluginName: "Miniflux",
        allowNestedFolders: false,
        feedOperations: ["create"],
        feedFields: [],
      });
      vi.mocked(api.listFolders).mockResolvedValue([]);

      const { result } = renderHook(() => useAddFeed("article"), { wrapper });
      await waitFor(() => expect(result.current.addPolicy?.active).toBe(true));

      let success: boolean = false;
      await act(async () => {
        success = await result.current.subscribeFeed("https://example.com/feed", {
          folderName: "Tech / Sub",
        });
      });

      expect(success).toBe(false);
      expect(api.createFeed).not.toHaveBeenCalled();
      expect(result.current.error).toBe(
        "add_feed.sync_nested_folder_unsupported",
      );
    });

    it("托管订阅（plugin）创建成功：跳过域名自动分组", async () => {
      vi.mocked(api.createFeed).mockResolvedValue({
        id: "123",
        url: "https://example.com/feed",
        title: "Test Feed",
        type: "article",
        sourceType: "plugin",
        createdAt: "2024-01-01T00:00:00Z",
        updatedAt: "2024-01-01T00:00:00Z",
      });

      const { result } = renderHook(() => useAddFeed("article"), { wrapper });
      await waitFor(() => expect(result.current).toBeDefined());

      let success: boolean = false;
      await act(async () => {
        success = await result.current.subscribeFeed("https://example.com/feed", {});
      });

      expect(success).toBe(true);
      // 自动分组会先 listFeeds；plugin 源跳过，listFeeds 不应被调用
      expect(api.listFeeds).not.toHaveBeenCalled();
    });

    it("远端 / 上游错误原文回显，feed_exists 特判保留", async () => {
      vi.mocked(api.listFolders).mockResolvedValue([]);
      vi.mocked(api.createFeed).mockRejectedValueOnce(
        new ApiError("Miniflux 拒绝请求：分类不存在", 400),
      );

      const { result } = renderHook(() => useAddFeed("article"), { wrapper });
      await waitFor(() => expect(result.current).toBeDefined());

      let success: boolean = false;
      await act(async () => {
        success = await result.current.subscribeFeed("https://example.com/feed", {});
      });

      expect(success).toBe(false);
      await waitFor(() =>
        expect(result.current.error).toBe("Miniflux 拒绝请求：分类不存在"),
      );

      vi.mocked(api.createFeed).mockRejectedValueOnce(
        new ApiError("feed_exists", 409),
      );
      await act(async () => {
        success = await result.current.subscribeFeed("https://example.com/feed", {});
      });
      expect(success).toBe(false);
      await waitFor(() =>
        expect(result.current.error).toBe("add_feed.feed_exists"),
      );
    });
  });
});
