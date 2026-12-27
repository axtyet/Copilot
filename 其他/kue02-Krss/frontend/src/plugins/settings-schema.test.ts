import { describe, it, expect } from "vitest";
import {
  normalizeFieldType,
  normalizeField,
  sectionToGroup,
  credentialSitesToGroups,
  normalizeSettings,
  schemaActionsToContributions,
} from "./settings-schema";
import type { PluginField, PluginSection, SettingsSchema } from "./types";

/** 契约 v2 §3.3/§3.4 的归一函数：这是 P1 设置表单 / 动作归一的输入，规则必须可复现。 */

describe("normalizeFieldType（§3.3 旧类型映射）", () => {
  it("secret → password、bool → switch、text/select 同名保留", () => {
    expect(normalizeFieldType("secret")).toBe("password");
    expect(normalizeFieldType("bool")).toBe("switch");
    expect(normalizeFieldType("text")).toBe("text");
    expect(normalizeFieldType("select")).toBe("select");
  });

  it("新枚举原样透传（password / credential 等）", () => {
    expect(normalizeFieldType("password")).toBe("password");
    expect(normalizeFieldType("credential")).toBe("credential");
    expect(normalizeFieldType("switch")).toBe("switch");
  });

  it("未知 / 空值回退 text（不炸）", () => {
    expect(normalizeFieldType("whatever")).toBe("text");
    expect(normalizeFieldType(undefined)).toBe("text");
    expect(normalizeFieldType("")).toBe("text");
  });
});

describe("normalizeField（字段归一）", () => {
  it("映射 type 并保留通用属性与 options", () => {
    const legacy: PluginField = {
      key: "token",
      label: "Token",
      type: "secret",
      required: true,
      placeholder: "粘贴 token",
      help: "说明",
      options: [{ value: "a", label: "A" }],
    };
    const got = normalizeField(legacy);
    expect(got.type).toBe("password");
    expect(got.key).toBe("token");
    expect(got.label).toBe("Token");
    expect(got.required).toBe(true);
    expect(got.placeholder).toBe("粘贴 token");
    expect(got.help).toBe("说明");
    expect(got.options).toEqual([{ value: "a", label: "A" }]);
    // 旧字段没有 secret/multiline，不应被臆造
    expect(got.secret).toBeUndefined();
    expect(got.multiline).toBeUndefined();
  });

  it("SettingsField 的富属性（secret/multiline/rows/min/max/step/site/field/visibleWhen）带过去", () => {
    const got = normalizeField({
      type: "credential",
      key: "cookie",
      site: "bilibili",
      field: "cookie",
      secret: true,
      multiline: true,
      rows: 4,
      min: 1,
      max: 10,
      step: 2,
      visibleWhen: { key: "mode", eq: "on" },
    });
    expect(got).toMatchObject({
      type: "credential",
      site: "bilibili",
      field: "cookie",
      secret: true,
      multiline: true,
      rows: 4,
      min: 1,
      max: 10,
      step: 2,
      visibleWhen: { key: "mode", eq: "on" },
    });
  });
});

describe("sectionToGroup（§3.3 旧设置段 → 分组）", () => {
  it("旧结构无 description 默认空串、layout 默认 stack、fields 归一", () => {
    const section: PluginSection = {
      id: "basic",
      title: "基础",
      fields: [{ key: "on", label: "启用", type: "bool" }],
    };
    const group = sectionToGroup(section);
    expect(group.id).toBe("basic");
    expect(group.title).toBe("基础");
    expect(group.description).toBe("");
    expect(group.layout).toBe("stack");
    expect(group.fields).toHaveLength(1);
    expect(group.fields?.[0]?.type).toBe("switch");
  });

  it("有 description 时保留", () => {
    expect(sectionToGroup({ id: "s", title: "t", description: "说明", fields: [] }).description).toBe(
      "说明",
    );
  });
});

