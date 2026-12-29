import { afterEach, describe, expect, it, vi } from "vitest";
import { moveFeedToFolder } from "./index";
import type { Feed } from "@/types/api";

function feedResponse(): Feed {
  return {
    id: "feed-1",
    title: "Feed",
    url: "https://example.com/rss",
    type: "article",
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
  };
}

describe("moveFeedToFolder request body", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("清空文件夹时 PATCH body 是 folderId 空串，选文件夹时是目标 id", async () => {
    const fetchMock = vi.fn<typeof fetch>(async () =>
      new Response(JSON.stringify(feedResponse()), {
        status: 200,
        headers: { "Content-Type": "application/json" },
      }),
    );
    vi.stubGlobal("fetch", fetchMock);

    await moveFeedToFolder("feed-1", null);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(String(url)).toContain("/api/feeds/feed-1/folder");
    expect(init?.method).toBe("PATCH");
    expect(JSON.parse(String(init?.body))).toEqual({ folderId: "" });

    await moveFeedToFolder("feed-1", "folder-9");
    const [url2, init2] = fetchMock.mock.calls[1]!;
    expect(String(url2)).toContain("/api/feeds/feed-1/folder");
    expect(JSON.parse(String(init2?.body))).toEqual({ folderId: "folder-9" });
  });
});
