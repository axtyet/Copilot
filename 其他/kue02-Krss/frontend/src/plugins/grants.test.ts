import { describe, expect, it } from "vitest";
import { describePluginPermission, emptyGrants, normalizeGrants, toGrantsInput } from "./grants";

describe("normalizeGrants", () => {
  it("后端扁平形状：declared + granted + sources", () => {
    const grants = normalizeGrants({
      pluginId: "feed-health",
      builtin: false,
      capabilities: ["feeds:read", "network"],
      declared: ["feeds:read", "network"],
      granted: ["feeds:read"],
      hostsDeclared: ["example.com"],
      hostsGranted: ["example.com"],
      consentRequired: true,
      descriptions: {
        "feeds:read": { zh: "读取订阅列表", en: "Read feed list" },
      },
      sources: { "capability:feeds:read": "user", "host:example.com": "migration" },
    });
    expect(grants.pluginId).toBe("feed-health");
    expect(grants.consentRequired).toBe(true);
    expect(grants.capabilityEntries).toEqual([
      {
        value: "feeds:read",
        granted: true,
        source: "user",
        description: { zh: "读取订阅列表", en: "Read feed list" },
      },
      { value: "network", granted: false, source: null, description: undefined },
    ]);
    expect(grants.hostEntries).toEqual([
      { value: "example.com", granted: true, source: "migration" },
    ]);
  });

  it("brief 里的嵌套形状也认", () => {
    const grants = normalizeGrants({
      pluginId: "feed-health",
      declared: { permissions: ["feeds:read", "network"], hosts: ["example.com"] },
      granted: {
        capabilities: [
          { value: "feeds:read", source: "user", grantedAt: "2026-12-13T10:00:00Z", grantedBy: "dev" },
        ],
        hosts: [{ value: "example.com", source: "migration", grantedAt: "...", grantedBy: "" }],
      },
    });
    expect(grants.capabilityEntries).toEqual([
      { value: "feeds:read", granted: true, source: "user", description: undefined },
      { value: "network", granted: false, source: null, description: undefined },
    ]);
    expect(grants.hostEntries).toEqual([
      { value: "example.com", granted: true, source: "migration" },
    ]);
  });

  it("未知能力词单独成条并标 unknown", () => {
    const grants = normalizeGrants({
      declared: ["feeds:read"],
      granted: [],
      unknownCapabilities: ["mystery:cap"],
    });
    expect(grants.capabilityEntries).toEqual([
      { value: "feeds:read", granted: false, source: null, description: undefined },
      { value: "mystery:cap", granted: false, source: null, unknown: true, description: undefined },
    ]);
  });

  it("Replaces 声明 / 授权 / 冲突关系归一", () => {
    const grants = normalizeGrants({
      pluginId: "reader",
      replacesDeclared: ["core.readability"],
      replacesGranted: ["core.readability"],
      unknownReplaces: ["core.unknown"],
      replacesConflicts: { "core.readability": ["reader", "reader-b"] },
      sources: { "replace:core.readability": "user" },
    });
    expect(grants.replacesDeclared).toEqual(["core.readability"]);
    expect(grants.replacesGranted).toEqual(["core.readability"]);
    expect(grants.unknownReplaces).toEqual(["core.unknown"]);
    expect(grants.replacesConflicts).toEqual({ "core.readability": ["reader", "reader-b"] });
    expect(grants.replaceEntries).toEqual([
      { value: "core.readability", granted: true, source: "user", description: undefined },
      { value: "core.unknown", granted: false, source: null, description: undefined, unknown: true },
    ]);
  });

  it("内置插件 / 空 / 乱形状", () => {
    expect(normalizeGrants({ pluginId: "bili", builtin: true, declared: ["x"] }).builtin).toBe(true);
    expect(normalizeGrants(null)).toEqual(emptyGrants());
    expect(normalizeGrants({ nope: 1 })).toEqual(emptyGrants());
    expect(normalizeGrants("x")).toEqual(emptyGrants());
  });

  it("sources 里不认识的来源当 null（不编造）", () => {
    const grants = normalizeGrants({
      declared: ["a"],
      granted: ["a"],
      sources: { "capability:a": "robot" },
    });
    expect(grants.capabilityEntries[0]?.source).toBeNull();
  });
});

describe("toGrantsInput", () => {
  it("整份替换：只送当前开着的词与域名；unknown 行不送", () => {
    const input = toGrantsInput({
      ...emptyGrants("feed-health"),
      capabilityEntries: [
        { value: "feeds:read", granted: true, source: "user" },
        { value: "network", granted: false, source: null },
        { value: "mystery:cap", granted: false, source: null, unknown: true },
      ],
      hostEntries: [{ value: "example.com", granted: true, source: "migration" }],
      replaceEntries: [
        { value: "core.readability", granted: true, source: "user" },
        { value: "core.unknown", granted: false, source: null, unknown: true },
      ],
    });
    expect(input).toEqual({
      capabilities: ["feeds:read"],
      hosts: ["example.com"],
      replaces: ["core.readability"],
    });
  });

  it("全关 = 三个空数组", () => {
    expect(toGrantsInput(emptyGrants("p"))).toEqual({
      capabilities: [],
      hosts: [],
      replaces: [],
    });
  });
});

describe("describePluginPermission", () => {
  it("无后端描述时回落 i18n：含冒号的权限词不会被 i18next 当命名空间切碎", async () => {
    const { default: i18n } = await import("@/i18n");
    await i18n.changeLanguage("zh");
    for (const word of ["entries:read", "entries:full", "feeds:read", "feeds:write", "filters:read", "ui:custom", "theme.write", "network", "public:http"]) {
      const text = describePluginPermission(word, undefined, "zh", i18n.t);
      expect(text).not.toBe(word);
      expect(text).not.toBe(word.split(":").pop());
      expect(text.trim().length).toBeGreaterThan(1);
    }
    expect(describePluginPermission("entries:read", undefined, "zh", i18n.t)).toBe("读取条目（标题与摘要）");
    expect(describePluginPermission("feeds:write", undefined, "zh", i18n.t)).toBe("修改订阅（合并 / 改地址）");
  });

  it("有宿主描述时按语言取，不回退 i18n", () => {
    const t = ((key: string) => key) as unknown as Parameters<typeof describePluginPermission>[3];
    const desc = { zh: "读取订阅列表", en: "Read feed list" };
    expect(describePluginPermission("feeds:read", desc, "zh", t)).toBe("读取订阅列表");
    expect(describePluginPermission("feeds:read", desc, "en", t)).toBe("Read feed list");
  });
});
