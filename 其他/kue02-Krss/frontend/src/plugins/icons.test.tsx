import { describe, expect, it } from "vitest";
import { render } from "@testing-library/react";
import { PluginIcon } from "./icons";

/**
 * 白名单图标：P3 新增 `video` / `article`（插件视图会用这两个声明图标）。
 * 关键约束不变：只认白名单里的名字，未知名返回 null（该贡献项就没有图标），不崩。
 */
describe("PluginIcon 白名单（P3 新增 video / article）", () => {
  it("video / article / miniflux 都能解析出 svg", () => {
    for (const name of ["video", "article", "miniflux"]) {
      const { container, unmount } = render(<PluginIcon name={name} />);
      expect(container.querySelector("svg")).not.toBeNull();
      unmount();
    }
  });

  it("未知图标名返回 null，不抛错", () => {
    const { container } = render(<PluginIcon name="does-not-exist" />);
    expect(container.querySelector("svg")).toBeNull();
    expect(container.textContent).toBe("");
  });

  it("空名返回 null", () => {
    const { container } = render(<PluginIcon />);
    expect(container.firstElementChild).toBeNull();
  });
});
