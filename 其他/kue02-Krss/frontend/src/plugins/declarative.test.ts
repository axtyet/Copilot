import { describe, expect, it } from "vitest";
import {
  buildFormParams,
  clearExclusiveSiblings,
  initialFormValues,
  isSafeHttpUrl,
  isSafeLinkUrl,
  parseFormModalSpec,
  parseLinkResultSpec,
  parsePanelSpec,
  validateFormValues,
  type FormSpec,
} from "./declarative";

const FORM: FormSpec = {
  title: "分享文件夹「技术」",
  description: "生成只读链接",
  icon: "share2",
  size: "md",
  fields: [
    {
      key: "target",
      type: "select",
      label: "分享目标",
      exclusiveGroup: "target",
      defaultValue: "",
      sections: [
        { id: "views", label: "内容视图", options: [{ value: "view:article", label: "文章" }] },
        {
          id: "folders",
          label: "订阅文件夹",
          options: [
            { value: "folder:7", label: "技术", depth: 0 },
            { value: "folder:8", label: "阅读", depth: 1 },
          ],
        },
      ],
    },
    {
      key: "feeds",
      type: "multiSelect",
      label: "或按订阅分享",
      exclusiveGroup: "target",
      searchable: true,
      defaultValue: [],
      options: [
        { value: "1", label: "B 站动态" },
        { value: "2", label: "少数派" },
      ],
    },
    {
      key: "expiryDays",
      type: "select",
      label: "有效期",
      required: true,
      defaultValue: "30",
      options: [
        { value: "1", label: "1 天" },
        { value: "30", label: "30 天" },
        { value: "0", label: "永久" },
      ],
    },
    { key: "webEnabled", type: "switch", label: "开放网页版", defaultValue: true },
  ],
  rules: [{ type: "anyOf", keys: ["target", "feeds"], message: "请选择分享目标或至少一个订阅" }],
  submit: {
    action: "createLink",
    label: "生成链接",
    icon: "link",
    style: "primary",
    surface: "settings.section",
    params: { targetType: "folder", targetId: "7" },
  },
  cancelLabel: "取消",
};

