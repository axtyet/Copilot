import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, render } from "@testing-library/react";
import { NotificationModernExpandButton } from "./NotificationModernExpandButton";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
  }),
}));

const env = vi.hoisted(() => ({
  isMobile: false,
  contentPanelBackground: true,
}));

vi.mock("@/hooks/useIsMobile", () => ({
  useIsMobile: () => env.isMobile,
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) =>
    key === "contentPanelBackground" ? env.contentPanelBackground : undefined,
}));

describe("NotificationModernExpandButton", () => {
  beforeEach(() => {
    env.isMobile = false;
    env.contentPanelBackground = true;
  });

  it("桌面白色面板：三角遮罩用 --surface 融入面板，不出现色块", () => {
    const { container } = render(
      <NotificationModernExpandButton
        entryId="e1"
        expanded={false}
        onToggle={() => {}}
      />,
    );
    const veil = container.querySelector<HTMLElement>(
      "[data-notification-expand-veil]",
    )!;
    expect(veil.style.background).toContain("var(--surface)");
    expect(veil.style.background).not.toContain("var(--background)");
    expect(veil.style.background).not.toContain("rgba(0, 0, 0");
    expect(veil.style.clipPath).toContain("polygon");
  });

  it("关闭内容区白色背景：三角遮罩改用 --background 贴合页面底色", () => {
    env.contentPanelBackground = false;
    const { container } = render(
      <NotificationModernExpandButton
        entryId="e2"
        expanded={false}
        onToggle={() => {}}
      />,
    );
    const veil = container.querySelector<HTMLElement>(
      "[data-notification-expand-veil]",
    )!;
    expect(veil.style.background).toContain("var(--background)");
  });

  it("移动端列表页始终透出 --background：遮罩用 --background 而非白色面板色", () => {
    env.isMobile = true;
    const { container } = render(
      <NotificationModernExpandButton
        entryId="e3"
        expanded={false}
        onToggle={() => {}}
      />,
    );
    const veil = container.querySelector<HTMLElement>(
      "[data-notification-expand-veil]",
    )!;
    expect(veil.style.background).toContain("var(--background)");
    expect(veil.style.background).not.toContain("var(--surface)");
  });

  it("只保留渐隐大箭头：无文字/无底色，点击触发切换，展开态无遮罩", () => {
    const onToggle = vi.fn();
    const { container, rerender } = render(
      <NotificationModernExpandButton
        entryId="e4"
        expanded={false}
        onToggle={onToggle}
      />,
    );
    const button = container.querySelector<HTMLButtonElement>(
      "[data-notification-expand]",
    )!;
    expect(button.textContent).toBe("");
    expect(button.className).toContain("bg-transparent");
    expect(button.querySelector("svg")?.getAttribute("class")).toContain(
      "size-6",
    );
    fireEvent.click(button);
    expect(onToggle).toHaveBeenCalledTimes(1);

    rerender(
      <NotificationModernExpandButton
        entryId="e4"
        expanded
        onToggle={onToggle}
      />,
    );
    const expanded = container.querySelector<HTMLButtonElement>(
      "[data-notification-expand]",
    )!;
    expect(expanded.querySelector("[data-notification-expand-veil]")).toBeNull();
    expect(expanded.querySelector("svg")?.getAttribute("class")).toContain(
      "size-6",
    );
  });
});
