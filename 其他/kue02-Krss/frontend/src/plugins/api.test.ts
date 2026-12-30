import { describe, it, expect } from "vitest";
import { normalize } from "./api";
import type { PluginMeta } from "./types";

const base = {
  id: "miniflux",
  name: "Miniflux",
  description: "",
  version: "1.0.0",
  builtin: false,
  transport: "http" as const,
  enabled: true,
  actions: [],
  sections: [],
};

describe("plugins/api normalize", () => {
  it("原样透传 sync 能力声明（字段不改名、不丢内容）", () => {
    const sync = {
      feedOperations: ["create", "update", "delete"],
      allowNestedFolders: false,
      feedFields: [
        { id: "category", label: "分类", type: "select" as const },
      ],
    };
    const normalized = normalize({ ...base, sync } as PluginMeta);
    expect(normalized.sync).toEqual(sync);
  });

  it("旧后端 / 旧插件缺省 sync 时保留 undefined，不补空对象", () => {
    const normalized = normalize({ ...base } as PluginMeta);
    expect(normalized.sync).toBeUndefined();
  });

  it("actions / sections 缺省兜底为空数组", () => {
    const normalized = normalize({
      ...base,
      actions: null,
      sections: null,
    } as unknown as PluginMeta);
    expect(normalized.actions).toEqual([]);
    expect(normalized.sections).toEqual([]);
  });

  it("permissions 每项裁剪空白并去重，与后端 DeclaresPermission 口径一致", () => {
    const normalized = normalize({
      ...base,
      permissions: [" credentials ", "credentials", " network ", "", "   "],
    } as PluginMeta);
    expect(normalized.permissions).toEqual(["credentials", "network"]);
  });

  it("permissions 缺省时保持 undefined，不补空数组", () => {
    const normalized = normalize({ ...base } as PluginMeta);
    expect(normalized.permissions).toBeUndefined();
  });
});