describe("credentialSitesToGroups（§3.3 站点 → 凭证组）", () => {
  it("每 site 一组，生成 credential 字段（site + cookie + secret + multiline）", () => {
    const groups = credentialSitesToGroups(["bilibili", "youtube"]);
    expect(groups).toHaveLength(2);
    expect(groups[0]?.id).toBe("credential.bilibili");
    const field = groups[0]?.fields?.[0];
    expect(field?.type).toBe("credential");
    expect(field?.key).toBe("cookie");
    expect(field?.site).toBe("bilibili");
    expect(field?.field).toBe("cookie");
    expect(field?.secret).toBe(true);
    expect(field?.multiline).toBe(true);
  });

  it("去空白、空串跳过、重复 site 去重", () => {
    const groups = credentialSitesToGroups([" bilibili ", "", "bilibili", "  "]);
    expect(groups).toHaveLength(1);
    expect(groups[0]?.id).toBe("credential.bilibili");
  });
});

describe("normalizeSettings（合并旧结构与 schema）", () => {
  it("无 schema：sections 归一分组 + credentialSites 生成凭证组，version 默认 1", () => {
    const schema = normalizeSettings({
      sections: [{ id: "basic", title: "基础", fields: [{ key: "a", label: "A", type: "text" }] }],
      credentialSites: ["bilibili"],
    });
    expect(schema.version).toBe(1);
    expect(schema.groups.map((g) => g.id)).toEqual(["basic", "credential.bilibili"]);
  });

  it("有 schema：以 schema 为准，忽略旧 sections / credentialSites，version 缺省补 1", () => {
    const provided: SettingsSchema = {
      groups: [{ id: "s1", title: "S1", fields: [] }],
    };
    const schema = normalizeSettings({
      schema: provided,
      sections: [{ id: "legacy", title: "旧", fields: [] }],
      credentialSites: ["bilibili"],
    });
    expect(schema.version).toBe(1);
    expect(schema.groups.map((g) => g.id)).toEqual(["s1"]);
  });
});

describe("schemaActionsToContributions（§3.4 schema 动作 → settings.section 贡献）", () => {
  it("核心对位：Surface / Action / ID / Selection / RequirePermissions / Confirm / Fields 降级", () => {
    const schema: SettingsSchema = {
      groups: [
        {
          id: "account",
          title: "账号",
          actions: [
            {
              id: "login",
              label: "登录",
              icon: "log-in",
              result: "qr",
              confirm: { title: "确认登录", body: "会打开浏览器" },
              permissions: [" feeds:write ", "feeds:write", "network"],
              fields: [{ type: "password", key: "cookie", label: "Cookie", required: true }],
            },
          ],
        },
      ],
    };
    const got = schemaActionsToContributions("bilibili", schema);
    expect(got).toHaveLength(1);
    const c = got[0]!;
    expect(c.plugin).toBe("bilibili");
    expect(c.surface).toBe("settings.section");
    expect(c.action).toBe("login");
    expect(c.id).toBe("settings.account.login");
    expect(c.selection).toBe("none");
    expect(c.label).toBe("登录");
    expect(c.icon).toBe("log-in");
    expect(c.confirm).toBe("确认登录");
    // 权限去空白 + 去重
    expect(c.requirePermissions).toEqual(["feeds:write", "network"]);
    // 字段降级为 legacy PluginField（password → secret）
    expect(c.fields).toHaveLength(1);
    expect(c.fields?.[0]?.type).toBe("secret");
    expect(c.fields?.[0]?.key).toBe("cookie");
    expect(c.fields?.[0]?.required).toBe(true);
  });

  it("空 id 丢弃、重复 action.id 只保留第一条", () => {
    const schema: SettingsSchema = {
      groups: [
        {
          id: "g",
          title: "G",
          actions: [
            { id: "", label: "无 id" },
            { id: "dup", label: "第一条" },
            { id: "dup", label: "第二条" },
            { id: "ok", label: "正常" },
          ],
        },
      ],
    };
    const got = schemaActionsToContributions("p", schema);
    expect(got).toHaveLength(2);
    expect(got[0]?.action).toBe("dup");
    expect(got[0]?.label).toBe("第一条");
    expect(got[1]?.action).toBe("ok");
  });

  it("无 permissions 时不落 requirePermissions；无 confirm 时不落 confirm", () => {
    const schema: SettingsSchema = {
      groups: [{ id: "g", title: "G", actions: [{ id: "a" }] }],
    };
    const got = schemaActionsToContributions("p", schema);
    expect(got[0]?.requirePermissions).toBeUndefined();
    expect(got[0]?.confirm).toBeUndefined();
    expect(got[0]?.label).toBe("a"); // label 缺省回落 action.id
  });
});
