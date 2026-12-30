import { describe, expect, it } from "vitest";
import type { MarketBundleMember, MarketPlugin } from "@/plugins/api";
import type { PluginMeta } from "@/plugins/types";
import {
  bundleMemberID,
  bundleMemberSource,
  bundleProgress,
  compareVersions,
  isVersionAtLeast,
  parseBundleMemberURL,
  resolveBundleMembers,
} from "./bundle";

const REGISTRY_OFFICIAL =
  "https://raw.githubusercontent.com/kue02/krss-plugins/main/registry.json";
const REGISTRY_COMMUNITY = "https://example.com/krss-plugins/registry.json";

function pluginMeta(id: string, version = "0.1.0"): PluginMeta {
  return {
    id,
    name: id,
    description: "",
    version,
    builtin: false,
    transport: "http",
    enabled: false,
    actions: [],
    sections: [],
  };
}

function marketPlugin(
  id: string,
  overrides: Partial<MarketPlugin> = {},
  source = REGISTRY_OFFICIAL,
): MarketPlugin {
  return {
    id,
    kind: "plugin",
    name: id,
    description: "",
    version: "1.0.0",
    source,
    platforms: {
      "darwin-arm64": { url: "https://x", sha256: "a", size: 1 },
    },
    installed: false,
    updateAvailable: false,
    ...overrides,
  };
}

function member(
  id: string,
  overrides: Partial<MarketBundleMember> = {},
  source = REGISTRY_OFFICIAL,
): MarketBundleMember {
  return { url: `${source}#${id}`, ...overrides };
}

function bundle(members: MarketBundleMember[]): MarketPlugin {
  return {
    id: "bundle",
    kind: "bundle",
    name: "Pack",
    description: "",
    version: "",
    platforms: {},
    installed: false,
    updateAvailable: false,
    plugins: members,
  };
}

describe("parseBundleMemberURL", () => {
  it("解出 base registry 与片段插件 id，百分号编码片段解码", () => {
    expect(
      parseBundleMemberURL(`${REGISTRY_OFFICIAL}#bark`),
    ).toEqual({ registry: REGISTRY_OFFICIAL, id: "bark" });
    expect(
      parseBundleMemberURL("https://example.com/r.json#foo%2Fbar"),
    ).toEqual({ registry: "https://example.com/r.json", id: "foo/bar" });
  });

  it("非法链接 / 空片段返回 null", () => {
    expect(parseBundleMemberURL("not-a-url")).toBeNull();
    expect(parseBundleMemberURL("https://example.com/r.json#")).toBeNull();
    expect(parseBundleMemberURL("")).toBeNull();
  });

  it("bundleMemberID / bundleMemberSource 兜底 plugin 字段", () => {
    const m = member("bark", { plugin: marketPlugin("bark") });
    expect(bundleMemberID(m)).toBe("bark");
    expect(bundleMemberSource(m)).toBe(REGISTRY_OFFICIAL);

    const broken: MarketBundleMember = {
      url: "https://example.com/r.json",
      plugin: marketPlugin("fallback", {}, REGISTRY_COMMUNITY),
    };
    expect(bundleMemberID(broken)).toBe("fallback");
    expect(bundleMemberSource(broken)).toBe(REGISTRY_COMMUNITY);
  });
});

describe("compareVersions", () => {
  it("按点分段比较，补齐缺失段", () => {
    expect(compareVersions("1.4.9", "1.4.8")).toBe(1);
    expect(compareVersions("1.4", "1.4.0")).toBe(0);
    expect(compareVersions("v0.0.2", "0.0.1")).toBe(1);
    expect(compareVersions("0.9.0", "1.0.0")).toBe(-1);
    expect(compareVersions("1.0.0-beta", "1.0.0")).toBe(-1);
    expect(compareVersions("1.0.0", "1.0.0-beta")).toBe(1);
    expect(compareVersions("1.0.0+build.5", "1.0.0+build.9")).toBe(0);
    expect(compareVersions("1.0.0-alpha", "1.0.0-alpha.1")).toBe(-1);
    expect(compareVersions("1.0.0-alpha.1", "1.0.0-alpha.beta")).toBe(-1);
    expect(compareVersions("1.0.0-beta.2", "1.0.0-beta.11")).toBe(-1);
    expect(compareVersions("v1.0.0-rc.1", "1.0.0-rc.1")).toBe(0);
  });

  it("isVersionAtLeast 缺省 minVersion 不限制，缺版本号不满足", () => {
    expect(isVersionAtLeast("0.0.1", undefined)).toBe(true);
    expect(isVersionAtLeast(undefined, undefined)).toBe(true);
    expect(isVersionAtLeast(undefined, "0.0.1")).toBe(false);
    expect(isVersionAtLeast("0.0.1", "0.0.1")).toBe(true);
    expect(isVersionAtLeast("0.0.1", "0.0.2")).toBe(false);
  });
});

