import { describe, expect, it } from "vitest";
import {
  INNER_PUSH_ANIMATE,
  PUSH_ANIMATE,
  PUSH_ANIMATE_NONE,
  PUSH_EXIT_NONE,
  PUSH_EXIT_WITH_ENTRY,
  PUSH_INITIAL,
  PUSH_INITIAL_NONE,
  PUSH_TRANSITION,
  SLIDE_ANIMATE,
  SLIDE_ANIMATE_OPACITY_DELAY,
  SLIDE_EXIT,
  SLIDE_INITIAL,
  SLIDE_TRANSITION,
  innerPushExitFor,
  innerPushInitialFor,
  pushAnimateFor,
  pushExitFor,
  pushInitialFor,
  pushPaneKey,
  resolveReaderTransition,
  slideContentKey,
} from "./reader-transition";

describe("第三栏转场触发条件（对齐 Nextflux ArticleView.jsx）", () => {
  it("还没选过任何条目时点第一条 → 推进（push）", () => {
    expect(resolveReaderTransition(null, "entry-1")).toBe("push");
    expect(pushPaneKey(null)).toBe("empty");
    expect(pushPaneKey("entry-1")).toBe("content");
  });

  it("已选中某条后再点另一条 → 内层整块推入（kind 沿用 slide，但不再是上下 50px 滑动）", () => {
    expect(resolveReaderTransition("entry-1", "entry-2")).toBe("slide");
    // 外层 key 不动（都是 content），只有内层 key 换 → 由内层 popLayout 做整块推入
    expect(pushPaneKey("entry-1")).toBe(pushPaneKey("entry-2"));
    expect(slideContentKey("entry-1")).not.toBe(slideContentKey("entry-2"));
    // 换文章不再是旧版 ±50px 的滑动：内层按方向用 pane 相对 100% 整块推入
    expect(innerPushInitialFor("right")).toEqual({ x: "100%" });
    expect(innerPushExitFor("right")).toEqual({ x: "-100%" });
  });

  it("同 id 重复选中 / 都没选中 → 无转场", () => {
    expect(resolveReaderTransition("entry-1", "entry-1")).toBe("none");
    expect(resolveReaderTransition(null, null)).toBe("none");
  });

  it("关闭（有值 → null）→ close", () => {
    expect(resolveReaderTransition("entry-1", null)).toBe("close");
  });

  it("数值与 Nextflux 原件一致（ArticleView.jsx L155-202）", () => {
    // 外层推进 L155-159 / L160 / L161-167 / L168-173
    expect(PUSH_INITIAL).toEqual({ opacity: 1, x: "100vw" });
    expect(PUSH_ANIMATE).toEqual({ opacity: 1, x: 0, scale: 1 });
    expect(PUSH_EXIT_WITH_ENTRY).toEqual({ opacity: 1, x: "100vw", scale: 1 });
    expect(PUSH_TRANSITION).toEqual({
      duration: 0.5,
      type: "spring",
      bounce: 0,
      ease: "easeInOut",
    });
    // 内层滑动 L193 / L194-200 / L201 / L202（无方向反转：进 +50，出 -50）
    expect(SLIDE_INITIAL).toEqual({ y: 50, opacity: 0 });
    expect(SLIDE_ANIMATE).toEqual({ y: 0, opacity: 1 });
    expect(SLIDE_ANIMATE_OPACITY_DELAY).toBe(0.05);
    expect(SLIDE_EXIT).toEqual({ y: -50, opacity: 0 });
    expect(SLIDE_TRANSITION).toEqual({ bounce: 0, ease: "easeInOut" });
  });

  it("推进方向：right 从右推入（x:100vw → 0）", () => {
    expect(pushInitialFor("right")).toEqual({ opacity: 1, x: "100vw" });
    expect(pushAnimateFor("right")).toEqual({ opacity: 1, x: 0, scale: 1 });
    expect(pushExitFor("right")).toEqual({
      opacity: 1,
      x: "100vw",
      scale: 1,
    });
  });

  it("推进方向：bottom 从下推入（y:100% → 0）", () => {
    expect(pushInitialFor("bottom")).toEqual({ opacity: 1, y: "100%" });
    expect(pushAnimateFor("bottom")).toEqual({ opacity: 1, y: 0, scale: 1 });
    expect(pushExitFor("bottom")).toEqual({
      opacity: 1,
      y: "100%",
      scale: 1,
    });
  });

  it("推进方向：none（无）不位移、不缩放，只保持不透明", () => {
    expect(pushInitialFor("none")).toEqual(PUSH_INITIAL_NONE);
    expect(pushInitialFor("none")).toEqual({});
    expect(pushAnimateFor("none")).toEqual(PUSH_ANIMATE_NONE);
    expect(pushAnimateFor("none")).toEqual({ opacity: 1 });
    expect(pushExitFor("none")).toEqual(PUSH_EXIT_NONE);
    expect(pushExitFor("none")).toEqual({});
  });

  it("换文章内层整块推入：right 用 pane 相对 100%（进 x:100% / 出 x:-100%）", () => {
    expect(innerPushInitialFor("right")).toEqual({ x: "100%" });
    expect(innerPushExitFor("right")).toEqual({ x: "-100%" });
    expect(INNER_PUSH_ANIMATE).toEqual({ x: 0, y: 0, opacity: 1 });
  });

  it("换文章内层整块推入：bottom 用 pane 相对 100%（进 y:100% / 出 y:-100%）", () => {
    expect(innerPushInitialFor("bottom")).toEqual({ y: "100%" });
    expect(innerPushExitFor("bottom")).toEqual({ y: "-100%" });
  });

  it("换文章内层：none / down 不做整块推入（返回空位移）", () => {
    expect(innerPushInitialFor("none")).toEqual({});
    expect(innerPushExitFor("none")).toEqual({});
    expect(innerPushInitialFor("down")).toEqual({});
    expect(innerPushExitFor("down")).toEqual({});
  });
});
