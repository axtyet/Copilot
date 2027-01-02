import { existsSync, readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import {
  PLUGIN_ICON_ASSET_EXTENSIONS,
  pluginAssetIconUrl,
  resolvePluginIcon,
  type PluginIconResolved,
} from "./plugin-icon-resolve";

/**
 * 纯函数解析规则测试：内置名 / 包内资产路径 / 各类降级，另含与 SDK
 * `sdk/plugin/icon.go` `IconAssetExtensions` 的跨语言同源断言。
 */

function kind(raw?: string, pluginId?: string): PluginIconResolved["kind"] {
  return resolvePluginIcon(raw, pluginId).kind;
}

describe("resolvePluginIcon 内置名", () => {
  it("命中白名单返回 builtin", () => {
    expect(resolvePluginIcon("info", "feed-health")).toEqual({
      kind: "builtin",
      name: "info",
    });
  });

  it("空串 / 空白 / undefined 都返回 none", () => {
    expect(kind("")).toBe("none");
    expect(kind("   ")).toBe("none");
    expect(kind(undefined, "p")).toBe("none");
  });

  it("未知名（不在白名单、又不是合法资产路径）返回 none", () => {
    expect(kind("does-not-exist", "p")).toBe("none");
  });
});

describe("resolvePluginIcon 包内资产路径", () => {
  it("合法相对路径拼成宿主资产地址", () => {
    expect(resolvePluginIcon("icons/bilibili.svg", "bili")).toEqual({
      kind: "asset",
      url: "/api/plugin-icons/bili/assets/icons/bilibili.svg",
    });
  });

  it("pluginId 与路径段特殊字符逐段 encodeURIComponent", () => {
    expect(pluginAssetIconUrl("my plugin", "assets/封面.png")).toBe(
      "/api/plugin-icons/my%20plugin/assets/assets/%E5%B0%81%E9%9D%A2.png",
    );
    expect(kind("assets/cover-2.png", "my plugin")).toBe("asset");
  });

  it("缺 pluginId 时资产路径降级为 none（不崩）", () => {
    expect(kind("icons/x.svg")).toBe("none");
    expect(kind("icons/x.svg", "")).toBe("none");
  });

  it("外链 URL / 绝对路径 / 反斜杠一律拒绝", () => {
    for (const bad of [
      "https://example.com/x.svg",
      "http://example.com/x.png",
      "/absolute/x.svg",
      "\\win\\x.svg",
      "icons\\x.svg",
    ]) {
      expect(kind(bad, "p")).toBe("none");
    }
  });

  it("目录穿越（.. 段）拒绝", () => {
    for (const bad of ["../x.svg", "a/../x.svg", "a/../../x.svg"]) {
      expect(kind(bad, "p")).toBe("none");
    }
  });

  it("非图片扩展名 / 空白与控制字符拒绝", () => {
    expect(kind("x.txt", "p")).toBe("none");
    expect(kind("x.html", "p")).toBe("none");
    expect(kind("icons/a b.svg", "p")).toBe("none");
    expect(kind("icons/a\nb.svg", "p")).toBe("none");
  });

  it("扩展名大小写不敏感", () => {
    expect(kind("assets/logo.PNG", "p")).toBe("asset");
  });
});

/** 断言：前端扩展名集合与 SDK IconAssetExtensions 完全一致。 */
describe("图标扩展名跨语言同源", () => {
  it("前端扩展名集合与 SDK IconAssetExtensions 完全一致", () => {
    const here = dirname(fileURLToPath(import.meta.url));
    const sdkPath = resolve(here, "..", "..", "..", "sdk", "plugin", "icon.go");
    if (!existsSync(sdkPath)) throw new Error(`SDK icon.go 不存在: ${sdkPath}`);
    const source = readFileSync(sdkPath, "utf-8");
    const block = source.match(/IconAssetExtensions\s*=\s*\[[^\]]*\]\w*\s*\{([\s\S]*?)\}/);
    if (!block) throw new Error("SDK IconAssetExtensions 名单不存在");
    const sdkExtensions = [...(block[1] ?? "").matchAll(/"([^"]+)"/g)].map(
      (m) => m[1] as string,
    );
    expect([...PLUGIN_ICON_ASSET_EXTENSIONS].sort()).toEqual([...sdkExtensions].sort());
  });
});
