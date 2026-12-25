import { describe, expect, it } from "vitest";
import {
  normalizeVideoLayout,
  VIDEO_LAYOUT_DEFAULT,
  VIDEO_LAYOUT_OPTIONS,
  VIDEO_LIST_CONTAINER_CLASS,
  normalizeVideoColumns,
  videoGridColumnsClass,
} from "./video-grid-layout";

describe("video-grid-layout（issue #11：自动 + 列数直选）", () => {
  it("normalizeVideoColumns 只认 auto / 2/3/4/5/6，非法值回落默认 auto", () => {
    for (const columns of ["auto", 2, 3, 4, 5, 6] as const) {
      expect(normalizeVideoColumns(columns)).toBe(columns);
    }
    for (const bad of [1, 7, 0, -2, 2.5, "abc", null, undefined, true]) {
      expect(normalizeVideoColumns(bad)).toBe("auto");
    }
  });

  it("auto 输出原版响应式断点（sm 2 / lg 3 / xl 4），不套 360px 上限", () => {
    const cls = videoGridColumnsClass("auto");
    expect(cls).toContain("sm:grid-cols-2");
    expect(cls).toContain("lg:grid-cols-3");
    expect(cls).toContain("xl:grid-cols-4");
    expect(cls).not.toContain("360px");
  });

  it("固定列数输出字面量列模板（单卡 360px 封顶 + 居中），Tailwind 能扫描到", () => {
    for (const columns of [2, 3, 4, 5, 6] as const) {
      const cls = videoGridColumnsClass(columns);
      expect(cls).toContain(`sm:grid-cols-[repeat(2,minmax(0,360px))]`);
      expect(cls).toContain(`lg:grid-cols-[repeat(${columns},minmax(0,360px))]`);
      expect(cls).toContain("lg:justify-center");
    }
  });

  it("videoGridColumnsClass 对非法列数走归一化，绝不返回 undefined（回落默认 auto）", () => {
    const fallback = videoGridColumnsClass("auto");
    expect(
      videoGridColumnsClass("huge" as unknown as Parameters<typeof videoGridColumnsClass>[0]),
    ).toBe(fallback);
    expect(
      videoGridColumnsClass(99 as unknown as Parameters<typeof videoGridColumnsClass>[0]),
    ).toBe(fallback);
  });

});

describe("video-grid-layout 布局形态（grid / list）", () => {
  it("可选布局只有 grid / list，默认网格", () => {
    expect(VIDEO_LAYOUT_OPTIONS).toEqual(["grid", "list"]);
    expect(VIDEO_LAYOUT_DEFAULT).toBe("grid");
  });

  it("normalizeVideoLayout 只认 grid / list，其余一律回落默认 grid", () => {
    expect(normalizeVideoLayout("grid")).toBe("grid");
    expect(normalizeVideoLayout("list")).toBe("list");
    for (const bad of ["horizontal", "GRID", 1, true, null, undefined, {}]) {
      expect(normalizeVideoLayout(bad)).toBe("grid");
    }
  });

  it("列表容器是单列（flex-col），不套网格列模板", () => {
    expect(VIDEO_LIST_CONTAINER_CLASS).toContain("flex-col");
    expect(VIDEO_LIST_CONTAINER_CLASS).not.toContain("grid");
    expect(VIDEO_LIST_CONTAINER_CLASS).toContain("w-full");
    expect(VIDEO_LIST_CONTAINER_CLASS).toContain("max-w-3xl");
  });
});
