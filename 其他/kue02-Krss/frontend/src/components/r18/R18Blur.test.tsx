import { describe, it, expect, vi } from "vitest";
import { render, screen, fireEvent } from "@testing-library/react";
import { R18Blur } from "./R18Blur";

describe("R18Blur", () => {
  it("active=false 时原样渲染 children（不模糊、无包裹副作用）", () => {
    const { container } = render(
      <R18Blur active={false}>
        <span>正文内容</span>
      </R18Blur>,
    );

    expect(screen.getByText("正文内容")).toBeTruthy();
    expect(container.querySelector('[style*="blur"]')).toBeNull();
  });

  it("active=true 时对内容应用较强模糊，且不再显示任何 R18 文字标识", () => {
    const { container } = render(
      <R18Blur active={true}>
        <span>正文内容</span>
      </R18Blur>,
    );

    const blurred = container.querySelector('[style*="blur(20px)"]');
    expect(blurred).not.toBeNull();
    // 内层带 inert：键盘 Tab 不再能聚焦到里面被模糊的 <a>/<button>
    expect(blurred?.hasAttribute("inert")).toBe(true);
    // 不再有文字徽标
    expect(screen.queryByText("R18")).toBeNull();
    expect(container.textContent).not.toContain("R18");
    // 内容本身仍在（只是被模糊，不是移除）
    expect(screen.getByText("正文内容")).toBeTruthy();
  });

  it("包裹在可点击卡片里时，点模糊内容仍能触发卡片 onClick（点击穿透）", () => {
    const onClick = vi.fn();
    render(
      <div data-testid="card" onClick={onClick}>
        <R18Blur active={true}>
          <span>正文内容</span>
        </R18Blur>
      </div>,
    );

    fireEvent.click(screen.getByText("正文内容"));
    expect(onClick).toHaveBeenCalledTimes(1);
  });
});