describe("声明式 UI 规格解析", () => {
  it("formModal：解析完整表单（分组 select / 多选 / switch / 规则 / 隐藏 params）", () => {
    const parsed = parseFormModalSpec(FORM);
    expect(parsed).not.toBeNull();
    expect(parsed?.title).toBe("分享文件夹「技术」");
    expect(parsed?.fields.map((field) => field.key)).toEqual(["target", "feeds", "expiryDays", "webEnabled"]);
    expect(parsed?.fields[0]?.sections?.[1]?.options[1]?.depth).toBe(1);
    expect(parsed?.fields[1]?.searchable).toBe(true);
    expect(parsed?.rules?.[0]?.message).toBe("请选择分享目标或至少一个订阅");
    expect(parsed?.submit.params).toEqual({ targetType: "folder", targetId: "7" });
  });

  it("formModal：title 必填；字段 key 必须唯一；字段类型白名单", () => {
    expect(parseFormModalSpec({ ...FORM, title: undefined })).toBeNull();
    expect(parseFormModalSpec({ ...FORM, title: "  " })).toBeNull();
    expect(
      parseFormModalSpec({
        ...FORM,
        fields: [FORM.fields[2], { ...FORM.fields[2], label: "重复" }],
      }),
    ).toBeNull();
    expect(
      parseFormModalSpec({
        ...FORM,
        fields: [{ key: "x", type: "html" }],
      }),
    ).toBeNull();
  });

  it("formModal：select/multiSelect 必须有 options 或 sections 之一，且不能同时给", () => {
    const noOptions = { ...FORM, rules: undefined, fields: [{ key: "x", type: "select" }] };
    expect(parseFormModalSpec(noOptions)).toBeNull();
    const both = {
      ...FORM,
      rules: undefined,
      fields: [
        {
          key: "x",
          type: "select",
          options: [{ value: "a", label: "A" }],
          sections: [{ label: "G", options: [{ value: "b", label: "B" }] }],
        },
      ],
    };
    expect(parseFormModalSpec(both)).toBeNull();
    const dupValue = {
      ...FORM,
      rules: undefined,
      fields: [
        {
          key: "x",
          type: "multiSelect",
          options: [
            { value: "a", label: "A" },
            { value: "a", label: "A2" },
          ],
        },
      ],
    };
    expect(parseFormModalSpec(dupValue)).toBeNull();
  });

  it("formModal：default 类型/取值必须合法", () => {
    expect(
      parseFormModalSpec({
        ...FORM,
        rules: undefined,
        fields: [{ key: "x", type: "select", options: [{ value: "a", label: "A" }], default: "b" }],
      }),
    ).toBeNull();
    expect(
      parseFormModalSpec({
        ...FORM,
        rules: undefined,
        fields: [{ key: "x", type: "multiSelect", options: [{ value: "a", label: "A" }], default: ["b"] }],
      }),
    ).toBeNull();
    expect(
      parseFormModalSpec({
        ...FORM,
        rules: undefined,
        fields: [{ key: "x", type: "switch", default: "true" }],
      }),
    ).toBeNull();
    expect(
      parseFormModalSpec({ ...FORM, rules: undefined, fields: [{ key: "x", type: "switch", default: true }] }),
    ).not.toBeNull();
  });

  it("formModal：action/surface/icon 只收安全标识；params 只收有限深度的纯 JSON", () => {
    expect(
      parseFormModalSpec({ ...FORM, submit: { ...FORM.submit, action: "../bad action" } }),
    ).toBeNull();
    expect(
      parseFormModalSpec({ ...FORM, submit: { ...FORM.submit, surface: "../x" } }),
    ).toBeNull();
    expect(parseFormModalSpec({ ...FORM, icon: "<svg>" })).toBeNull();
    expect(
      parseFormModalSpec({
        ...FORM,
        submit: { ...FORM.submit, params: { deep: [[[[[[[[[[1]]]]]]]]]] } },
      }),
    ).toBeNull();
  });

  it("linkResult：label+URL 合法；不安全/非法 URL 整份拒绝", () => {
    const spec = parseLinkResultSpec({
      title: "分享链接已生成",
      items: [
        { label: "网页", url: "https://krss.example/share/abc", open: true },
        { label: "JSON", url: "/share/abc/json" },
      ],
    });
    expect(spec?.items).toHaveLength(2);
    expect(spec?.items[0]?.open).toBe(true);
    expect(spec?.items[1]?.open).toBeUndefined();
    for (const url of [
      "javascript:alert(1)",
      "data:text/html,<b>x</b>",
      "vbscript:msgbox(1)",
      "//evil.example/share/x",
      "https://evil.example/\nnext",
      "",
    ]) {
      expect(
        parseLinkResultSpec({ title: "x", items: [{ label: "网页", url }] }),
        url,
      ).toBeNull();
    }
    expect(parseLinkResultSpec({ title: "x", items: [] })).toBeNull();
  });

  it("URL 工具：复制允许 http(s)+相对路径；打开只放行绝对 http(s)", () => {
    expect(isSafeLinkUrl("https://krss.example/share/x")).toBe(true);
    expect(isSafeLinkUrl("/share/x")).toBe(true);
    expect(isSafeLinkUrl("//evil.example/x")).toBe(false);
    expect(isSafeHttpUrl("https://krss.example/share/x")).toBe(true);
    expect(isSafeHttpUrl("http://127.0.0.1:18890/share/x")).toBe(true);
    expect(isSafeHttpUrl("/share/x")).toBe(false);
    expect(isSafeHttpUrl("javascript:alert(1)")).toBe(false);
  });

  it("panel：表单段 + 链接列表段/行内动作/两段确认/刷新动作", () => {
    const spec = parsePanelSpec({
      sections: [
        { type: "form", ...FORM },
        {
          type: "linkList",
          title: "已有链接",
          count: "1 条",
          emptyTitle: "还没有分享链接",
          rows: [
            {
              key: "abc",
              title: "技术",
              badges: [
                { label: "文件夹", tone: "neutral" },
                { label: "有效", tone: "success" },
              ],
              meta: ["创建于 2026-12-29 10:00", "永久有效"],
              links: [{ label: "JSON", url: "/share/abc/json" }],
              actions: [
                {
                  id: "revoke",
                  action: "revokeLink",
                  label: "撤销",
                  style: "danger",
                  surface: "settings.section",
                  params: { id: "abc" },
                  confirm: "撤销后该公开链接立即失效。",
                  confirmLabel: "确认撤销",
                  cancelLabel: "取消",
                },
              ],
            },
          ],
        },
      ],
      refresh: { action: "settingsPanel", label: "刷新", icon: "refresh-cw", surface: "settings.section" },
    });
    expect(spec?.sections).toHaveLength(2);
    const list = spec?.sections[1];
    expect(list?.type).toBe("linkList");
    if (list?.type === "linkList") {
      expect(list.rows[0]?.actions[0]?.id).toBe("revoke");
      expect(list.rows[0]?.actions[0]?.confirm).toBe("撤销后该公开链接立即失效。");
      expect(list.rows[0]?.actions[0]?.params).toEqual({ id: "abc" });
    }
    expect(spec?.refresh?.action).toBe("settingsPanel");
  });

  it("panel：行内动作 disabled 原样解析（不可点时不调插件）", () => {
    const spec = parsePanelSpec({
      sections: [
        {
          type: "linkList",
          rows: [
            {
              key: "abc",
              title: "技术",
              actions: [{ id: "off", action: "revokeLink", label: "撤销", disabled: true }],
            },
          ],
        },
      ],
    });
    const list = spec?.sections[0];
    if (list?.type !== "linkList") throw new Error("段类型解析失败");
    expect(list.rows[0]?.actions[0]?.disabled).toBe(true);
  });

  it("panel：未知段类型 / 重复 row key / 重复动作 id / 非法 badge tone 整份拒绝", () => {
    const list = (row: Record<string, unknown>, rows?: Record<string, unknown>[]) => ({
      sections: [
        {
          type: "linkList",
          rows: rows ?? [{ key: "a", title: "A", ...row }],
        },
      ],
    });
    expect(parsePanelSpec({ sections: [{ type: "html", fields: [] }] })).toBeNull();
    expect(parsePanelSpec(list({}, [{ key: "a", title: "A" }, { key: "a", title: "B" }]))).toBeNull();
    expect(
      parsePanelSpec(
        list({
          actions: [
            { id: "x", action: "revokeLink", label: "撤销" },
            { id: "x", action: "revokeLink", label: "再撤销" },
          ],
        }),
      ),
    ).toBeNull();
    expect(parsePanelSpec(list({ badges: [{ label: "x", tone: "purple" }] }))).toBeNull();
    expect(parsePanelSpec(list({ links: [{ label: "x", url: "javascript:alert(1)" }] }))).toBeNull();
  });
});

