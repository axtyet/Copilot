import { describe, expect, it } from "vitest";
import { fireEvent, render } from "@testing-library/react";
import { PluginIcon, PluginIconProvider } from "./icons";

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

describe("PluginIcon 包内资产路径", () => {
  it("合法资产路径渲染 img，src 指向宿主资产地址", () => {
    const { container } = render(
      <PluginIcon name="icons/bilibili.svg" pluginId="bili" />,
    );
    const img = container.querySelector("img");
    expect(img).not.toBeNull();
    expect(img?.getAttribute("src")).toBe(
      "/api/plugin-icons/bili/assets/icons/bilibili.svg",
    );
    expect(img?.getAttribute("aria-hidden")).toBe("true");
    expect(img?.getAttribute("draggable")).toBe("false");
  });

  it("pluginId 缺省时资产路径降级为空（不渲染破损图）", () => {
    const { container } = render(<PluginIcon name="icons/bilibili.svg" />);
    expect(container.querySelector("img")).toBeNull();
    expect(container.firstElementChild).toBeNull();
  });

  it("PluginIconProvider 沿上下文下发 pluginId", () => {
    const { container } = render(
      <PluginIconProvider pluginId="ctx-plugin">
        <PluginIcon name="assets/logo.png" />
      </PluginIconProvider>,
    );
    expect(container.querySelector("img")?.getAttribute("src")).toBe(
      "/api/plugin-icons/ctx-plugin/assets/assets/logo.png",
    );
  });

  it("图片加载失败（onError）后整图隐藏，回退为空", () => {
    const { container } = render(
      <PluginIcon name="icons/bilibili.svg" pluginId="bili" />,
    );
    const img = container.querySelector("img");
    expect(img).not.toBeNull();
    fireEvent.error(img as HTMLImageElement);
    expect(container.querySelector("img")).toBeNull();
    expect(container.firstElementChild).toBeNull();
  });

  it("非法资产路径（外链 / 穿越）不渲染 img，不崩", () => {
    for (const bad of ["https://example.com/x.svg", "../x.svg", "x.txt"]) {
      const { container, unmount } = render(
        <PluginIcon name={bad} pluginId="p" />,
      );
      expect(container.querySelector("img")).toBeNull();
      unmount();
    }
  });
});
