import { describe, expect, it, vi } from "vitest";
import { fireEvent, render, screen } from "@testing-library/react";
import { HeroSwitch } from "@/components/ui/hero-switch";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

/**
 * `HeroSwitch` 的 DOM 形状契约。
 *
 * 插件授权面板（`PluginGrantsPanel`）靠这颗开关的**可访问状态**做断言与回滚校验，
 * 这里钉住它的形状：HeroUI v3 的 `Switch` 是一颗视觉隐藏的
 * `input[type=checkbox][role=switch]`，状态看 `checked`（没有 `aria-checked`）。
 * 升级 HeroUI 后这个形状一变，这里的用例先红，授权面板的测试再红。
 */
describe("HeroSwitch", () => {
  it("是一颗 role=switch 的 checkbox：状态看 checked，名称来自 aria-label", () => {
    render(<HeroSwitch isSelected aria-label="network" onChange={() => {}} />);
    const control = screen.getByRole("switch", { name: "network" });
    expect(control.tagName).toBe("INPUT");
    expect((control as HTMLInputElement).type).toBe("checkbox");
    expect((control as HTMLInputElement).checked).toBe(true);
    expect(control.getAttribute("aria-checked")).toBeNull();
  });

  it("轨道与滑块都在（只写裸 <Switch> 时量出来是 0 高度，界面上什么都看不见）", () => {
    const { container } = render(<HeroSwitch isSelected={false} onChange={() => {}} />);
    expect(container.querySelector('[data-slot="switch-control"]')).not.toBeNull();
    expect(container.querySelector('[data-slot="switch-thumb"]')).not.toBeNull();
  });

  it("点它把新状态交给调用方；禁用时带 disabled（浏览器自己不会再派发点击）", () => {
    const onChange = vi.fn();
    const { rerender } = render(<HeroSwitch isSelected={false} onChange={onChange} aria-label="x" />);
    fireEvent.click(screen.getByRole("switch"));
    expect(onChange).toHaveBeenCalledWith(true);

    rerender(<HeroSwitch isSelected={false} isDisabled onChange={onChange} aria-label="x" />);
    const disabled = screen.getByRole("switch") as HTMLInputElement;
    expect(disabled.disabled).toBe(true);
  });
});
