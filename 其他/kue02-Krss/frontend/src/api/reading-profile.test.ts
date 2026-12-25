import { beforeEach, describe, expect, it, vi } from "vitest";

import {
  getDecisionLabels,
  getReadingProfile,
  rescoreDecisions,
  setEntryInterested,
  setEntryNotInterested,
} from "@/api";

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

const jsonResponse = (payload: unknown): Response =>
  new Response(JSON.stringify(payload), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });

describe("阅读判定层 API", () => {
  beforeEach(() => {
    vi.restoreAllMocks();
    vi.stubGlobal("localStorage", storage);
    localStorage.clear();
  });

  it("getReadingProfile 只读取自动画像 learned", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      jsonResponse({
        learned: "想看：\n- AI 编程\n不想看：\n- 营销推广",
        learnedAt: "2026-12-24T00:00:00Z",
      }),
    );

    const profile = await getReadingProfile();

    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/ai/reading-profile");
    expect(init?.method ?? "GET").toBe("GET");
    expect(profile).toEqual({
      learned: "想看：\n- AI 编程\n不想看：\n- 营销推广",
      learnedAt: "2026-12-24T00:00:00Z",
    });
  });

  it("setEntryInterested 以 POST 提交 value", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      jsonResponse({ entryId: "7", interested: true }),
    );

    const result = await setEntryInterested("7", true);

    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/entries/7/interested");
    expect(init).toEqual(
      expect.objectContaining({
        method: "POST",
        body: JSON.stringify({ value: true }),
      }),
    );
    expect(result).toEqual({ entryId: "7", interested: true });
  });

  it("setEntryNotInterested 以 POST 提交 value", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(
      jsonResponse({ entryId: "7", notInterested: true }),
    );

    const result = await setEntryNotInterested("7", true);

    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/entries/7/not-interested");
    expect(init).toEqual(
      expect.objectContaining({
        method: "POST",
        body: JSON.stringify({ value: true }),
      }),
    );
    expect(result).toEqual({ entryId: "7", notInterested: true });
  });

  it("getDecisionLabels 拼接入参并只返回已判定条目", async () => {
    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(
        jsonResponse({
          items: [
            { entryId: "1", want: 0.75, skipProb: 0.05, confidence: 0.9 },
          ],
        }),
      );

    const labels = await getDecisionLabels(["1", "2"]);

    const [url] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/ai/decision/labels?entryIds=1%2C2");
    expect(labels).toHaveLength(1);
    expect(labels[0]?.entryId).toBe("1");
  });

  it("getDecisionLabels 空入参不发请求并返回空数组", async () => {
    const fetchMock = vi.spyOn(globalThis, "fetch");
    await expect(getDecisionLabels([])).resolves.toEqual([]);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("rescoreDecisions 后台排队并回传 queued 数", async () => {
    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(jsonResponse({ queued: 12 }));

    const result = await rescoreDecisions(200);

    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/ai/decision/rescore");
    expect(init).toEqual(
      expect.objectContaining({
        method: "POST",
        body: JSON.stringify({ limit: 200 }),
      }),
    );
    expect(result.queued).toBe(12);
  });

});
