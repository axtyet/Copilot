import { describe, expect, it } from "vitest";
import { defaultUISettings, sanitizeBag } from "./useUISettings";

describe("通知排布清理与已删除设置键（2026-12-25 设置页精简第一批）", () => {
  it("notificationLayout 合法值原样保留，非法值丢弃回落默认", () => {
    for (const value of ["timeline", "cards"]) {
      expect(sanitizeBag({ notificationLayout: value }).notificationLayout).toBe(value);
    }
    for (const bad of ["MODERN", "new", "", 1, true, null, {}]) {
      expect("notificationLayout" in sanitizeBag({ notificationLayout: bad })).toBe(false);
    }
    expect(defaultUISettings.notificationLayout).toBe("timeline");
  });

  it("已删除的键不再被 sanitize 保留（旧存储自动丢弃）", () => {
    const bag = sanitizeBag({
      notificationCardStyle: "modern",
      entryPrefetchConcurrency: 5,
      timelineCollapseByView: { notification: "3" },
    });
    expect("notificationCardStyle" in bag).toBe(false);
    expect("entryPrefetchConcurrency" in bag).toBe(false);
    expect("timelineCollapseByView" in bag).toBe(false);
  });

  it("expandLongByView 丢弃通知视图值（仅保留其他视图）", () => {
    const bag = sanitizeBag({
      expandLongByView: { article: true, social: true, notification: true },
    });
    expect(bag.expandLongByView).toMatchObject({ article: true, social: true });
    expect(
      Object.prototype.hasOwnProperty.call(bag.expandLongByView ?? {}, "notification"),
    ).toBe(false);
    expect(
      Object.prototype.hasOwnProperty.call(
        defaultUISettings.expandLongByView,
        "notification",
      ),
    ).toBe(false);
  });

  it("notificationBodyOnHover 保留（并入新样式后仍可切换卡片内 / 悬停浮块）", () => {
    expect(defaultUISettings.notificationBodyOnHover).toBe(false);
    expect(sanitizeBag({ notificationBodyOnHover: true }).notificationBodyOnHover).toBe(
      true,
    );
  });
});
