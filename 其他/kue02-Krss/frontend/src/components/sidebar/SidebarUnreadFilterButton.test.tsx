import { describe, expect, it, vi } from "vitest";
import { fireEvent, render, screen } from "@testing-library/react";
import { SidebarUnreadFilterButton } from "./SidebarUnreadFilterButton";

describe("SidebarUnreadFilterButton（第一栏筛选选中态）", () => {
  it("未选中：aria-pressed=false、描边漏斗，点击回调 true", () => {
    const onToggle = vi.fn();
    render(
      <SidebarUnreadFilterButton
        active={false}
        title="只显示有未读的源"
        label="只显示有未读的源"
        onToggle={onToggle}
      />,
    );
    const button = screen.getByTestId("sidebar-unread-filter");
    expect(button.getAttribute("aria-pressed")).toBe("false");
    expect(button.querySelector("svg")?.getAttribute("class")).not.toContain(
      "fill-current",
    );
    expect(screen.getByTitle("只显示有未读的源")).toBeTruthy();

    fireEvent.click(button);
    expect(onToggle).toHaveBeenCalledWith(true);
  });

  it("选中：aria-pressed=true、实心漏斗 + 与星标视图筛选同款的柔和强调底", () => {
    render(
      <SidebarUnreadFilterButton
        active
        title="显示全部源"
        label="显示全部源"
        onToggle={vi.fn()}
      />,
    );
    const button = screen.getByTestId("sidebar-unread-filter");
    expect(button.getAttribute("aria-pressed")).toBe("true");
    expect(button.querySelector("svg")?.getAttribute("class")).toContain(
      "fill-current",
    );
    expect(button.className).toContain("data-[selected=true]:text-foreground");
    expect(screen.getByTitle("显示全部源")).toBeTruthy();
  });
});
