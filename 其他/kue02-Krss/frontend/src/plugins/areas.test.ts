import { existsSync, readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import {
  areaEntryKind,
  isSafeHref,
  isSafeImageSrc,
  isUnifiedArea,
  normalizeArea,
  normalizeAreas,
  normalizeDictionaries,
  parseDataPayload,
  parseModalSpec,
  pluginLang,
  QUERY_FILTER_TYPES,
  resolveDeep,
  resolveText,
  SORT_DIRECTIONS,
  stateRows,
  UNIFIED_AREAS,
  type TextContext,
} from "./areas";

/** 验收用的示例插件夹具（形状照 sdk/plugin/area.go） */
const FIXTURE_AREAS = [
  {
    id: "feed-health:health",
    plugin: "feed-health",
    area: "settings.general",
    title: { $t: "title" },
    description: { $t: "description" },
    icon: "activity",
    order: 10,
    visible: true,
    source: "plugin:feed-health",
    selection: "none",
    query: {
      action: "check",
      auto: true,
      debounceMs: 400,
      placeholder: { $t: "search.placeholder" },
      item: { component: "list-item" },
      actions: [
        { id: "probe", label: { $t: "row.probe" }, icon: "refresh", style: "default" },
        { id: "details", label: { $t: "row.details" }, icon: "info", style: "primary" },
      ],
      states: {
        loading: { title: { $t: "state.loading.title" }, rows: 3 },
        empty: {
          title: { $t: "state.empty.title" },
          description: { $t: "state.empty.description" },
          icon: "inbox",
        },
        error: { title: { $t: "state.error.title" } },
      },
    },
    requirePermissions: ["feeds:read"],
  },
];

const FIXTURE_I18N = {
  dictionaries: {
    "feed-health": {
      zh: { title: "订阅源健康检查", description: "逐条探测订阅源" },
      en: { title: "Feed health check", description: "Probe every feed" },
    },
  },
};

const ctxZh: TextContext = {
  dictionaries: normalizeDictionaries(FIXTURE_I18N.dictionaries),
  plugin: "feed-health",
  lang: "zh",
};

describe("area 名单", () => {
  it("只认统一区域（含 feed.edit）", () => {
    expect(isUnifiedArea("settings.general")).toBe(true);
    expect(isUnifiedArea("sidebar")).toBe(true);
    expect(isUnifiedArea("feed.edit")).toBe(true);
    // 旧轨挂点不是 area
    expect(isUnifiedArea("settings.section")).toBe(false);
    expect(isUnifiedArea("view.toolbar")).toBe(false);
  });

  it("界面语言归一成 zh / en", () => {
    expect(pluginLang("zh-CN")).toBe("zh");
    expect(pluginLang("en-US")).toBe("en");
    expect(pluginLang(undefined)).toBe("en");
  });
});

describe("文案解析（插件 i18n）", () => {
  it("字面量原样", () => {
    expect(resolveText("直接写的字", ctxZh)).toBe("直接写的字");
  });

  it("{$t:key} 按当前语言取字典", () => {
    expect(resolveText({ $t: "title" }, ctxZh)).toBe("订阅源健康检查");
    expect(resolveText({ $t: "title" }, { ...ctxZh, lang: "en" })).toBe("Feed health check");
  });

  it("缺键回落 key 本身（不空白、不报错）", () => {
    expect(resolveText({ $t: "no.such.key" }, ctxZh)).toBe("no.such.key");
    expect(resolveText({ $t: "title" }, { ...ctxZh, plugin: "other" })).toBe("title");
    expect(resolveText({ $t: "title" }, { ...ctxZh, dictionaries: {} })).toBe("title");
  });

  it("字典里没这门语言时也回落 key", () => {
    const ctx: TextContext = {
      dictionaries: { "feed-health": { zh: { title: "中文" } } },
      plugin: "feed-health",
      lang: "en",
    };
    expect(resolveText({ $t: "title" }, ctx)).toBe("title");
  });

  it("数字 / 布尔转字符串，其余当空", () => {
    expect(resolveText(3, ctxZh)).toBe("3");
    expect(resolveText(true, ctxZh)).toBe("true");
    expect(resolveText(null, ctxZh)).toBe("");
    expect(resolveText({ other: 1 }, ctxZh)).toBe("");
  });

  it("resolveDeep：任意层级里的 {$t} 都被换成文案", () => {
    const row = {
      title: { $t: "title" },
      tags: [{ $t: "description" }, "字面量"],
      nested: { deep: { $t: "missing" } },
    };
    expect(resolveDeep(row, ctxZh)).toEqual({
      title: "订阅源健康检查",
      tags: ["逐条探测订阅源", "字面量"],
      nested: { deep: "missing" },
    });
  });
});

describe("normalizeAreas", () => {
  it("后端空切片 / null 一律摊成 []", () => {
    expect(normalizeAreas(null)).toEqual([]);
    expect(normalizeAreas(undefined)).toEqual([]);
    expect(normalizeAreas({})).toEqual([]);
  });

  it("按夹具原样读出贡献（数据源 + 三态 + 行内动作 + 权限）", () => {
    const [contribution] = normalizeAreas(FIXTURE_AREAS);
    if (!contribution) throw new Error("夹具被 normalizeAreas 拒了");
    expect(contribution.id).toBe("feed-health:health");
    expect(contribution.area).toBe("settings.general");
    expect(contribution.title).toEqual({ $t: "title" });
    expect(contribution.icon).toBe("activity");
    expect(contribution.order).toBe(10);
    expect(contribution.selection).toBe("none");
    expect(contribution.requirePermissions).toEqual(["feeds:read"]);
    const query = contribution.query!;
    expect(query.action).toBe("check");
    expect(query.auto).toBe(true);
    expect(query.debounceMs).toBe(400);
    expect(query.item.component).toBe("list-item");
    expect(query.actions?.map((action) => action.id)).toEqual(["probe", "details"]);
    expect(query.actions?.[1]?.style).toBe("primary");
    expect(query.states?.loading?.rows).toBe(3);
    expect(query.states?.empty?.icon).toBe("inbox");
    expect(query.states?.error?.title).toEqual({ $t: "state.error.title" });
  });

  it("缺 id / plugin / area、area 不认识、visible:false 一律丢弃", () => {
    expect(normalizeArea({ plugin: "p", area: "sidebar" })).toBeNull();
    expect(normalizeArea({ id: "x", area: "sidebar" })).toBeNull();
    expect(normalizeArea({ id: "x", plugin: "p" })).toBeNull();
    expect(normalizeArea({ id: "x", plugin: "p", area: "view.toolbar" })).toBeNull();
    expect(normalizeArea({ id: "x", plugin: "p", area: "sidebar", visible: false })).toBeNull();
    expect(
      normalizeAreas([
        { id: "x", plugin: "p", area: "sidebar", visible: false },
        { id: "y", plugin: "p", area: "sidebar" },
      ]).map((item) => item.id),
    ).toEqual(["y"]);
  });

  it("数据源残缺（缺 action / 缺 item.component）就整条 query 不要", () => {
    const contribution = normalizeArea({
      id: "x",
      plugin: "p",
      area: "sidebar",
      query: { item: { component: "list-item" } },
    });
    expect(contribution?.query).toBeUndefined();
  });

  it("debounceMs 只收正数并夹到 5s 以内", () => {
    const read = (debounceMs: unknown) =>
      normalizeArea({
        id: "x",
        plugin: "p",
        area: "sidebar",
        query: { action: "a", item: { component: "list-item" }, debounceMs },
      })?.query?.debounceMs;
    expect(read(0)).toBeUndefined();
    expect(read(-5)).toBeUndefined();
    expect(read(120)).toBe(120);
    expect(read(99999)).toBe(5000);
  });

  it("行内动作缺 id / label 丢弃；style 不在白名单则缺省", () => {
    const query = normalizeArea({
      id: "x",
      plugin: "p",
      area: "sidebar",
      query: {
        action: "a",
        item: { component: "list-item" },
        actions: [
          { label: "没 id" },
          { id: "no-label" },
          { id: "ok", label: "好", style: "rainbow", confirm: { $t: "c" } },
        ],
      },
    })?.query;
    expect(query?.actions).toHaveLength(1);
    expect(query?.actions?.[0]?.style).toBeUndefined();
    expect(query?.actions?.[0]?.confirm).toEqual({ $t: "c" });
  });
});

describe("areaEntryKind / stateRows", () => {
  it("入口优先级：数据源 > 模态框 > 动作；三样都没有 = 不渲染", () => {
    const base = { id: "x", plugin: "p", area: "sidebar" as const };
    expect(areaEntryKind({ ...base, title: "" })).toBeNull();
    expect(areaEntryKind({ ...base, title: "", action: "a" })).toBe("action");
    expect(
      areaEntryKind({
        ...base,
        title: "",
        action: "a",
        modal: { title: "", body: [{ type: "text" }] },
      }),
    ).toBe("modal");
    expect(
      areaEntryKind({
        ...base,
        title: "",
        action: "a",
        modal: { title: "", body: [{ type: "text" }] },
        query: { action: "q", item: { component: "list-item" } },
      }),
    ).toBe("query");
  });

  it("骨架行数缺省 3，夹在 1–10", () => {
    expect(stateRows(undefined)).toBe(3);
    expect(stateRows({})).toBe(3);
    expect(stateRows({ rows: 0 })).toBe(1);
    expect(stateRows({ rows: 2.4 })).toBe(2);
    expect(stateRows({ rows: 99 })).toBe(10);
  });
});

describe("parseModalSpec / parseDataPayload", () => {
  it("模态框 body 不能空；footer 可选；size 白名单", () => {
    expect(parseModalSpec({ title: "t", body: [] })).toBeNull();
    expect(parseModalSpec(null)).toBeNull();
    const spec = parseModalSpec({
      title: { $t: "title" },
      description: "说明",
      icon: "info",
      size: "xl",
      body: [{ type: "text", props: { content: "正文" }, children: [{ type: "chip" }] }],
      footer: [{ type: "button" }],
    });
    expect(spec?.title).toEqual({ $t: "title" });
    expect(spec?.size).toBeUndefined();
    expect(spec?.body[0]?.children?.[0]?.type).toBe("chip");
    expect(spec?.footer).toHaveLength(1);
  });

  it("数据源结果：行要有 key；total 缺省 = 行数", () => {
    expect(parseDataPayload({ items: "nope" })).toBeNull();
    const payload = parseDataPayload({
      items: [{ key: "a", props: { title: "A" } }, { props: {} }, { key: "b" }],
      total: 7,
    });
    expect(payload?.items.map((item) => item.key)).toEqual(["a", "b"]);
    expect(payload?.total).toBe(7);
    expect(parseDataPayload({ items: [] })?.total).toBe(0);
  });

  it("游标分页：nextCursor / hasMore 原样读出", () => {
    const payload = parseDataPayload({
      items: [{ key: "a" }],
      total: 9,
      nextCursor: "eyJpIjo3fQ",
      hasMore: true,
    });
    expect(payload?.nextCursor).toBe("eyJpIjo3fQ");
    expect(payload?.hasMore).toBe(true);
    const plain = parseDataPayload({ items: [{ key: "a" }] });
    expect(plain?.nextCursor).toBeUndefined();
    expect(plain?.hasMore).toBeUndefined();
  });
});

describe("查询筛选 / 排序 / 详情声明", () => {
  const normalizeQuery = (query: unknown) =>
    normalizeArea({
      id: "x",
      plugin: "p",
      area: "sidebar",
      query,
    })?.query;

  it("filters / sortOptions / pageSize / detail 原样解析，未知取值只清自己", () => {
    const query = normalizeQuery({
      action: "q",
      item: { component: "list-item" },
      filters: [
        {
          key: "status",
          label: "状态",
          type: "select",
          default: "active",
          options: [
            { value: "active", label: "进行中" },
            { value: "done" },
          ],
        },
        { key: "free-text", type: "slider" },
      ],
      sortOptions: [
        { key: "updated", label: "最新", direction: "desc", default: true },
        { key: "views", direction: "sideways" },
      ],
      pageSize: 60,
      detail: { action: "detail", label: "详情" },
    });
    expect(query?.filters).toHaveLength(2);
    expect(query?.filters?.[0]).toMatchObject({
      key: "status",
      type: "select",
      default: "active",
    });
    expect(query?.filters?.[0]?.options).toEqual([
      { value: "active", label: "进行中" },
      { value: "done" },
    ]);
    expect(query?.filters?.[1]?.type).toBeUndefined();
    expect(query?.sortOptions?.[0]).toMatchObject({ key: "updated", direction: "desc", default: true });
    expect(query?.sortOptions?.[1]?.direction).toBeUndefined();
    expect(query?.pageSize).toBe(60);
    expect(query?.detail).toEqual({ action: "detail", label: "详情" });
  });

  it("filter 缺 key / option 缺 value / sort 缺 key 丢弃该项", () => {
    const query = normalizeQuery({
      action: "q",
      item: { component: "list-item" },
      filters: [
        { label: "没 key" },
        { key: "k", options: [{ label: "没 value" }, { value: "ok", label: "好" }] },
      ],
      sortOptions: [{ label: "没 key" }, { key: "views" }],
    });
    expect(query?.filters).toEqual([
      { key: "k", default: "ok", options: [{ value: "ok", label: "好" }] },
    ]);
    expect(query?.sortOptions).toEqual([{ key: "views" }]);
  });

  it("pageSize 越界夹到 100；detail 缺 action 丢弃", () => {
    const query = normalizeQuery({
      action: "q",
      item: { component: "list-item" },
      pageSize: 200,
      detail: { label: "没 action" },
    });
    expect(query?.pageSize).toBe(100);
    expect(query?.detail).toBeUndefined();
  });
});

describe("isSafeImageSrc", () => {
  it("只放行宿主相对路径与内嵌 data:image", () => {
    expect(isSafeImageSrc("/api/plugins/feed-health/icon.png")).toBe(true);
    expect(isSafeImageSrc("data:image/png;base64,iVBORw0KGgo=")).toBe(true);
    expect(isSafeImageSrc("//evil.com/x.png")).toBe(false);
    expect(isSafeImageSrc("https://evil.com/x.png")).toBe(false);
    expect(isSafeImageSrc("javascript:alert(1)")).toBe(false);
    expect(isSafeImageSrc("/api/plugins/..\\..\\etc")).toBe(false);
    expect(isSafeImageSrc("")).toBe(false);
  });
});

describe("isSafeHref", () => {
  it("只放行 http(s) 与宿主相对路径", () => {
    expect(isSafeHref("https://example.com/verify?token=1")).toBe(true);
    expect(isSafeHref("http://example.com/verify")).toBe(true);
    expect(isSafeHref("HTTPS://example.com/verify")).toBe(true);
    expect(isSafeHref("/settings/plugins")).toBe(true);
    expect(isSafeHref("/api/plugins/feed-health/page")).toBe(true);
  });

  it("拒脚本协议、data、协议相对、反斜杠与混淆写法", () => {
    expect(isSafeHref("javascript:alert(1)")).toBe(false);
    expect(isSafeHref("JaVaScRiPt:alert(1)")).toBe(false);
    expect(isSafeHref("vbscript:msgbox(1)")).toBe(false);
    expect(isSafeHref("data:text/html,<script>alert(1)</script>")).toBe(false);
    expect(isSafeHref("//evil.com/steal")).toBe(false);
    expect(isSafeHref("/\\evil.com")).toBe(false);
    expect(isSafeHref("https://example.com\\@evil.com")).toBe(false);
    // 浏览器会先剥掉控制字符与空白：`java\tscript:` 实际等于 `javascript:`
    expect(isSafeHref("java\tscript:alert(1)")).toBe(false);
    expect(isSafeHref("java\nscript:alert(1)")).toBe(false);
    expect(isSafeHref(" javascript:alert(1)")).toBe(false);
    expect(isSafeHref("foo/bar")).toBe(false);
    expect(isSafeHref("")).toBe(false);
    expect(isSafeHref(undefined)).toBe(false);
    expect(isSafeHref(null)).toBe(false);
    expect(isSafeHref(42)).toBe(false);
  });
});

/**
 * 跨语言同源：SDK `sdk/plugin/area.go` 的 `Areas` 全集与 `unifiedAreas` 名单必须与前端
 * `UNIFIED_AREAS` 一致。新增 area 漏改前端会在这里红；旧轨挂点（views / settings.section）
 * 必须明确不被统一形状渲染。
 *
 * 解析方式：读 Go 源码，先收 `AreaX Area = "value"` 常量表，再按括号块取出 `Areas` 列表与
 * `unifiedAreas` 表里的常量名，映射回字符串值；块匹配失败直接抛清晰错误，不做脆弱切分。
 */
function readSdkAreaSource(): string {
  const here = dirname(fileURLToPath(import.meta.url));
  const sdkPath = resolve(here, "..", "..", "..", "sdk", "plugin", "area.go");
  if (!existsSync(sdkPath)) throw new Error(`SDK area.go 不存在: ${sdkPath}`);
  return readFileSync(sdkPath, "utf-8");
}

function sdkAreaConstants(): Map<string, string> {
  const source = readSdkAreaSource();
  const constants = new Map<string, string>();
  for (const match of source.matchAll(/\b(Area\w+)\s+Area\s*=\s*"([^"]+)"/g)) {
    constants.set(match[1] as string, match[2] as string);
  }
  return constants;
}

