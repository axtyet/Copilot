import { act, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";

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

import { MobileEntryContentSwitch } from "./MobileEntryContentSwitch";
import { setMobileEntrySwitchDirection } from "./mobile-entry-switch";

beforeEach(() => {
  state.reduceMotion = false;
  state.articlePushDirection = "right";
  act(() => setMobileEntrySwitchDirection("next"));
});

describe("MobileEntryContentSwitch", () => {
  it("首次挂载只渲染当前文章，方向由 store 决定", () => {
    const { container } = render(
      <MobileEntryContentSwitch entryId="a">
        <div>article A</div>
      </MobileEntryContentSwitch>,
    );
    expect(
      container.querySelector('[data-mobile-entry-switch="next"]'),
    ).toBeTruthy();
    expect(
      container.querySelector('[data-mobile-entry-switch-slide="a"]'),
    ).toBeTruthy();
    expect(screen.getByText("article A")).toBeTruthy();
  });

  it("换文章时按新方向挂载进场块，不经过空白帧", async () => {
    const { container, rerender } = render(
      <MobileEntryContentSwitch entryId="a">
        <div>article A</div>
      </MobileEntryContentSwitch>,
    );

    act(() => setMobileEntrySwitchDirection("previous"));
    rerender(
      <MobileEntryContentSwitch entryId="b">
        <div>article B</div>
      </MobileEntryContentSwitch>,
    );

    await waitFor(() =>
      expect(
        container.querySelector('[data-mobile-entry-switch-slide="b"]'),
      ).toBeTruthy(),
    );
    expect(
      container.querySelector('[data-mobile-entry-switch]')?.getAttribute(
        "data-mobile-entry-switch",
      ),
    ).toBe("previous");
    expect(screen.getByText("article B")).toBeTruthy();
  });

  it("减少动态效果时直接瞬时替换，不保留退场块", () => {
    state.reduceMotion = true;
    const { container, rerender } = render(
      <MobileEntryContentSwitch entryId="a">
        <div>article A</div>
      </MobileEntryContentSwitch>,
    );
    expect(
      container.querySelector('[data-mobile-entry-switch="none"]'),
    ).toBeTruthy();

    rerender(
      <MobileEntryContentSwitch entryId="b">
        <div>article B</div>
      </MobileEntryContentSwitch>,
    );
    expect(screen.queryByText("article A")).toBeNull();
    expect(screen.getByText("article B")).toBeTruthy();
  });

  it("正文推入方向为「无」时同样不做切换动画", () => {
    state.articlePushDirection = "none";
    const { container } = render(
      <MobileEntryContentSwitch entryId="a">
        <div>article A</div>
      </MobileEntryContentSwitch>,
    );
    expect(
      container.querySelector('[data-mobile-entry-switch="none"]'),
    ).toBeTruthy();
  });
});