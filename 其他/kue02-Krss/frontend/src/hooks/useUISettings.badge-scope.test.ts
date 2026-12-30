import { describe, expect, it } from "vitest";
import { defaultUISettings, sanitizeBag } from "./useUISettings";

describe("订阅图标角标显示范围默认值", () => {
  it("未设置过时默认 both：侧栏与条目各视图都渲染", () => {
    expect(defaultUISettings.feedIconBadgeScope).toBe("both");
  });

  it("脏 scope 值被清洗丢弃，合并默认后回落 both", () => {
    const bag = sanitizeBag({ feedIconBadgeScope: "bogus" });
    expect("feedIconBadgeScope" in bag).toBe(false);
    expect({ ...defaultUISettings, ...bag }.feedIconBadgeScope).toBe("both");
  });

  it("合法 scope 值原样保留（不覆盖用户显式选择）", () => {
    expect(sanitizeBag({ feedIconBadgeScope: "sidebar" }).feedIconBadgeScope).toBe("sidebar");
    expect(sanitizeBag({ feedIconBadgeScope: "entries" }).feedIconBadgeScope).toBe("entries");
    expect(sanitizeBag({ feedIconBadgeScope: "both" }).feedIconBadgeScope).toBe("both");
  });
});
