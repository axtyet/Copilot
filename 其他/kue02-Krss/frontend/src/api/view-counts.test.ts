import { beforeEach, describe, expect, it, vi } from "vitest";

import { getViewCounts } from "@/api";

function jsonResponse(payload: unknown): Response {
  return new Response(JSON.stringify(payload), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });
}

describe("getViewCounts contentType 归一", () => {
  beforeEach(() => {
    vi.restoreAllMocks();
  });

  it("recommended 不是后端内容类型：不把字面量 recommended 发给 view-counts", async () => {
    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(jsonResponse({ counts: {} }));

    await getViewCounts("recommended");

    const url = String(fetchMock.mock.calls[0]?.[0]);
    expect(url).toBe("/api/filters/view-counts");
    expect(url).not.toContain("recommended");
  });

  it("allview / article 原样携带 contentType", async () => {
    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockImplementation(async () => jsonResponse({ counts: {} }));

    await getViewCounts("allview");
    await getViewCounts("article");

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      "/api/filters/view-counts?contentType=allview",
    );
    expect(String(fetchMock.mock.calls[1]?.[0])).toBe(
      "/api/filters/view-counts?contentType=article",
    );
  });
});
