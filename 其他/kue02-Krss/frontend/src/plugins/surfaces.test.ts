import { existsSync, readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { SURFACES } from "./surfaces";

/**
 * 跨语言同源：SDK `sdk/plugin/contribution.go` 的 `Surface` 常量与 `Surfaces` 名单
 * 必须与前端 `surfaces.ts` 的 `SURFACES` 取值、顺序一致。新增挂点漏改任一侧都在这里红。
 */

function readSdkSource(): string {
  const here = dirname(fileURLToPath(import.meta.url));
  const sdkPath = resolve(here, "..", "..", "..", "sdk", "plugin", "contribution.go");
  if (!existsSync(sdkPath)) throw new Error(`SDK contribution.go 不存在: ${sdkPath}`);
  return readFileSync(sdkPath, "utf-8");
}

function sdkSurfaces(): string[] {
  const source = readSdkSource();
  const constants = new Map<string, string>();
  for (const match of source.matchAll(
    /\b(Surface\w+)\s+Surface\s*=\s*"([^"]+)"/g,
  )) {
    constants.set(match[1] as string, match[2] as string);
  }
  const listBlock = source.match(/var\s+Surfaces\s*=\s*\[\]Surface\{([\s\S]*?)\n\}/);
  if (!listBlock) throw new Error("SDK Surfaces 名单不存在");
  const identifiers = [...(listBlock[1] ?? "").matchAll(/\b(Surface\w+)\b/g)].map(
    (m) => m[1] as string,
  );
  return identifiers.map((identifier) => {
    const value = constants.get(identifier);
    if (!value) throw new Error(`SDK 常量 ${identifier} 有取值`);
    return value;
  });
}

describe("surfaces 跨语言同源", () => {
  it("SDK Surfaces 与前端 SURFACES 取值、顺序一致", () => {
    expect([...SURFACES]).toEqual(sdkSurfaces());
  });

  it("前端 surface 列表无重复", () => {
    expect(new Set(SURFACES).size).toBe(SURFACES.length);
  });

  it("本批新增的三个挂点已登记", () => {
    expect(SURFACES).toContain("add-feed.source");
    expect(SURFACES).toContain("reader.sidebar");
    expect(SURFACES).toContain("entry.detail.sidebar");
  });
});
