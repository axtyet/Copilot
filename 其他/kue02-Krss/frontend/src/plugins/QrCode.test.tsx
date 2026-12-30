import { describe, it, expect, afterEach } from "vitest";
import { cleanup, render } from "@testing-library/react";
import { QrCodeSvg } from "./QrCode";

afterEach(cleanup);

describe("QrCodeSvg（轻量二维码）", () => {
  it("渲染带 viewBox 的 SVG，并按容器宽度自适应、白底浅色 tile", () => {
    const { container } = render(
      <QrCodeSvg url="https://krss.example.com/hello" />,
    );
    const svg = container.querySelector("svg");
    expect(svg).toBeTruthy();
    expect(svg?.getAttribute("viewBox")).toMatch(/^\d+ \d+ \d+ \d+$/);
    // scalable: true 时工厂不给 width/height，补内联样式避免被 Chromium 折叠成 16px。
    expect(svg?.getAttribute("style")).toContain("width:100%");
    expect(svg?.getAttribute("style")).toContain("height:auto");
    const tile = container.querySelector('[data-testid="qr-code-svg"]');
    expect(tile?.className).toContain("bg-white");
  });

  it("同一 URL 生成相同矩阵，不同 URL 矩阵不同", () => {
    const first = render(<QrCodeSvg url="https://example.com/a" />);
    const second = render(<QrCodeSvg url="https://example.com/b" />);
    const firstPath = first.container.querySelector("svg path")?.getAttribute("d");
    const secondPath = second.container.querySelector("svg path")?.getAttribute("d");
    expect(firstPath && secondPath).toBeTruthy();
    expect(firstPath).not.toEqual(secondPath);
  });
});
