/**
 * `translation-service` 的批次池隔离单测。
 *
 * 这一层只关心一件事：**不同视图的批次不能互相打断**（同池仍保持「后一批 abort 前一批」）。
 * 所以用「永不 yield、被 abort 时 reject」的生成器模拟在飞长连接，断言各 signal 的 aborted
 * 状态，顺带钉住跨池共享的 `inFlightBatchArticles`（不让 A 池清理误删 B 池在翻的 id）。
 */

import { beforeEach, describe, expect, it, vi } from "vitest";

const { mockStreamBatchTranslate, mockSet, mockSetStatus } = vi.hoisted(() => ({
  mockStreamBatchTranslate: vi.fn(),
  mockSet: vi.fn(),
  mockSetStatus: vi.fn(),
}));

vi.mock("@/api", () => ({
  streamBatchTranslate: mockStreamBatchTranslate,
}));

vi.mock("@/stores/translation-store", () => ({
  translationActions: {
    set: mockSet,
    setStatus: mockSetStatus,
  },
}));

import {
  cancelAllBatchTranslations,
  cancelBatchTranslations,
  isArticleTranslating,
  translateArticlesBatch,
} from "./translation-service";

/** 制造一个 AbortError（与 fetch/AbortController 抛出的同名） */
function abortError(): Error {
  const error = new Error("Aborted");
  error.name = "AbortError";
  return error;
}

/** 「永不 yield、被 abort 时 reject」的生成器，模拟一条在飞的长连接 */
function pendingStream(signal?: AbortSignal): AsyncGenerator<never> {
  return (async function* () {
    await new Promise<never>((_, reject) => {
      if (signal?.aborted) {
        reject(abortError());
        return;
      }
      signal?.addEventListener("abort", () => reject(abortError()), {
        once: true,
      });
    });
    // 正常流程走不到这里；显式 yield 保持生成器形状
    yield undefined as never;
  })();
}

function article(id: string) {
  return { id, title: `t${id}`, summary: "" };
}

/** mock 每次调用记录到的 signal，便于断言「谁被 abort」 */
let signals: AbortSignal[];

beforeEach(() => {
  vi.clearAllMocks();
  // 清空上一个用例残留的池 / 在飞集合
  cancelAllBatchTranslations();
  signals = [];
  mockStreamBatchTranslate.mockImplementation(
    (_articles: unknown, signal: AbortSignal) => {
      signals.push(signal);
      return pendingStream(signal);
    },
  );
});

describe("translateArticlesBatch：批次池隔离", () => {
  it("同一池再次调用会 abort 自己上一批", async () => {
    const first = translateArticlesBatch([article("1")], "zh-CN", "list");
    const firstSignal = signals[0];
    expect(firstSignal?.aborted).toBe(false);

    const second = translateArticlesBatch([article("2")], "zh-CN", "list");
    // 上一批被同池新批次 abort
    expect(firstSignal?.aborted).toBe(true);
    expect(signals[1]?.aborted).toBe(false);

    // 收尾：第二批还在飞，取消掉让 promise 落地
    cancelBatchTranslations("list");
    await Promise.allSettled([first, second]);
  });

  it("不同池互不 abort", async () => {
    const picture = translateArticlesBatch([article("1")], "zh-CN", "picture");
    const video = translateArticlesBatch([article("2")], "zh-CN", "video");

    expect(signals[0]?.aborted).toBe(false);
    expect(signals[1]?.aborted).toBe(false);

    cancelAllBatchTranslations();
    await Promise.allSettled([picture, video]);
  });
});

describe("cancelBatchTranslations", () => {
  it("只 abort 指定池，其它池不受影响", async () => {
    const picture = translateArticlesBatch([article("1")], "zh-CN", "picture");
    const video = translateArticlesBatch([article("2")], "zh-CN", "video");

    cancelBatchTranslations("picture");
    expect(signals[0]?.aborted).toBe(true);
    expect(signals[1]?.aborted).toBe(false);

    cancelAllBatchTranslations();
    await Promise.allSettled([picture, video]);
  });

  it("一个池清理不会误删另一个池仍在翻的同 id", async () => {
    // 同一个条目 id 同时出现在两个池（不同视图），取消其中一个池后另一个仍应视为在翻
    const picture = translateArticlesBatch([article("1")], "zh-CN", "picture");
    const video = translateArticlesBatch([article("1")], "zh-CN", "video");

    expect(isArticleTranslating("1")).toBe(true);
    cancelBatchTranslations("picture");
    expect(isArticleTranslating("1")).toBe(true); // video 仍在翻

    cancelAllBatchTranslations();
    expect(isArticleTranslating("1")).toBe(false);
    await Promise.allSettled([picture, video]);
  });
});

describe("cancelAllBatchTranslations", () => {
  it("abort 所有池并清空跨池在飞集合", async () => {
    const picture = translateArticlesBatch([article("1")], "zh-CN", "picture");
    const video = translateArticlesBatch([article("2")], "zh-CN", "video");

    cancelAllBatchTranslations();
    expect(signals[0]?.aborted).toBe(true);
    expect(signals[1]?.aborted).toBe(true);
    expect(isArticleTranslating("1")).toBe(false);
    expect(isArticleTranslating("2")).toBe(false);

    await Promise.allSettled([picture, video]);
  });
});

describe("正常流式写库", () => {
  it("把每条结果写进 store，并带 provider 时写摘要状态", async () => {
    mockStreamBatchTranslate.mockImplementation(async function* () {
      yield { id: "1", title: "译一", summary: "摘要一", provider: "Google" };
    });

    await translateArticlesBatch([article("1")], "zh-CN", "list");

    expect(mockSet).toHaveBeenCalledWith("1", "zh-CN", {
      title: "译一",
      summary: "摘要一",
    });
    expect(mockSetStatus).toHaveBeenCalledWith("1", "zh-CN", {
      summary: { state: "done", provider: "Google", model: undefined },
    });
  });
});
