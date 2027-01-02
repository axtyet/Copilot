import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, render, screen } from "@testing-library/react";
import { EntryCardBlur } from "./EntryCardBlur";
import type { EntryCardDecorationState } from "@/plugins/entry-card-decorations";

const decorState = vi.hoisted(() => ({
  value: "unknown" as EntryCardDecorationState,
}));

vi.mock("@/plugins/entry-card-decorations", () => ({
  useEntryCardDecoration: () => decorState.value,
  getEntryCardDecorationState: () => decorState.value,
  invalidateEntryCardDecorations: vi.fn(),
  resetEntryCardDecorations: vi.fn(),
}));

beforeEach(() => {
  decorState.value = "unknown";
});

afterEach(cleanup);

describe("EntryCardBlur", () => {
  it("clear 态原样渲染 children，零包裹", () => {
    decorState.value = "clear";
    const { container } = render(
      <EntryCardBlur entryId="1">
        <span>卡片标题</span>
      </EntryCardBlur>,
    );
    expect(screen.getByText("卡片标题")).toBeTruthy();
    expect(container.querySelector("[data-entry-card-blur]")).toBeNull();
  });

  it("unknown 态占位不闪现，children 保留但整体透明", () => {
    decorState.value = "unknown";
    const { container } = render(
      <EntryCardBlur entryId="1">
        <span>卡片标题</span>
      </EntryCardBlur>,
    );
    expect(screen.getByText("卡片标题")).toBeTruthy();
    const wrapper = container.firstElementChild as HTMLElement;
    expect(wrapper.style.opacity).toBe("0");
    expect(wrapper.getAttribute("aria-hidden")).toBe("true");
    expect(wrapper.className).toContain("pointer-events-none");
    expect(wrapper.className).toContain("select-none");
    expect(container.querySelector("[data-entry-card-blur]")).toBeNull();
  });

  it("blur 态整卡一层模糊，标题等全部内容落在同一模糊层内", () => {
    decorState.value = "blur";
    const { container } = render(
      <EntryCardBlur entryId="1">
        <span>卡片标题</span>
        <span>摘要内容</span>
      </EntryCardBlur>,
    );
    const root = container.querySelector("[data-entry-card-blur]");
    expect(root).not.toBeNull();
    // 外层就是设置页 SectionCard 同款表皮：rounded-2xl / 发丝线 / 半透明白底 / 轻阴影
    expect(root?.className).toContain("rounded-2xl");
    expect(root?.className).toContain("border-border/60");
    expect(root?.className).toContain("bg-card/30");
    expect(root?.className).toContain("shadow-nf-sm");

    const inner = root!.firstElementChild as HTMLElement;
    expect(inner.getAttribute("aria-hidden")).toBe("true");
    expect(inner?.className).toContain("pointer-events-none");
    expect(inner?.className).toContain("select-none");
    expect(inner?.style.filter).toContain("blur(10px)");
    // 标题与摘要都在同一个模糊内层里，没有被拆成多块
    expect(inner?.textContent).toContain("卡片标题");
    expect(inner?.textContent).toContain("摘要内容");

    // 最上层磨砂表皮只做柔化、不拦截点击，也不带任何文字
    const overlay = root!.lastElementChild;
    expect(overlay?.className).toContain("pointer-events-none");
    expect(overlay?.className).toContain("backdrop-blur-sm");
    expect(overlay?.textContent).toBe("");
  });

  it("fill 态内层撑满父容器", () => {
    decorState.value = "blur";
    const { container } = render(
      <EntryCardBlur entryId="1" fill>
        <span>满高卡片</span>
      </EntryCardBlur>,
    );
    const inner = container.querySelector("[data-entry-card-blur]")!
      .firstElementChild;
    expect(inner?.className).toContain("h-full");
    expect(inner?.className).toContain("w-full");
  });

  it("不出现任何隐藏内容的文字标签", () => {
    decorState.value = "blur";
    render(
      <EntryCardBlur entryId="1">
        <span>卡片标题</span>
      </EntryCardBlur>,
    );
    expect(screen.queryByText(/R18/i)).toBeNull();
  });
});
