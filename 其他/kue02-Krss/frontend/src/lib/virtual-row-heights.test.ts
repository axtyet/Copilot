import { beforeEach, describe, expect, it } from "vitest";
import {
  __resetVirtualRowHeightsForTest,
  getListAverage,
  getRowHeight,
  recordRowHeight,
} from "./virtual-row-heights";

describe("virtual-row-heights", () => {
  beforeEach(() => {
    __resetVirtualRowHeightsForTest();
  });

  it("未测量时返回 undefined / 兜底值", () => {
    expect(getRowHeight("feed", "e1")).toBeUndefined();
    expect(getListAverage("feed", 700)).toBe(700);
  });

  it("记录单行高度后可命中", () => {
    recordRowHeight("feed", "e1", 480);
    expect(getRowHeight("feed", "e1")).toBe(480);
    expect(getListAverage("feed", 700)).toBe(480);
  });

  it("均值随多行增量更新", () => {
    recordRowHeight("feed", "e1", 400);
    recordRowHeight("feed", "e2", 600);
    expect(getListAverage("feed", 1)).toBe(500);
  });

  it("同一行重复测量只更新均值差额，样本数不增加", () => {
    recordRowHeight("feed", "e1", 400);
    recordRowHeight("feed", "e2", 600);
    recordRowHeight("feed", "e1", 800); // e1 由 400 变 800
    // (400 + 600) -> 均值 500，e1 替换为 800 -> 500 + (800-400)/2 = 700
    expect(getListAverage("feed", 1)).toBe(700);
    expect(getRowHeight("feed", "e1")).toBe(800);
  });

  it("不同列表键互不影响", () => {
    recordRowHeight("feedA", "e1", 300);
    recordRowHeight("feedB", "e1", 900);
    expect(getRowHeight("feedA", "e1")).toBe(300);
    expect(getRowHeight("feedB", "e1")).toBe(900);
  });

  it("忽略非法高度", () => {
    recordRowHeight("feed", "e1", 0);
    recordRowHeight("feed", "e2", -10);
    recordRowHeight("feed", "e3", Number.NaN);
    recordRowHeight("feed", "e4", 50000);
    expect(getRowHeight("feed", "e1")).toBeUndefined();
    expect(getRowHeight("feed", "e4")).toBeUndefined();
    expect(getListAverage("feed", 700)).toBe(700);
  });

  it("超过单列表上限淘汰时同步修正均值，不漂移也不重复计数", () => {
    // 插入 2000 行，高度 100..2099；再插 1 行高度 2100 -> 触发淘汰最早的 500 行。
    for (let i = 0; i < 2000; i += 1) {
      recordRowHeight("big", `e${i}`, 100 + i);
    }
    recordRowHeight("big", "e2000", 2100);

    // 存活 e500..e2000（高度 600..2100，共 1501 行），均值 = (600+2100)/2 = 1350。
    expect(getRowHeight("big", "e0")).toBeUndefined();
    expect(getListAverage("big", 0)).toBe(1350);

    // 再测被淘汰的 e0：应作为新样本计入（n+1、sum+100），而非把历史重复计入。
    recordRowHeight("big", "e0", 100);
    expect(getRowHeight("big", "e0")).toBe(100);
    expect(getListAverage("big", 0)).toBe(Math.round((1350 * 1501 + 100) / 1502));
  });
});