describe("声明式面板 info 分节", () => {
  function infoSection(overrides: Record<string, unknown> = {}): Record<string, unknown> {
    return {
      type: "info",
      title: "客户端接入",
      description: "在阅读器里添加以下任一接口。",
      groups: [
        {
          key: "greader",
          title: "Google Reader API",
          description: "适用于 Reeder、FeedMe、Liferea 等。",
          badges: [{ label: "已开启", tone: "success" }],
          items: [
            {
              key: "url",
              label: "服务器地址",
              value: "https://reader.example.com/api/greader.php",
              hint: "完整地址含 /api/greader.php",
              mono: true,
              copyable: true,
            },
          ],
        },
        {
          key: "fever",
          title: "Fever API",
          badges: [{ label: "已关闭", tone: "neutral" }],
          items: [{ label: "服务器地址", value: "https://reader.example.com/api/fever.php" }],
        },
      ],
      actions: [
        {
          id: "rotate",
          action: "rotatePassword",
          label: "重新生成专用密码",
          style: "secondary",
          confirm: "旧密码立即失效，所有客户端需要重新填写。",
          confirmLabel: "确认重置",
          cancelLabel: "取消",
        },
      ],
      ...overrides,
    };
  }

  it("解析 info 分节：纯文本值、等宽/复制、徽标、确认动作", () => {
    const spec = parsePanelSpec({ sections: [infoSection()] });
    expect(spec).not.toBeNull();
    const section = spec?.sections[0];
    expect(section?.type).toBe("info");
    if (section?.type !== "info") return;
    expect(section.groups).toHaveLength(2);
    expect(section.groups[0]?.badges[0]).toEqual({ label: "已开启", tone: "success" });
    expect(section.groups[0]?.items[0]).toMatchObject({
      key: "url",
      mono: true,
      copyable: true,
      value: "https://reader.example.com/api/greader.php",
    });
    expect(section.groups[1]?.items[0]?.mono).toBeUndefined();
    expect(section.groups[1]?.badges[0]).toEqual({ label: "已关闭", tone: "neutral" });
    expect(section.actions[0]).toMatchObject({
      id: "rotate",
      action: "rotatePassword",
      confirm: "旧密码立即失效，所有客户端需要重新填写。",
    });
  });

  it("info 分组标题行开关与分组动作：解析 toggle/actions，校验必填与互斥", () => {
    const toggle = {
      key: "greaderEnabled",
      label: "启用 Google Reader API",
      checked: true,
      action: { action: "saveSettings", surface: "settings.section" },
    };
    const groupAction = {
      id: "rotateGReaderPassword",
      action: "rotateGReaderPassword",
      label: "重新生成密码",
      style: "secondary",
      surface: "settings.section",
      confirm: "旧密码立即失效",
    };
    const spec = parsePanelSpec({
      sections: [
        infoSection({
          groups: [
            {
              key: "greader",
              title: "Google Reader API",
              items: [{ key: "url", label: "服务器地址", value: "https://reader.example.com/api/greader.php" }],
              toggle,
              actions: [groupAction],
            },
          ],
        }),
      ],
    });
    expect(spec).not.toBeNull();
    const section = spec?.sections[0];
    expect(section?.type).toBe("info");
    if (section?.type !== "info") return;
    const group = section.groups[0];
    expect(group?.toggle).toMatchObject({
      key: "greaderEnabled",
      label: "启用 Google Reader API",
      checked: true,
      action: { action: "saveSettings", surface: "settings.section" },
    });
    expect(group?.actions).toHaveLength(1);
    expect(group?.actions[0]).toMatchObject({ id: "rotateGReaderPassword", action: "rotateGReaderPassword" });

    // 仅 toggle 或仅 action 的分组也视为有内容（R18 开关面板）；空分组仍拒绝
    expect(
      parsePanelSpec({
        sections: [
          infoSection({
            groups: [
              {
                key: "r18-feed",
                title: "标为 R18",
                toggle: { key: "marked", label: "R18 保护", checked: false, action: { action: "feedPanel" } },
              },
            ],
          }),
        ],
      }),
    ).not.toBeNull();
    expect(parsePanelSpec({ sections: [infoSection({ groups: [{ key: "empty", title: "空" }] })] })).toBeNull();
    // 仅有文案的分组（如空文件夹 R18 面板）也是有效内容
    expect(
      parsePanelSpec({
        sections: [
          infoSection({
            groups: [{ key: "empty-desc", title: "空", description: "该文件夹下没有订阅。" }],
          }),
        ],
      }),
    ).not.toBeNull();

    // 非法 toggle：checked 非布尔 / key 非法 / 与 item key 重复 / action 缺失
    const baseGroup = { key: "g", title: "G", items: [{ key: "row", label: "L", value: "v" }] };
    for (const badToggle of [
      { ...toggle, checked: "true" },
      { ...toggle, key: "bad key" },
      { ...toggle, key: "row" },
      { ...toggle, action: undefined },
      { ...toggle, action: { action: "" } },
    ]) {
      expect(
        parsePanelSpec({ sections: [infoSection({ groups: [{ ...baseGroup, toggle: badToggle }] })] }),
      ).toBeNull();
    }
    // 分组动作：数量上限、重复 id
    expect(
      parsePanelSpec({
        sections: [
          infoSection({
            groups: [
              {
                ...baseGroup,
                actions: Array.from({ length: 5 }, (_, i) => ({ id: `a${i}`, action: `act${i}`, label: "X" })),
              },
            ],
          }),
        ],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [
          infoSection({
            groups: [
              {
                ...baseGroup,
                actions: [
                  { id: "dup", action: "a", label: "X" },
                  { id: "dup", action: "b", label: "Y" },
                ],
              },
            ],
          }),
        ],
      }),
    ).toBeNull();
  });

  it("info 分节从严校验：数量、长度、控制字符、重复 key、非法徽标/动作、类型", () => {
    const item = { key: "x", label: "值", value: "abc" };
    expect(parsePanelSpec({ sections: [infoSection({ groups: [] })] })).toBeNull();
    expect(
      parsePanelSpec({
        sections: [infoSection({ groups: Array.from({ length: 17 }, (_, i) => ({ title: `G${i}`, items: [item] })) })],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({ sections: [infoSection({ groups: [{ title: "G", items: [] }] })] }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [infoSection({ groups: [{ title: "G", items: Array.from({ length: 25 }, () => ({ ...item, key: undefined })) }] })],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({ sections: [infoSection({ groups: [{ title: "G", items: [{ label: "L", value: "x".repeat(4097) }] }] })] }),
    ).toBeNull();
    expect(
      parsePanelSpec({ sections: [infoSection({ groups: [{ title: "G", items: [{ label: "L", value: "a\u0000b" }] }] })] }),
    ).toBeNull();
    expect(
      parsePanelSpec({ sections: [infoSection({ groups: [{ title: "G", items: [{ label: "L", value: "a\nb" }] }] })] }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [infoSection({ groups: [{ title: "G", items: [{ label: "L", value: "v", hint: "h".repeat(513) }] }] })],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [infoSection({ groups: [{ key: "dup", title: "G", items: [{ key: "dup", label: "L", value: "v" }] }] })],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [infoSection({ groups: [{ title: "G", items: [{ label: "L", value: "v", mono: "yes" }] }] })],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [infoSection({ groups: [{ title: "G", items: [{ label: "L", value: "v", copyable: 1 }] }] })],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [infoSection({ groups: [{ title: "G", items: [item], badges: [{ label: "x", tone: "purple" }] }] })],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [infoSection({ actions: Array.from({ length: 5 }, (_, i) => ({ id: `a${i}`, action: `act${i}`, label: "X" })) })],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [
          infoSection({
            actions: [
              { id: "a", action: "rotatePassword", label: "X" },
              { id: "a", action: "save", label: "Y" },
            ],
          }),
        ],
      }),
    ).toBeNull();
  });
});

describe("声明式面板 tabs 与分组可编辑字段", () => {
  function tabsSection(overrides: Record<string, unknown> = {}): Record<string, unknown> {
    return {
      type: "tabs",
      tabs: [
        {
          key: "fever",
          title: "Fever API",
          sections: [
            {
              type: "info",
              groups: [
                {
                  key: "fever",
                  title: "Fever API 配置",
                  items: [{ key: "url", label: "服务器地址", value: "https://reader.example.com/fever/" }],
                  fields: [
                    { key: "feverUsername", type: "text", label: "用户名", default: "krss", required: true, copyable: true },
                    { key: "feverPassword", type: "text", label: "密码", default: "p1", required: true, copyable: true },
                  ],
                  submit: { action: "saveSettings", label: "保存 Fever API 设置", surface: "settings.section" },
                  toggle: {
                    key: "feverEnabled",
                    checked: true,
                    action: { action: "saveSettings", surface: "settings.section" },
                  },
                },
              ],
            },
          ],
        },
        {
          key: "greader",
          title: "Google Reader API",
          sections: [
            {
              type: "info",
              groups: [{ key: "greader", title: "Google Reader API 配置", items: [{ label: "服务器地址", value: "u" }] }],
            },
          ],
        },
      ],
      ...overrides,
    };
  }

  it("解析 tabs：保留顺序、嵌套子段、分组 fields/submit 与 copyable", () => {
    const spec = parsePanelSpec({ sections: [tabsSection()] });
    expect(spec).not.toBeNull();
    const section = spec?.sections[0];
    expect(section?.type).toBe("tabs");
    if (section?.type !== "tabs") return;
    expect(section.tabs.map((tab) => tab.key)).toEqual(["fever", "greader"]);
    expect(section.tabs[0]?.title).toBe("Fever API");
    const info = section.tabs[0]?.sections[0];
    expect(info?.type).toBe("info");
    if (info?.type !== "info") return;
    const group = info.groups[0];
    expect(group?.fields).toHaveLength(2);
    expect(group?.fields?.[0]).toMatchObject({ key: "feverUsername", copyable: true, defaultValue: "krss" });
    expect(group?.submit).toMatchObject({ action: "saveSettings" });
  });

  it("tabs 从严校验：空标签/重复 key/非法标题/空子段/嵌套 tabs/超上限", () => {
    const tab = (tabsSection().tabs as Record<string, unknown>[])[0]!;
    expect(parsePanelSpec({ sections: [tabsSection({ tabs: [] })] })).toBeNull();
    expect(parsePanelSpec({ sections: [tabsSection({ tabs: [{ ...tab, key: "bad key" }] })] })).toBeNull();
    expect(parsePanelSpec({ sections: [tabsSection({ tabs: [{ ...tab, title: undefined }] })] })).toBeNull();
    expect(parsePanelSpec({ sections: [tabsSection({ tabs: [{ ...tab, sections: [] }] })] })).toBeNull();
    expect(parsePanelSpec({ sections: [tabsSection({ tabs: [tab, tab] })] })).toBeNull();
    expect(
      parsePanelSpec({
        sections: [tabsSection({ tabs: [{ ...tab, sections: [{ type: "tabs", tabs: [tab] }] }] })],
      }),
    ).toBeNull();
    expect(
      parsePanelSpec({
        sections: [tabsSection({ tabs: Array.from({ length: 9 }, (_, i) => ({ ...tab, key: `t${i}` })) })],
      }),
    ).toBeNull();
    // 子段里 form 也可用（同样受严格校验）
    expect(
      parsePanelSpec({
        sections: [tabsSection({ tabs: [{ ...tab, sections: [{ type: "form", fields: [] }] }] })],
      }),
    ).toBeNull();
  });

  it("分组 fields/submit 成对出现，校验重复 key 与 copyable 类型", () => {
    const group = {
      key: "fever",
      title: "Fever API 配置",
      items: [{ key: "url", label: "服务器地址", value: "u" }],
      fields: [{ key: "feverUsername", type: "text", label: "用户名", default: "krss", copyable: true }],
      submit: { action: "saveSettings", label: "保存" },
    };
    const parseGroup = (g: Record<string, unknown>) =>
      parsePanelSpec({ sections: [{ type: "info", groups: [g] }] });
    expect(parseGroup(group)).not.toBeNull();
    expect(parseGroup({ ...group, submit: undefined })).toBeNull();
    expect(parseGroup({ ...group, fields: undefined })).toBeNull();
    expect(parseGroup({ ...group, fields: [] })).toBeNull();
    expect(parseGroup({ ...group, fields: [{ ...group.fields[0], key: "url" }] })).toBeNull();
    expect(
      parseGroup({ ...group, fields: [...group.fields, { ...group.fields[0], key: "feverUsername" }] }),
    ).toBeNull();
    expect(
      parseGroup({
        ...group,
        toggle: { key: "feverUsername", checked: true, action: { action: "saveSettings" } },
      }),
    ).toBeNull();
    expect(
      parseGroup({
        ...group,
        toggle: { key: "feverEnabled", checked: true, action: { action: "saveSettings" } },
        fields: [{ ...group.fields[0], key: "feverEnabled" }],
      }),
    ).toBeNull();
    expect(
      parseGroup({ ...group, fields: [{ ...group.fields[0], copyable: "yes" }] }),
    ).toBeNull();
    expect(
      parseGroup({ ...group, fields: [{ ...group.fields[0], type: "switch", default: true, copyable: true }] }),
    ).toBeNull();
    // 只有 fields 没有 items 也合法
    expect(parseGroup({ title: "仅字段", fields: group.fields, submit: group.submit })).not.toBeNull();
  });
});

describe("声明式表单状态与校验", () => {
  const t = (value: unknown) => (typeof value === "string" ? value : String(value));

  it("初始值按字段类型落位", () => {
    expect(initialFormValues(FORM.fields)).toEqual({
      target: "",
      feeds: [],
      expiryDays: "30",
      webEnabled: true,
    });
  });

  it("exclusiveGroup：选中目标清空订阅；选择订阅清空目标；反向也能互斥", () => {
    const base = initialFormValues(FORM.fields);
    const pickedFolder = clearExclusiveSiblings(FORM.fields, base, "target", "folder:7");
    expect(pickedFolder.target).toBe("folder:7");
    const withFeeds = { ...pickedFolder, feeds: ["1", "2"] };
    const pickedFeeds = clearExclusiveSiblings(FORM.fields, withFeeds, "feeds", ["1"]);
    expect(pickedFeeds.target).toBe("");
    expect(pickedFeeds.feeds).toEqual(["1"]);
    const pickedTargetAgain = clearExclusiveSiblings(FORM.fields, pickedFeeds, "target", "view:article");
    expect(pickedTargetAgain.target).toBe("view:article");
    expect(pickedTargetAgain.feeds).toEqual([]);
  });

  it("校验：anyOf 未满足报规则文案并标红相关字段；满足后通过；required 也拦截", () => {
    const empty = initialFormValues(FORM.fields);
    const failed = validateFormValues(FORM, empty, "此项必填", t);
    expect(failed.ok).toBe(false);
    expect(failed.message).toBe("请选择分享目标或至少一个订阅");
    expect(failed.fieldErrors.target).toBe("请选择分享目标或至少一个订阅");
    expect(failed.fieldErrors.feeds).toBe("请选择分享目标或至少一个订阅");
    expect(failed.invalid).toEqual(expect.arrayContaining(["target", "feeds"]));

    const ok = validateFormValues(FORM, { ...empty, target: "folder:7" }, "此项必填", t);
    expect(ok.ok).toBe(true);
    expect(ok.fieldErrors).toEqual({});

    const missingExpiry = validateFormValues(
      FORM,
      { ...empty, target: "folder:7", expiryDays: "" },
      "此项必填",
      t,
    );
    expect(missingExpiry.ok).toBe(false);
    expect(missingExpiry.fieldErrors.expiryDays).toBe("此项必填");
  });

  it("提交参数：隐藏 params 打底 + 字段按类型还原（switch bool / multiSelect string[]）", () => {
    const params = buildFormParams(FORM, {
      target: "folder:7",
      feeds: ["1", "2"],
      expiryDays: "7",
      webEnabled: false,
    });
    expect(params).toEqual({
      targetType: "folder",
      targetId: "7",
      target: "folder:7",
      feeds: ["1", "2"],
      expiryDays: "7",
      webEnabled: false,
    });
  });
});
