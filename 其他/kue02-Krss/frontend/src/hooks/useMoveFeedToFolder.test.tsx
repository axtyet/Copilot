import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, act } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";
import type { Feed } from "@/types/api";
import { useMoveFeedToFolder } from "./useFeeds";
import * as api from "@/api";

vi.mock("@/api", () => ({
  moveFeedToFolder: vi.fn(),
}));

const mockMoveFeedToFolder = vi.mocked(api.moveFeedToFolder);

describe("useMoveFeedToFolder", () => {
  beforeEach(() => {
    mockMoveFeedToFolder.mockReset().mockResolvedValue({} as Feed);
  });

  it("调用 PATCH /folders 接口并在成功后失效 feeds/folders/unreadCounts/feed-stats", async () => {
    const queryClient = new QueryClient({
      defaultOptions: { mutations: { retry: false }, queries: { retry: false } },
    });
    const invalidateSpy = vi.spyOn(queryClient, "invalidateQueries");
    function wrapper({ children }: { children: ReactNode }) {
      return (
        <QueryClientProvider client={queryClient}>
          {children}
        </QueryClientProvider>
      );
    }

    const { result } = renderHook(() => useMoveFeedToFolder(), { wrapper });
    await act(async () => {
      await result.current.mutateAsync({ id: "feed-1", folderId: null });
    });

    expect(mockMoveFeedToFolder).toHaveBeenCalledWith("feed-1", null);
    for (const key of ["feeds", "folders", "unreadCounts", "feed-stats"]) {
      expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: [key] });
    }

    await act(async () => {
      await result.current.mutateAsync({ id: "feed-2", folderId: "folder-9" });
    });
    expect(mockMoveFeedToFolder).toHaveBeenLastCalledWith("feed-2", "folder-9");
  });
});
