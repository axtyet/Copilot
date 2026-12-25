import { afterEach, describe, expect, it } from "vitest";

import {
  applyUiFontToDocument,
  sanitizeBag,
} from "@/hooks/useUISettings";

afterEach(() => {
  document.documentElement.style.removeProperty("--krss-ui-font-family");
  document.getElementById("krss-ui-font-face")?.remove();
});

describe("界面字体设置清洗", () => {
  it("uiFontFamily / uiFontFamilyCjk 保留空串、截断超长值、丢弃脏类型", () => {
    const out = sanitizeBag({
      uiFontFamily: "  serif  ",
      uiFontFamilyCjk: "",
    });
    expect(out.uiFontFamily).toBe("serif");
    expect(out.uiFontFamilyCjk).toBe("");

    const long = "x".repeat(300);
    expect(sanitizeBag({ uiFontFamily: long }).uiFontFamily).toHaveLength(200);
    expect(sanitizeBag({ uiFontFamily: 123, uiFontFamilyCjk: { a: 1 } })).toEqual({});
  });
});

describe("applyUiFontToDocument", () => {
  it("分别设置时写入变量并注入别名 face；清空后移除变量与 face", () => {
    applyUiFontToDocument("serif", "mono");
    const root = document.documentElement;
    expect(root.style.getPropertyValue("--krss-ui-font-family")).toContain(
      "__krss_cjk_preset_mono",
    );
    const face = document.getElementById("krss-ui-font-face");
    expect(face?.textContent).toContain("@font-face");
    expect(face?.textContent).toContain("unicode-range:");

    applyUiFontToDocument("", undefined);
    expect(root.style.getPropertyValue("--krss-ui-font-family")).toBe("");
    expect(document.getElementById("krss-ui-font-face")).toBeNull();
  });

  it("同一字体不带别名 face，只用字体栈", () => {
    applyUiFontToDocument("serif", undefined);
    expect(document.documentElement.style.getPropertyValue("--krss-ui-font-family")).toContain(
      "Charter",
    );
    expect(document.getElementById("krss-ui-font-face")).toBeNull();
  });
});
