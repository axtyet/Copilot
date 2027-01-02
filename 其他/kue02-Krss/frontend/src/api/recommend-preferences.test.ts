import { beforeEach, describe, expect, it, vi } from "vitest";

import {
  createRecommendConstraint,
  deleteRecommendConstraint,
  diagnoseRecommendEntry,
  getRecommendFeedbackOptions,
  getRecommendMemoryStatus,
  getRecommendPreferences,
  listRecommendConstraints,
  refreshRecommendMemory,
  setEntryMoreLike,
  updateRecommendPreferences,
} from "@/api";

describe("推荐极简化 API", () => {
  const storage = (() => {
    const data = new Map<string, string>();
    return {
      getItem: (key: string) => data.get(key) ?? null,
      setItem: (key: string, value: string) => {
        data.set(key, value);
      },
      removeItem: (key: string) => {
        data.delete(key);
      },
      clear: () => {
        data.clear();
      },
    };
  })();

  beforeEach(() => {
    vi.restoreAllMocks();
    vi.stubGlobal("localStorage", storage);
    localStorage.clear();
  });

  const json = (payload: unknown): Response =>
    new Response(JSON.stringify(payload), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });

  it("getRecommendPreferences 读取探索程度预设", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      json({ explorationLevel: "standard" }),
    );
    const prefs = await getRecommendPreferences();
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/settings/recommend");
    expect(init?.method ?? "GET").toBe("GET");
    expect(prefs).toEqual({ explorationLevel: "standard" });
  });

  it("updateRecommendPreferences 以 PUT 保存探索程度", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      json({ explorationLevel: "more" }),
    );
    const saved = await updateRecommendPreferences({ explorationLevel: "more" });
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/settings/recommend");
    expect(init).toEqual(
      expect.objectContaining({
        method: "PUT",
        body: JSON.stringify({ explorationLevel: "more" }),
      }),
    );
    expect(saved).toEqual({ explorationLevel: "more" });
  });

  it("listRecommendConstraints 读取少看约束列表", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      json({
        items: [
          { id: 1, dimension: "author", value: "author-key", label: "某作者", createdAt: "2026-12-31T00:00:00Z", expiresAt: "2027-01-30T00:00:00Z" },
          { id: "c2", dimension: "tag", value: "12", label: "营销" },
        ],
      }),
    );
    const result = await listRecommendConstraints();
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/recommend/constraints");
    expect(init?.method ?? "GET").toBe("GET");
    expect(result.items).toHaveLength(2);
    expect(result.items[0]?.id).toBe(1);
  });

  it("createRecommendConstraint POST 一条少看约束", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      json({ id: "c9", dimension: "feed", value: "f9", label: "订阅 A" }),
    );
    const result = await createRecommendConstraint({
      dimension: "feed",
      value: "f9",
      label: "订阅 A",
    });
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/recommend/constraints");
    expect(init).toEqual(
      expect.objectContaining({
        method: "POST",
        body: JSON.stringify({ dimension: "feed", value: "f9", label: "订阅 A" }),
      }),
    );
    expect(result.id).toBe("c9");
  });

  it("deleteRecommendConstraint DELETE 撤销约束（数字 id 归一化为字符串）", async () => {
    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(json({ revoked: true }));
    await deleteRecommendConstraint(1);
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/recommend/constraints/1");
    expect(init?.method).toBe("DELETE");
  });

  it("getRecommendFeedbackOptions 读取某篇的负反馈选项", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      json({
        entryId: "e1",
        feed: { id: "f1", title: "订阅 A" },
        author: { key: "author-key", label: "某作者" },
        tags: [{ id: "t1", name: "营销", slug: "marketing" }],
        notInterested: true,
        moreLike: false,
      }),
    );
    const options = await getRecommendFeedbackOptions("e1");
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/recommend/entries/e1/feedback-options");
    expect(init?.method ?? "GET").toBe("GET");
    expect(options.tags[0]?.name).toBe("营销");
    expect(options.author.key).toBe("author-key");
    expect(options.feed.title).toBe("订阅 A");
  });

  it("setEntryMoreLike POST 多看这类（带 value）", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      json({ entryId: "e1", moreLike: true }),
    );
    const result = await setEntryMoreLike("e1", true);
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/entries/e1/more-like");
    expect(init).toEqual(
      expect.objectContaining({ method: "POST", body: JSON.stringify({ value: true }) }),
    );
    expect(result.moreLike).toBe(true);
  });

  it("diagnoseRecommendEntry 拼接入参请求诊断", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      json({ entryId: "e1", recommended: false, skipReasons: ["low_score"] }),
    );
    const diagnosis = await diagnoseRecommendEntry("e1");
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/recommend/diagnose?entryId=e1");
    expect(init?.method ?? "GET").toBe("GET");
    expect(diagnosis.recommended).toBe(false);
    expect(diagnosis.skipReasons).toEqual(["low_score"]);
  });

  it("getRecommendMemoryStatus 读取外部记忆状态", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      json({
        configured: true,
        provider: { kind: "memory", pluginId: "mem", id: "default", label: "本地记忆", selected: true },
        connected: true,
        lastRecallAt: "2026-12-31T01:00:00Z",
        cacheExpiresAt: "2026-12-31T01:05:00Z",
        itemCount: 12,
        lastError: "",
      }),
    );
    const status = await getRecommendMemoryStatus();
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/recommend/memory/status");
    expect(init?.method ?? "GET").toBe("GET");
    expect(status.connected).toBe(true);
    expect(status.itemCount).toBe(12);
  });

  it("refreshRecommendMemory 强制重新召回", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      json({ configured: true, provider: null, connected: false, lastRecallAt: "", cacheExpiresAt: "", itemCount: 0, lastError: "" }),
    );
    await refreshRecommendMemory();
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/recommend/memory/refresh");
    expect(init?.method).toBe("POST");
  });
});
