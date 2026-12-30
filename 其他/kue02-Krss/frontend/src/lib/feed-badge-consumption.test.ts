import { afterEach, describe, expect, it, vi } from "vitest";
import {
  FEED_BADGE_CONSUMED_STORAGE_KEY,
  MAX_CONSUMED_FEEDS,
  consumeFeedBadges,
  getFeedBadgeConsumedSnapshot,
  pruneFeedBadgeConsumed,
  pruneFeedBadgeConsumedForFeed,
  resetFeedBadgeConsumedForTest,
  subscribeFeedBadgeConsumed,
} from "./feed-badge-consumption";

afterEach(() => {
  resetFeedBadgeConsumedForTest({});
  window.localStorage.clear();
});

describe("feed-badge-consumption", () => {
  it("按 feedId + badgeKey 记录消费 token；重复消费同一 token 不触发变更", () => {
    expect(consumeFeedBadges(undefined, [{ key: "sync:miniflux", token: "t1" }])).toBe(false);
    expect(consumeFeedBadges("5", [])).toBe(false);
    expect(consumeFeedBadges("5", [{ key: "sync:miniflux", token: "t1" }])).toBe(true);
    expect(getFeedBadgeConsumedSnapshot()).toEqual({ "5": { "sync:miniflux": "t1" } });
    expect(consumeFeedBadges("5", [{ key: "sync:miniflux", token: "t1" }])).toBe(false);
    expect(consumeFeedBadges("5", [{ key: "sync:miniflux", token: "t2" }])).toBe(true);
    expect(getFeedBadgeConsumedSnapshot()).toEqual({ "5": { "sync:miniflux": "t2" } });
    // 不同 feed 独立
    expect(consumeFeedBadges("6", [{ key: "sync:miniflux", token: "t1" }])).toBe(true);
    expect(getFeedBadgeConsumedSnapshot()).toEqual({
      "5": { "sync:miniflux": "t2" },
      "6": { "sync:miniflux": "t1" },
    });
  });

  it("跨标签页 storage 事件同步消费记录（忽略其他 key）", () => {
    const listener = vi.fn();
    const unsubscribe = subscribeFeedBadgeConsumed(listener);
    const payload = JSON.stringify({ "7": { "sync:miniflux": "t9" } });

    window.dispatchEvent(
      new StorageEvent("storage", { key: "other.key", newValue: "{}" }),
    );
    expect(getFeedBadgeConsumedSnapshot()).toEqual({});
    expect(listener).not.toHaveBeenCalled();

    window.dispatchEvent(
      new StorageEvent("storage", {
        key: FEED_BADGE_CONSUMED_STORAGE_KEY,
        newValue: payload,
      }),
    );
    expect(getFeedBadgeConsumedSnapshot()).toEqual({ "7": { "sync:miniflux": "t9" } });
    expect(listener).toHaveBeenCalledTimes(1);

    // 相同内容不重复通知
    window.dispatchEvent(
      new StorageEvent("storage", {
        key: FEED_BADGE_CONSUMED_STORAGE_KEY,
        newValue: payload,
      }),
    );
    expect(listener).toHaveBeenCalledTimes(1);

    // 另一标签页清空（removeItem）→ 本页清空
    window.dispatchEvent(
      new StorageEvent("storage", { key: FEED_BADGE_CONSUMED_STORAGE_KEY, newValue: null }),
    );
    expect(getFeedBadgeConsumedSnapshot()).toEqual({});
    expect(listener).toHaveBeenCalledTimes(2);
    unsubscribe();
  });

  it("清理过期 token（同 key token 变化删除）与已删除订阅记录；不在当前层集合的 key 保留", () => {
    resetFeedBadgeConsumedForTest({
      "5": { a: "t1", b: "t2", c: "t3" },
      "6": { "sync:miniflux": "t4" },
    });
    // b 的 token 已过期（t2 → tX）→ 删除；c 不在当前可见层（可能插件目录未就绪）→ 保留
    expect(
      pruneFeedBadgeConsumedForFeed("5", [
        { key: "a", token: "t1" },
        { key: "b", token: "tX" },
      ]),
    ).toBe(true);
    expect(getFeedBadgeConsumedSnapshot()).toEqual({
      "5": { a: "t1", c: "t3" },
      "6": { "sync:miniflux": "t4" },
    });
    // 剩余 token 也变化后移除整条 feed 记录（c 不在第一次的层集合里所以第一次保留）
    expect(
      pruneFeedBadgeConsumedForFeed("5", [
        { key: "a", token: "tX" },
        { key: "c", token: "t2" },
      ]),
    ).toBe(true);
    expect(getFeedBadgeConsumedSnapshot()).toEqual({ "6": { "sync:miniflux": "t4" } });

    // 已删除订阅（不在 feeds 列表里）的记录清理
    expect(pruneFeedBadgeConsumed(new Set(["5"]))).toBe(true);
    expect(getFeedBadgeConsumedSnapshot()).toEqual({});
  });

  it("消费记录超过上限时丢弃最早记录，避免无限累积", () => {
    for (let i = 0; i < MAX_CONSUMED_FEEDS + 2; i += 1) {
      consumeFeedBadges(String(i), [{ key: "sync:miniflux", token: "t1" }]);
    }
    const keys = Object.keys(getFeedBadgeConsumedSnapshot());
    expect(keys).toHaveLength(MAX_CONSUMED_FEEDS);
    expect(keys[0]).toBe("2");
    expect(keys[keys.length - 1]).toBe(String(MAX_CONSUMED_FEEDS + 1));
  });
});
