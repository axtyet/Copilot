import { describe, expect, it } from "vitest";
import { defaultUISettings, sanitizeBag } from "./useUISettings";

/**
 * 已读按钮动作（markReadAction）跨设备同步回来的脏值清洗：
 * 只认 "all" / "above"，其余（大小写变体、未知串、非字符串）一律丢弃，读方回落默认 all。
 * 否则头部用 `!== "all"` 判定，会把任何脏值当成 "above"，静默反转左右键语义。
 */
describe("已读按钮动作脏值清洗（markReadAction）", () => {
  it("合法值 all / above 原样保留", () => {
    for (const value of ["all", "above"]) {
      const bag = sanitizeBag({ markReadAction: value });
      expect(bag.markReadAction).toBe(value);
    }
  });

  it("非法值被丢弃（读方回落默认 all）", () => {
    for (const bad of ["ABOVE", "Above", "", "visible", "none", 1, true, null, {}]) {
      const bag = sanitizeBag({ markReadAction: bad });
      expect("markReadAction" in bag).toBe(false);
    }
  });

  it("默认值是 all", () => {
    expect(defaultUISettings.markReadAction).toBe("all");
  });
});
