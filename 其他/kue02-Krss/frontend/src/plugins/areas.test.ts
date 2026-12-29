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
  resolveDeep,
  resolveText,
  stateRows,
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
