import { describe, expect, it, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import type { FavoriteStats } from "@/types/favorites";
import { FavoriteStatsRow } from "./FavoriteStatsRow";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) =>
      params ? `${key}:${JSON.stringify(params)}` : key,
  }),
}));

const stats: FavoriteStats = {
  language: "TypeScript",
  languageColor: "#3572A5",
  hasStars: true,
  stars: 1234,
  license: "MIT",
  updatedAt: new Date(Date.now() - 3 * 24 * 60 * 60 * 1000).toISOString(),
  latestRelease: "v1.4.9",
  latestReleaseUrl: "https://github.com/kue02/krss/releases/tag/v1.4.9",
  platforms: ["macos", "windows", "linux", "docker"],
};

describe("FavoriteStatsRow · 紧凑属性行", () => {
  it("渲染语言、星标、协议、更新时间与最新版本链接，缺省字段不占位", () => {
    render(<FavoriteStatsRow stats={stats} />);
    expect(screen.getByText("TypeScript")).toBeTruthy();
    expect(screen.getByText(/1\.2k|1234/)).toBeTruthy();
    expect(screen.getByText("MIT")).toBeTruthy();
    expect(screen.getByText("macOS")).toBeTruthy();
    expect(screen.getByText("Windows")).toBeTruthy();
    expect(screen.getByText("Linux")).toBeTruthy();
    expect(screen.getByText("Docker")).toBeTruthy();
    expect(screen.getByText(/favorites.stats_updated/)).toBeTruthy();
    const link = screen.getByRole("link", { name: "v1.4.9" });
    expect(link.getAttribute("href")).toBe(
      "https://github.com/kue02/krss/releases/tag/v1.4.9",
    );
  });

  it("协议与平台标签都有图标且同在最下面一排，其他元数据在上面一排", () => {
    const { container } = render(<FavoriteStatsRow stats={stats} />);
    const language = screen.getByText("TypeScript").closest("span.inline-flex")!;
    const license = container.querySelector('[data-license="MIT"]')!;
    const platforms = Array.from(container.querySelectorAll("[data-platform]"));
    expect(license.querySelector("svg")).toBeTruthy();
    expect(platforms.length).toBeGreaterThan(0);
    for (const platform of platforms) {
      expect(platform.querySelector("svg")).toBeTruthy();
    }
    const bottomRow = license.parentElement!;
    expect(platforms.every((el) => el.parentElement === bottomRow)).toBe(true);
    expect(language.parentElement).not.toBe(bottomRow);
    expect(language.parentElement?.contains(license)).toBe(false);
  });

  it("stats 为空或全空时不渲染", () => {
    const { container: empty } = render(<FavoriteStatsRow stats={undefined} />);
    expect(empty.firstChild).toBeNull();
    const { container: allEmpty } = render(
      <FavoriteStatsRow stats={{}} />,
    );
    expect(allEmpty.firstChild).toBeNull();
  });

  it("只有语言时只渲染语言，其余不出现", () => {
    render(<FavoriteStatsRow stats={{ language: "Go" }} />);
    expect(screen.getByText("Go")).toBeTruthy();
    expect(screen.queryByText("MIT")).toBeNull();
    expect(screen.queryByRole("link")).toBeNull();
  });

  it("最新版本没有外链时退化为纯文本，不生成链接", () => {
    render(<FavoriteStatsRow stats={{ latestRelease: "v0.2.0" }} />);
    expect(screen.getByText("v0.2.0")).toBeTruthy();
    expect(screen.queryByRole("link")).toBeNull();
  });
});

describe("FavoriteStatsRow · 支持平台标签", () => {
  it("按给定顺序渲染平台标签，去重且未知标识原样展示", () => {
    const { container } = render(
      <FavoriteStatsRow
        stats={{ platforms: ["macos", "macos", "android", "web", "custom-os"] }}
      />,
    );
    const labels = Array.from(container.querySelectorAll("[data-platform]")).map(
      (node) => node.textContent,
    );
    expect(labels).toEqual(["macOS", "Android", "Web", "custom-os"]);
    expect(container.querySelectorAll("[data-platform]")).toHaveLength(4);
  });

  it("platforms 为空/缺省时不占位，仅渲染其他属性", () => {
    const { container, rerender } = render(
      <FavoriteStatsRow stats={{ language: "Go", platforms: [] }} />,
    );
    expect(container.querySelectorAll("[data-platform]")).toHaveLength(0);
    rerender(<FavoriteStatsRow stats={{ platforms: ["cli"] }} />);
    expect(screen.getByText("CLI")).toBeTruthy();
  });
});
