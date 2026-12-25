import { beforeEach, describe, expect, it, vi } from "vitest";

import { fetchReadableContent, updateAISettings, updateFeedAI } from "@/api";
import type { AISettings } from "@/types/settings";

const baseSettings: AISettings = {
  provider: "openai",
  apiKey: "",
  baseUrl: "",
  model: "gpt-4o-mini",
  requestOptions: {},
  summaryLanguage: "zh",
  translateChannel: "google",
  translateChannels: ["google"],
  fallbackToModel: true,
  useProxy: false,
  autoTranslate: false,
  autoSummary: false,
  qualityRescoreOnFullText: true,
  rateLimit: 0,
};

const jsonResponse = (payload: unknown): Response =>
  new Response(JSON.stringify(payload), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });

describe("AI 质量打分设置序列化（issue #12）", () => {
  beforeEach(() => {
    vi.restoreAllMocks();
  });

  it("updateAISettings 把全文重打分字段一并提交", async () => {
    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(jsonResponse(baseSettings));

    await updateAISettings(baseSettings);

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/settings/ai");
    expect(init).toEqual(
      expect.objectContaining({
        method: "PUT",
        body: JSON.stringify(baseSettings),
      }),
    );

    const body = JSON.parse(String(init?.body)) as AISettings;
    expect(body.qualityRescoreOnFullText).toBe(true);
  });

  it("updateFeedAI 提交订阅级 qualityAutoScore 覆盖（含 null 跟随全局）", async () => {
    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(jsonResponse({ id: "f1" }));

    await updateFeedAI("f1", { qualityAutoScore: null, autoTranslate: true });

    const [url, init] = fetchMock.mock.calls[0]!;
    expect(url).toBe("/api/feeds/f1/ai");
    expect(init).toEqual(expect.objectContaining({ method: "PATCH" }));

    const body = JSON.parse(String(init?.body)) as Record<string, unknown>;
    expect(body.qualityAutoScore).toBeNull();
    expect(body.autoTranslate).toBe(true);
  });

  it("fetchReadableContent 仅在传 rescore 时拼 rescore=1", async () => {
    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(jsonResponse({ readableContent: "hi" }))
      .mockResolvedValueOnce(jsonResponse({ readableContent: "hi" }))
      .mockResolvedValueOnce(jsonResponse({ readableContent: "hi" }));

    await fetchReadableContent("e1", undefined, false, true);
    await fetchReadableContent("e1", undefined, true, true);
    await fetchReadableContent("e1");

    const urls = fetchMock.mock.calls.map(([url]) => String(url));
    expect(urls[0]).toBe("/api/entries/e1/fetch-readable?rescore=1");
    expect(urls[1]).toBe("/api/entries/e1/fetch-readable?force=1&rescore=1");
    expect(urls[2]).toBe("/api/entries/e1/fetch-readable");
  });
});
