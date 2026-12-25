import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/api", () => ({
  warmTranslate: vi.fn().mockResolvedValue(true),
}));
vi.mock("@/lib/language-detect-async", () => ({
  needsTranslation: vi.fn().mockResolvedValue(true),
}));
vi.mock("@/stores/translation-store", () => ({
  translationActions: { isDisabled: vi.fn().mockReturnValue(false) },
}));

import { warmTranslate } from "@/api";
import { needsTranslation } from "@/lib/language-detect-async";
import { translationActions } from "@/stores/translation-store";
import { prepareEntryBriefTranslation } from "./entry-brief-translation";
import type { Entry, Feed } from "@/types/api";

const warmTranslateMock = vi.mocked(warmTranslate);
const needsTranslationMock = vi.mocked(needsTranslation);
const isDisabledMock = vi.mocked(translationActions.isDisabled);

const entry: Entry = {
  id: "entry-1",
  feedId: "feed-1",
  title: "FreshRSS",
  content: "<p>FreshRSS is a self-hosted RSS reader.</p>",
  read: false,
  starred: false,
  muted: false,
  publishedAt: "2024-01-01T00:00:00.000Z",
  createdAt: "2024-01-01T00:00:00.000Z",
  updatedAt: "2024-01-01T00:00:00.000Z",
};

const feed = { id: "feed-1", autoTranslate: null } as Feed;

beforeEach(() => {
  warmTranslateMock.mockReset();
  warmTranslateMock.mockResolvedValue(true);
  needsTranslationMock.mockReset();
  needsTranslationMock.mockResolvedValue(true);
  isDisabledMock.mockReset();
  isDisabledMock.mockReturnValue(false);
});

describe("prepareEntryBriefTranslation", () => {
  it("自动翻译生效时先把源内容交给 warmTranslate", async () => {
    await prepareEntryBriefTranslation(entry, {
      feed,
      autoTranslate: true,
      targetLanguage: "zh-CN",
    });
    expect(warmTranslateMock).toHaveBeenCalledWith({
      entryId: "entry-1",
      content: "<p>FreshRSS is a self-hosted RSS reader.</p>",
      title: "FreshRSS",
      isReadability: false,
    });
  });

  it("全局关闭且订阅未开启时不翻译", async () => {
    await prepareEntryBriefTranslation(entry, {
      feed,
      autoTranslate: false,
      targetLanguage: "zh-CN",
    });
    expect(warmTranslateMock).not.toHaveBeenCalled();
  });

  it("订阅级开启可覆盖全局关闭", async () => {
    await prepareEntryBriefTranslation(entry, {
      feed: { ...feed, autoTranslate: true },
      autoTranslate: false,
      targetLanguage: "zh-CN",
    });
    expect(warmTranslateMock).toHaveBeenCalledTimes(1);
  });

  it("条目手动禁用翻译或无需翻译时不调用", async () => {
    isDisabledMock.mockReturnValueOnce(true);
    await prepareEntryBriefTranslation(entry, {
      feed,
      autoTranslate: true,
      targetLanguage: "zh-CN",
    });
    expect(warmTranslateMock).not.toHaveBeenCalled();

    isDisabledMock.mockReturnValue(false);
    needsTranslationMock.mockResolvedValueOnce(false);
    await prepareEntryBriefTranslation(entry, {
      feed,
      autoTranslate: true,
      targetLanguage: "zh-CN",
    });
    expect(warmTranslateMock).not.toHaveBeenCalled();
  });
});