describe("resolveBundleMembers", () => {
  it("区分已装、未找到与可安装，来源随成员链接透传", () => {
    const installed = new Map([["bili", pluginMeta("bili", "1.0.0")]]);
    const resolutions = resolveBundleMembers(
      bundle([
        member("bili", { plugin: marketPlugin("bili") }),
        member("missing"),
        member("youtube", {
          plugin: marketPlugin("youtube", { version: "0.0.1" }),
        }),
      ]),
      installed,
    );
    expect(resolutions[0]).toMatchObject({
      id: "bili",
      source: REGISTRY_OFFICIAL,
      installed: true,
      installedVersion: "1.0.0",
      installable: false,
      needsUpdate: false,
    });
    expect(resolutions[1]).toMatchObject({
      id: "missing",
      plugin: null,
      installed: false,
      unavailable: "missing",
      installable: false,
    });
    expect(resolutions[2]).toMatchObject({
      installed: false,
      installable: true,
    });
  });

  it("来源拉取失败记为 sourceFailed，不影响同包其他成员", () => {
    const resolutions = resolveBundleMembers(
      bundle([
        member("broken", { error: "registry 拉取超时" }),
        member("ok", { plugin: marketPlugin("ok") }),
      ]),
      new Map(),
    );
    expect(resolutions[0]).toMatchObject({
      plugin: null,
      installed: false,
      unavailable: "sourceFailed",
      installable: false,
    });
    expect(resolutions[1]).toMatchObject({
      installable: true,
    });
  });

  it("不兼容 / 无平台包 / 版本不足分别拦截", () => {
    const incompatible = resolveBundleMembers(
      bundle([
        member("incompat", {
          plugin: marketPlugin("incompat", {
            compatibility: { compatible: false, issues: [] },
          }),
        }),
      ]),
      new Map(),
    )[0];
    expect(incompatible).toMatchObject({
      unavailable: "incompatible",
      installable: false,
    });

    const noPlatform = resolveBundleMembers(
      bundle([
        member("noplat", {
          plugin: marketPlugin("noplat", { tier: "community", platforms: {} }),
        }),
      ]),
      new Map(),
    )[0];
    expect(noPlatform).toMatchObject({
      unavailable: "notInstallable",
      installable: false,
    });

    const belowMin = resolveBundleMembers(
      bundle([
        member("youtube", {
          minVersion: "1.0.0",
          plugin: marketPlugin("youtube", { version: "0.0.1" }),
        }),
      ]),
      new Map(),
    )[0];
    expect(belowMin).toMatchObject({
      unavailable: "minVersion",
      installable: false,
    });
  });

  it("跨来源同 id：两条成员解析出各自来源，互不串源", () => {
    const resolutions = resolveBundleMembers(
      bundle([
        member("foo", {
          plugin: marketPlugin("foo", {}, REGISTRY_OFFICIAL),
        }),
        member("foo", {
          plugin: marketPlugin("foo", {}, REGISTRY_COMMUNITY),
        }, REGISTRY_COMMUNITY),
      ]),
      new Map(),
    );
    expect(resolutions).toHaveLength(2);
    expect(resolutions[0]!.source).toBe(REGISTRY_OFFICIAL);
    expect(resolutions[1]!.source).toBe(REGISTRY_COMMUNITY);
    expect(resolutions[0]!.plugin?.source).toBe(REGISTRY_OFFICIAL);
    expect(resolutions[1]!.plugin?.source).toBe(REGISTRY_COMMUNITY);
  });

  it("已装但低于 minVersion：市场有满足要求的更新版可更新，否则不可安装", () => {
    const installed = new Map([["bili", pluginMeta("bili", "0.1.0")]]);
    const updatable = resolveBundleMembers(
      bundle([
        member("bili", {
          minVersion: "0.2.0",
          plugin: marketPlugin("bili", {
            version: "0.2.0",
            installed: true,
            installedVersion: "0.1.0",
            updateAvailable: true,
          }),
        }),
      ]),
      installed,
    )[0];
    expect(updatable).toMatchObject({
      installed: true,
      installedVersion: "0.1.0",
      needsUpdate: true,
      installable: true,
    });

    const stuck = resolveBundleMembers(
      bundle([
        member("bili", {
          minVersion: "0.2.0",
          plugin: marketPlugin("bili", {
            version: "0.1.0",
            installed: true,
            installedVersion: "0.1.0",
          }),
        }),
      ]),
      installed,
    )[0];
    expect(stuck).toMatchObject({
      installed: true,
      needsUpdate: false,
      unavailable: "minVersion",
      installable: false,
    });
  });

  it("已装版本满足 minVersion 时，即使来源最新版不兼容也按已完成处理", () => {
    const resolutions = resolveBundleMembers(
      bundle([
        member("bili", {
          minVersion: "1.0.0",
          plugin: marketPlugin("bili", {
            version: "2.0.0",
            compatibility: { compatible: false, issues: [] },
            installed: true,
            installedVersion: "1.2.0",
          }),
        }),
      ]),
      new Map([["bili", pluginMeta("bili", "1.2.0")]]),
    );
    expect(resolutions[0]).toMatchObject({
      installed: true,
      installedVersion: "1.2.0",
      needsUpdate: false,
      installable: false,
    });
    expect(resolutions[0]?.unavailable).toBeUndefined();
  });

  it("市场状态兜底：本地清单没有但市场标了 installed 也算已装；市场版本更旧不自动降级", () => {
    const resolutions = resolveBundleMembers(
      bundle([
        member("bark", {
          plugin: marketPlugin("bark", {
            installed: true,
            installedVersion: "1.0.0",
          }),
        }),
      ]),
      new Map(),
    );
    expect(resolutions[0]).toMatchObject({
      installed: true,
      installable: false,
    });

    const installedNewer = resolveBundleMembers(
      bundle([
        member("bark", {
          plugin: marketPlugin("bark", {
            version: "0.9.0",
            installed: true,
            installedVersion: "1.0.0",
          }),
        }),
      ]),
      new Map([["bark", pluginMeta("bark", "1.0.0")]]),
    )[0];
    expect(installedNewer).toMatchObject({
      installed: true,
      needsUpdate: false,
      installable: false,
    });
  });

  it("bundleProgress 只把可安装项计入 pending，全部已装才算完成", () => {
    const resolutions = resolveBundleMembers(
      bundle([member("bili", { plugin: marketPlugin("bili") })]),
      new Map(),
    );
    expect(bundleProgress(resolutions)).toMatchObject({
      done: 0,
      total: 1,
      pending: [resolutions[0]],
      allInstalled: false,
    });

    const missing = resolveBundleMembers(bundle([member("missing")]), new Map());
    expect(bundleProgress(missing)).toMatchObject({
      done: 0,
      total: 1,
      pending: [],
      allInstalled: false,
    });

    // 已装但低于 minVersion 且无更新：不可用，不能算作已完成，也不能算「全部已安装」。
    const belowMin = resolveBundleMembers(
      bundle([
        member("bili", {
          minVersion: "0.2.0",
          plugin: marketPlugin("bili", {
            version: "0.1.0",
            installed: true,
            installedVersion: "0.1.0",
          }),
        }),
      ]),
      new Map([["bili", pluginMeta("bili", "0.1.0")]]),
    );
    expect(bundleProgress(belowMin)).toMatchObject({
      done: 0,
      total: 1,
      pending: [],
      allInstalled: false,
    });
  });
});
