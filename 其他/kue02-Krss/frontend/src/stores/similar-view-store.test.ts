import { beforeEach, describe, expect, it, vi } from "vitest";

const { getSimilarEntries, showToast } = vi.hoisted(() => ({
  getSimilarEntries: vi.fn(),
  showToast: vi.fn(),
}));

vi.mock("@/api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/api")>();
  return { ...actual, getSimilarEntries };
});
vi.mock("@/stores/toast-store", () => ({ showToast }));
vi.mock("@/i18n", () => ({ default: { t: (key: string) => key } }));

import { ApiError } from "@/api";
import type { Entry } from "@/types/api";
import { useSimilarViewStore } from "./similar-view-store";

const entry = { id: 7, title: "猫咪零食" } as unknown as Entry;

describe("similar-view-store", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    useSimilarViewStore.getState().reset();
  });

  it("成功后激活整列表替换并支持链式层数与重置", async () => {
    getSimilarEntries.mockResolvedValue({ entries: [entry] });
    await expect(useSimilarViewStore.getState().openSimilar(entry, 5)).resolves.toBe(true);
    expect(getSimilarEntries).toHaveBeenCalledWith(7, 5);
    expect(useSimilarViewStore.getState()).toMatchObject({
      active: true, anchor: entry, entries: [entry], loading: false, chainDepth: 1,
    });

    await expect(useSimilarViewStore.getState().openSimilar(entry)).resolves.toBe(true);
    expect(useSimilarViewStore.getState().chainDepth).toBe(2);

    useSimilarViewStore.getState().reset();
    expect(useSimilarViewStore.getState()).toMatchObject({ active: false, anchor: null, entries: [], chainDepth: 0 });
  });

  it("失败按错误码给可读文案（不硬编码中文）并返回 false", async () => {
    getSimilarEntries.mockRejectedValueOnce(new ApiError("x", 503, "stale"));
    await expect(useSimilarViewStore.getState().openSimilar(entry)).resolves.toBe(false);
    expect(showToast).toHaveBeenLastCalledWith("similar_view.error_unavailable");

    getSimilarEntries.mockRejectedValueOnce(new ApiError("x", 404, "not_found"));
    await expect(useSimilarViewStore.getState().openSimilar(entry)).resolves.toBe(false);
    expect(showToast).toHaveBeenLastCalledWith("similar_view.error_not_found");

    getSimilarEntries.mockRejectedValueOnce(new ApiError("x", 400));
    await expect(useSimilarViewStore.getState().openSimilar(entry)).resolves.toBe(false);
    expect(showToast).toHaveBeenLastCalledWith("similar_view.find_similar_failed");
    expect(useSimilarViewStore.getState().active).toBe(false);
  });
});