function sdkIdentifiers(block: string, constants: Map<string, string>): string[] {
  return [...block.matchAll(/\b(Area\w+)\b/g)].map((match) => {
    const identifier = match[1] as string;
    const value = constants.get(identifier);
    if (!value) throw new Error(`SDK 常量 ${identifier} 没有取值`);
    return value;
  });
}

function sdkAreas(): { all: string[]; unified: string[] } {
  const source = readSdkAreaSource();
  const constants = sdkAreaConstants();
  const allBlock = source.match(/var\s+Areas\s*=\s*\[\]Area\{([\s\S]*?)\n\}/);
  if (!allBlock) throw new Error("SDK Areas 名单不存在");
  const unifiedBlock = source.match(/unifiedAreas\s*=\s*map\[Area\]bool\{([\s\S]*?)\}/);
  if (!unifiedBlock) throw new Error("SDK unifiedAreas 表不存在");
  return {
    all: sdkIdentifiers(allBlock[1] ?? "", constants),
    unified: sdkIdentifiers(unifiedBlock[1] ?? "", constants),
  };
}

describe("areas 跨语言同源", () => {
  it("前端 UNIFIED_AREAS 与 SDK unifiedAreas 完全一致（取值、集合相等）", () => {
    const { unified } = sdkAreas();
    expect([...UNIFIED_AREAS].sort()).toEqual([...unified].sort());
  });

  it("SDK Areas 全集覆盖 unified 名单，且非 unified 项不被当作统一渲染", () => {
    const { all, unified } = sdkAreas();
    const allSet = new Set(all);
    const unifiedSet = new Set(unified);
    expect(unified.every((area) => allSet.has(area))).toBe(true);
    for (const area of all) {
      expect(isUnifiedArea(area)).toBe(unifiedSet.has(area));
    }
  });

  it("旧轨挂点 views / settings.section 属于 Areas 但不被统一形状渲染", () => {
    const { all } = sdkAreas();
    expect(all).toContain("views");
    expect(all).toContain("settings.section");
    expect(isUnifiedArea("views")).toBe(false);
    expect(isUnifiedArea("settings.section")).toBe(false);
  });
});

/**
 * 查询枚举跨语言同源：筛选控件形态 / 排序方向白名单与 SDK `area.go` 的
 * `filterTypes` / `sortDirections` 必须一致；新增枚举漏改前端会在这里红。
 */
function readSdkStringList(name: string): string[] {
  const source = readSdkAreaSource();
  const block = source.match(new RegExp(`${name}\\s*=\\s*\\[\\]string\\{([^}]*)\\}`));
  if (!block) throw new Error(`SDK ${name} 名单不存在`);
  return [...(block[1] ?? "").matchAll(/"([^"]+)"/g)].map((match) => match[1] as string);
}

describe("查询枚举跨语言同源", () => {
  it("筛选控件形态与 SDK filterTypes 一致", () => {
    expect([...QUERY_FILTER_TYPES].sort()).toEqual(readSdkStringList("filterTypes").sort());
  });

  it("排序方向与 SDK sortDirections 一致", () => {
    expect([...SORT_DIRECTIONS].sort()).toEqual(readSdkStringList("sortDirections").sort());
  });
});
