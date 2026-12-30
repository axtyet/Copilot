import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { renderHook, act, waitFor, cleanup } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";
import { useFeedMenuActions } from "./useFeedMenuActions";
import type { Feed, Folder } from "@/types/api";

const {
  deleteFeed,
  moveFeedToFolder,
  showToast,
  updateFeedType,
  ApiError,
  openForFeed,
  triggerSyncSourceFeedsSync,
} = vi.hoisted(() => {
  class ApiError extends Error {
    status: number;
    constructor(message: string, status: number) {
      super(message);
      this.status = status;
    }
  }
  return {
    deleteFeed: vi.fn().mockResolvedValue(undefined),
    moveFeedToFolder: vi.fn().mockResolvedValue({}),
    showToast: vi.fn(),
    updateFeedType: vi.fn(),
    openForFeed: vi.fn(),
    triggerSyncSourceFeedsSync: vi.fn(),
    ApiError,
  };
});

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({ data: allFeeds }),
  useDeleteFeed: () => ({ mutateAsync: deleteFeed }),
  useUpdateFeedType: () => ({ mutate: updateFeedType }),
}));

vi.mock("@/hooks/useFolders", () => ({
  useFolders: () => ({ data: allFolders }),
}));

vi.mock("@/api", () => ({
  ApiError,
  moveFeedToFolder,
  refreshFeeds: vi.fn().mockResolvedValue(undefined),
  isRefreshInProgress: () => false,
}));

vi.mock("@/plugins/api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/plugins/api")>();
  return { ...actual, triggerSyncSourceFeedsSync };
});

vi.mock("@/stores/toast-store", () => ({ showToast, showKeyedToast: showToast }));

vi.mock("@/stores/editing-feed-store", () => ({
  useEditingFeedStore: (
    selector: (state: { openForFeed: typeof openForFeed }) => typeof openForFeed,
  ) => selector({ openForFeed }),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

const pluginFeed: Feed = {
  id: "p1",
  title: "Miniflux 订阅",
  url: "https://reader.example.com/feed.xml",
  type: "article",
  sourceType: "plugin",
  createdAt: "2026-01-01T00:00:00Z",
  updatedAt: "2026-01-01T00:00:00Z",
};

const localFeed: Feed = {
  id: "l1",
  title: "Local Feed",
  url: "https://local.example.com/rss",
  type: "article",
  createdAt: "2026-01-01T00:00:00Z",
  updatedAt: "2026-01-01T00:00:00Z",
};

const articleFolder: Folder = {
  id: "f1",
  name: "Tech",
  type: "article",
  createdAt: "2026-01-01T00:00:00Z",
  updatedAt: "2026-01-01T00:00:00Z",
};

const pictureFolder: Folder = {
  id: "f2",
  name: "Pictures",
  type: "picture",
  createdAt: "2026-01-01T00:00:00Z",
  updatedAt: "2026-01-01T00:00:00Z",
};

let allFeeds: Feed[];
let allFolders: Folder[];

function setupWrapper() {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
  });
  const wrapper = ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );
  return renderHook(() => useFeedMenuActions(), { wrapper });
}

describe("useFeedMenuActions", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    allFeeds = [pluginFeed, localFeed];
    allFolders = [articleFolder, pictureFolder];
    triggerSyncSourceFeedsSync.mockResolvedValue({
      synced: true,
      lastFeedsSyncAt: "",
      reason: "",
    });
  });

  afterEach(() => cleanup());

  it("删除托管订阅：调用删除接口，成功不弹错误提示", async () => {
    const { result } = setupWrapper();

    await act(async () => {
      await result.current.onDelete("p1");
    });

    expect(deleteFeed).toHaveBeenCalledWith("p1");
    expect(showToast).not.toHaveBeenCalled();
  });

  it("删除失败：toast 回显后端 / 上游错误原文", async () => {
    deleteFeed.mockRejectedValueOnce(
      new ApiError("Miniflux 拒绝请求：订阅仍被分类使用", 409),
    );
    const { result } = setupWrapper();

    await act(async () => {
      await result.current.onDelete("p1");
    });

    expect(showToast).toHaveBeenCalledWith(
      "Miniflux 拒绝请求：订阅仍被分类使用",
    );
  });

  it("移动托管订阅：跳过类型校验，可跨类型目录移动", async () => {
    const { result } = setupWrapper();

    await act(async () => {
      await result.current.onMoveToFolder("p1", "f2");
    });

    expect(moveFeedToFolder).toHaveBeenCalledWith("p1", "f2");
  });

  it("移动失败：toast 回显后端错误原文（嵌套 / 根目录拒绝等）", async () => {
    moveFeedToFolder.mockRejectedValueOnce(
      new ApiError("不支持嵌套文件夹", 400),
    );
    const { result } = setupWrapper();

    await act(async () => {
      await result.current.onMoveToFolder("p1", "f2");
    });

    await waitFor(() =>
      expect(showToast).toHaveBeenCalledWith("不支持嵌套文件夹"),
    );
  });

  it("本地订阅移到不同类型文件夹：不调用移动接口", async () => {
    const { result } = setupWrapper();

    await act(async () => {
      await result.current.onMoveToFolder("l1", "f2");
    });

    expect(moveFeedToFolder).not.toHaveBeenCalled();
  });

  it("plugin 源：打开编辑前先触发轻量同步，完成后再打开弹层", async () => {
    const { result } = setupWrapper();

    await act(async () => {
      await result.current.onEdit("p1");
    });

    expect(triggerSyncSourceFeedsSync).toHaveBeenCalledTimes(1);
    expect(openForFeed).toHaveBeenCalledWith(pluginFeed);
  });

  it("本地 RSS：编辑入口不发轻量同步请求，直接打开弹层", async () => {
    const { result } = setupWrapper();

    await act(async () => {
      await result.current.onEdit("l1");
    });

    expect(triggerSyncSourceFeedsSync).not.toHaveBeenCalled();
    expect(openForFeed).toHaveBeenCalledWith(localFeed);
  });

  it("plugin 源：轻量同步迟迟不回，预检超时后仍打开弹层（不 abort、不阻塞）", async () => {
    vi.useFakeTimers();
    let unmount: (() => void) | undefined;
    try {
      let resolveSync: (() => void) | undefined;
      triggerSyncSourceFeedsSync.mockImplementation(
        () =>
          new Promise((resolve) => {
            resolveSync = () => resolve({
              synced: true,
              lastFeedsSyncAt: "",
              reason: "",
            });
          }),
      );
      const hook = setupWrapper();
      unmount = hook.unmount;

      await act(async () => {
        hook.result.current?.onEdit("p1");
      });
      await act(async () => {
        await vi.advanceTimersByTimeAsync(1_500);
      });

      expect(openForFeed).toHaveBeenCalledWith(pluginFeed);
      // 在途请求晚到，settled 后补刷新；不阻塞弹层
      resolveSync?.();
      await act(async () => {
        await vi.advanceTimersByTimeAsync(0);
      });
    } finally {
      unmount?.();
      vi.useRealTimers();
    }
  });

  it("plugin 源：轻量同步失败静默，仍打开弹层", async () => {
    triggerSyncSourceFeedsSync.mockRejectedValueOnce(new Error("network"));
    const { result } = setupWrapper();

    await act(async () => {
      await result.current.onEdit("p1");
    });

    expect(openForFeed).toHaveBeenCalledWith(pluginFeed);
  });
});
