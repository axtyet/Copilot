import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import {
  ConvertToLocalDialogHost,
  useConvertToLocalDialogStore,
} from "./ConvertToLocalDialog";
import type { Feed } from "@/types/api";

const mocks = vi.hoisted(() => ({
  convertFeedToLocal: vi.fn(),
  showToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, string>) =>
      params && typeof params.feed === "string" ? `${key}:${params.feed}` : key,
  }),
}));
vi.mock("@/stores/toast-store", () => ({ showToast: mocks.showToast }));
vi.mock("./api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./api")>()),
  convertFeedToLocal: mocks.convertFeedToLocal,
}));

const managedFeed: Feed = {
  id: "2137353009091317763",
  title: "Example Feed",
  url: "https://example.com/feed.xml",
  type: "article",
  sourceType: "plugin",
  syncSource: { pluginId: "freshrss", label: "FreshRSS" },
  createdAt: "2024-01-01T00:00:00.000Z",
  updatedAt: "2024-01-01T00:00:00.000Z",
};

function renderHost() {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  const invalidateSpy = vi.spyOn(client, "invalidateQueries");
  const view = render(
    <QueryClientProvider client={client}>
      <ConvertToLocalDialogHost />
    </QueryClientProvider>,
  );
  return { ...view, invalidateSpy };
}

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  useConvertToLocalDialogStore.getState().close();
});

describe("宿主原生转换为本地订阅确认弹窗", () => {
  it("展示宿主通用 i18n 说明，取消不发请求并关闭", async () => {
    useConvertToLocalDialogStore.getState().open(managedFeed);
    renderHost();

    expect(screen.getByText("actions.convert_to_local")).toBeTruthy();
    expect(
      screen.getByText("plugins.convert_to_local_single_desc:Example Feed"),
    ).toBeTruthy();
    expect(screen.getByText("plugins.convert_to_local_bullet_remote")).toBeTruthy();
    expect(screen.getByText("plugins.convert_to_local_bullet_keep")).toBeTruthy();
    expect(screen.getByText("plugins.convert_to_local_bullet_fields")).toBeTruthy();
    expect(screen.getByText("plugins.convert_to_local_bullet_after")).toBeTruthy();

    fireEvent.click(screen.getByText("actions.cancel"));
    await waitFor(() =>
      expect(screen.queryByText("actions.convert_to_local")).toBeNull(),
    );
    expect(mocks.convertFeedToLocal).not.toHaveBeenCalled();
    expect(useConvertToLocalDialogStore.getState().feed).toBeNull();
  });

  it("确认后调用宿主单条转换接口，toast 成功并失效订阅/条目缓存", async () => {
    mocks.convertFeedToLocal.mockResolvedValue(undefined);
    useConvertToLocalDialogStore.getState().open(managedFeed);
    const { invalidateSpy } = renderHost();

    fireEvent.click(screen.getByText("plugins.convert_to_local_confirm"));
    await waitFor(() =>
      expect(mocks.convertFeedToLocal).toHaveBeenCalledWith(managedFeed.id),
    );
    expect(mocks.showToast).toHaveBeenCalledWith("actions.convert_to_local_success");
    await waitFor(() =>
      expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: ["feeds"] }),
    );
    expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: ["entries"] });
    expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: ["entries", "count"] });
    await waitFor(() =>
      expect(useConvertToLocalDialogStore.getState().feed).toBeNull(),
    );
  });

  it("转换失败：弹窗保留并明确显示错误、弹 toast，不关闭确认框", async () => {
    mocks.convertFeedToLocal.mockRejectedValue(
      new Error("该订阅当前不由同步源插件托管"),
    );
    useConvertToLocalDialogStore.getState().open(managedFeed);
    renderHost();

    fireEvent.click(screen.getByText("plugins.convert_to_local_confirm"));
    await waitFor(() =>
      expect(screen.getByRole("alert").textContent).toBe(
        "该订阅当前不由同步源插件托管",
      ),
    );
    expect(mocks.showToast).toHaveBeenCalledWith("该订阅当前不由同步源插件托管");
    expect(screen.getByText("actions.convert_to_local")).toBeTruthy();
    expect(useConvertToLocalDialogStore.getState().feed?.id).toBe(managedFeed.id);
  });
});
