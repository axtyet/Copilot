import { render, screen, waitFor } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";

/**
 * 三栏正文区转场的组件级回归守卫。
 *
 * 背景：本次把「切换文章只上下 50px 滑动」修成「每次切换按方向整块推入」
 * （内层 popLayout，key=entryId）。纯常量单测（reader-transition.test.ts）
 * 只能校验数值，抓不到「组件到底有没有按 entryId 换键、有没有真的渲染两块」，
 * 这里补一层结构级断言：空态 / 选中 / 换文章 / 「无」档四种状态。
 */
const state = vi.hoisted(() => ({
  reduceMotion: false,
  articlePushDirection: "right" as string,
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => {
    if (key === "reduceMotion") return state.reduceMotion;
    if (key === "articlePushDirection") return state.articlePushDirection;
    return undefined;
  },
}));

import { EntryContentTransition } from "./EntryContentTransition";

describe("EntryContentTransition 三栏转场结构", () => {
  it("未选中时渲染空态 pane，占位内容可见", () => {
    const { container } = render(
      <EntryContentTransition entryId={null}>
        <div>empty-placeholder</div>
      </EntryContentTransition>,
    );
    expect(container.querySelector('[data-transition-pane="empty"]')).toBeTruthy();
    expect(container.querySelector('[data-transition-slide="empty"]')).toBeTruthy();
    expect(screen.getByText("empty-placeholder")).toBeTruthy();
  });

  it("选中后渲染 content pane，内层 slide 键为当前 entryId", () => {
    state.articlePushDirection = "right";
    const { container } = render(
      <EntryContentTransition entryId="a">
        <div>article A</div>
      </EntryContentTransition>,
    );
    expect(container.querySelector('[data-transition-pane="content"]')).toBeTruthy();
    expect(container.querySelector('[data-transition-slide="a"]')).toBeTruthy();
    expect(screen.getByText("article A")).toBeTruthy();
  });

  it("换文章时新内层键挂载（每次切换都触发整块推入）", async () => {
    state.articlePushDirection = "right";
    const { container, rerender } = render(
      <EntryContentTransition entryId="a">
        <div>article A</div>
      </EntryContentTransition>,
    );
    rerender(
      <EntryContentTransition entryId="b">
        <div>article B</div>
      </EntryContentTransition>,
    );
    await waitFor(() =>
      expect(container.querySelector('[data-transition-slide="b"]')).toBeTruthy(),
    );
    expect(screen.getByText("article B")).toBeTruthy();
  });

  it("「无」档 / reduceMotion 结构完整、不报错", () => {
    state.articlePushDirection = "none";
    state.reduceMotion = true;
    const { container } = render(
      <EntryContentTransition entryId="a">
        <div>article A</div>
      </EntryContentTransition>,
    );
    expect(container.querySelector('[data-transition-slide="a"]')).toBeTruthy();
    state.reduceMotion = false;
    state.articlePushDirection = "right";
  });
});
