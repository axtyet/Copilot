import { existsSync, readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { REFRESH_QUERY_KEYS } from "./useInvokePluginAction";

/**
 * 跨语言同源：SDK `sdk/plugin/refresh.go` 的 `RefreshTargets` 名单必须与前端
 * `REFRESH_QUERY_KEYS` 的键集合完全一致。新增刷新目标漏改任一侧，这里会红。
 *
 * 解析方式：读取 Go 源码里 `var RefreshTargets = []string{ ... }` 块，按字符串字面量
 * 收集（不做 Go 语义求值）；正则失败时直接抛清晰错误，不做脆弱的字符串切分。
 */

function readSdkRefresh(): string {
  const here = dirname(fileURLToPath(import.meta.url));
  const sdkPath = resolve(here, "..", "..", "..", "sdk", "plugin", "refresh.go");
  if (!existsSync(sdkPath)) throw new Error(`SDK refresh.go 不存在: ${sdkPath}`);
  return readFileSync(sdkPath, "utf-8");
}

function sdkRefreshTargets(): string[] {
  const source = readSdkRefresh();
  const block = source.match(/RefreshTargets\s*=\s*\[[^\]]*\]\w*\s*\{([\s\S]*?)\}/);
  if (!block) throw new Error("SDK RefreshTargets 名单不存在");
  return [...(block[1] ?? "").matchAll(/"([^"]+)"/g)].map((m) => m[1] as string);
}

describe("refresh 名单跨语言同源", () => {
  it("前端 REFRESH_QUERY_KEYS 键集合与 SDK RefreshTargets 完全一致", () => {
    expect([...Object.keys(REFRESH_QUERY_KEYS)].sort()).toEqual(
      [...sdkRefreshTargets()].sort(),
    );
  });

  it("SDK 名单固定为五个语义目标", () => {
    expect([...sdkRefreshTargets()].sort()).toEqual([
      "decorations",
      "entries",
      "feeds",
      "filters",
      "views",
    ]);
  });
});
