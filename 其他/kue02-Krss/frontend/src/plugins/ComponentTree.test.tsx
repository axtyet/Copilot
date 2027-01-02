import { describe, expect, it, vi } from "vitest";
import { fireEvent, render, screen } from "@testing-library/react";
import { useState } from "react";
import { ComponentTree, ListItemView, pickRowText } from "./ComponentTree";
import type { ComponentNode, TextContext } from "./areas";
import type { ResolvedRowAction } from "./ComponentTree";

/** react-aria 的 `onPress` 认「按下 → 松开 → click」这一串，单发 click 不算。 */
function press(element: Element) {
  fireEvent.mouseDown(element);
  fireEvent.mouseUp(element);
  fireEvent.click(element);
}

const ctx: TextContext = {
  dictionaries: { demo: { zh: { title: "标题", sub: "副标题" } } },
  plugin: "demo",
  lang: "zh",
};

const node = (
  type: string,
  props: Record<string, unknown> = {},
  children?: ComponentNode[],
): ComponentNode => ({ type, props, ...(children ? { children } : {}) });

describe("ComponentTree", () => {
  it("list / list-item：标题、副标题、徽标都走插件字典", () => {
    render(
      <ComponentTree
        ctx={ctx}
        nodes={[
          node("list", {}, [
            node("list-item", {
              title: { $t: "title" },
              subtitle: { $t: "sub" },
              badge: "正常",
              badgeTone: "success",
            }),
          ]),
        ]}
      />,
    );

    expect(screen.getByText("标题")).toBeTruthy();
    expect(screen.getByText("副标题")).toBeTruthy();
    expect(screen.getByText("正常")).toBeTruthy();
  });

  it("插件传 HTML 一律不渲染：标签当字面文本，也不会生成对应元素", () => {
    const { container } = render(
      <ComponentTree
        ctx={ctx}
        nodes={[node("list-item", { title: "<b>粗体</b>", subtitle: "<img src=x onerror=alert(1)>" })]}
      />,
    );

    expect(container.querySelector("b")).toBeNull();
    expect(container.querySelector("img")).toBeNull();
    expect(screen.getByText("<b>粗体</b>")).toBeTruthy();
  });

  it("白名单之外的节点类型不渲染任何东西", () => {
    const { container } = render(
      <ComponentTree
        ctx={ctx}
        nodes={[node("html", { content: "<p>插件想直接塞 HTML</p>" }), node("script", {})]}
      />,
    );

    expect(container.textContent).toBe("");
    expect(container.querySelector("p, b, img, ul, span, svg")).toBeNull();
  });

  it("image：只画安全来源；http 外链与脚本协议整块不渲染", () => {
    const { container, rerender } = render(
      <ComponentTree ctx={ctx} nodes={[node("image", { src: "/api/plugins/demo/assets/a.png", alt: "图" })]} />,
    );
    expect(container.querySelector('img[data-slot="plugin-image"]')).not.toBeNull();

    rerender(<ComponentTree ctx={ctx} nodes={[node("image", { src: "http://example.com/a.png" })]} />);
    expect(container.querySelector("img")).toBeNull();

    rerender(<ComponentTree ctx={ctx} nodes={[node("image", { src: "javascript:alert(1)" })]} />);
    expect(container.querySelector("img")).toBeNull();
  });

  it("skeleton：行数按插件给的值，并封顶", () => {
    const { container } = render(<ComponentTree ctx={ctx} nodes={[node("skeleton", { rows: 4 })]} />);
    const root = container.querySelector('[data-slot="plugin-skeleton"]');
    expect(root?.childElementCount).toBe(4);

    const capped = render(<ComponentTree ctx={ctx} nodes={[node("skeleton", { rows: 999 })]} />);
    expect(
      capped.container.querySelector('[data-slot="plugin-skeleton"]')?.childElementCount,
    ).toBe(10);
  });

  it("empty / alert / spinner / chip 各画各的", () => {
    render(
      <ComponentTree
        ctx={ctx}
        nodes={[
          node("empty", { title: "没有结果", description: "换个词试试", icon: "inbox" }),
          node("alert", { tone: "warning", title: "注意", description: "有 1 个订阅源超时" }),
          node("spinner", { label: "加载中" }),
          node("chip", { text: "新", tone: "info" }),
        ]}
      />,
    );

    expect(screen.getByText("没有结果")).toBeTruthy();
    expect(screen.getByText("有 1 个订阅源超时")).toBeTruthy();
    expect(document.querySelector('[data-slot="plugin-spinner"]')).not.toBeNull();
    expect(screen.getByText("加载中")).toBeTruthy();
    expect(screen.getByText("新")).toBeTruthy();
  });

  it("search：输入值交给宿主（受控），同树的 list 按它本地过滤", async () => {
    function Host() {
      const [values, setValues] = useState<Record<string, string>>({});
      return (
        <ComponentTree
          ctx={ctx}
          nodes={[
            node("search", { key: "q", placeholder: "搜索" }),
            node("list", {}, [
              node("list-item", { title: "订阅源 A" }),
              node("list-item", { title: "订阅源 B" }),
            ]),
          ]}
          values={values}
          onFieldChange={(key, value) => setValues({ [key]: value })}
        />
      );
    }

    render(<Host />);
    expect(screen.getAllByText(/订阅源/)).toHaveLength(2);

    fireEvent.change(screen.getByRole("searchbox"), { target: { value: "B" } });
    expect(screen.getAllByText(/订阅源/)).toHaveLength(1);
    expect(screen.getByText("订阅源 B")).toBeTruthy();
  });

  it("规模上限：超深 / 超多的节点不渲染", () => {
    let deep: ComponentNode = node("list-item", { title: "最底层" });
    for (let i = 0; i < 12; i += 1) deep = node("list", {}, [deep]);
    const { container } = render(<ComponentTree ctx={ctx} nodes={[deep]} />);
    expect(screen.queryByText("最底层")).toBeNull();
    expect(container.querySelector('[data-slot="plugin-list"]')).toBeNull();
  });
});

describe("ListItemView", () => {
  const actions: ResolvedRowAction[] = [
    { id: "probe", label: "探测", icon: "refresh", style: "default" },
    { id: "details", label: "详情", style: "primary", disabled: true },
  ];

  it("行内按钮：点了把动作交给宿主；禁用的点不动", async () => {
    const onAction = vi.fn();
    render(<ListItemView title="订阅源 A" actions={actions} onAction={onAction} />);

    press(screen.getByRole("button", { name: "探测" }));
    expect(onAction).toHaveBeenCalledTimes(1);
    expect(onAction).toHaveBeenCalledWith(actions[0]);

    press(screen.getByRole("button", { name: "详情" }));
    expect(onAction).toHaveBeenCalledTimes(1);
  });

  it("头像来源不安全时不画头像（不让插件借浏览器发请求）", () => {
    const { container } = render(<ListItemView title="订阅源 A" avatar="http://example.com/a.png" />);
    expect(container.querySelector("img")).toBeNull();
  });
});

/**
 * K1 的通用 knob：卡片行（`variant:"card"`）、第三行简介、首字母块、行内动作的样式与两态。
 * class 期望值逐字取自金标准 `/tmp/k1-golden/dom/modal-imported-light.html`。
 */
describe("K1 通用 knob：卡片行 / 简介 / 首字母块 / 行内动作两态", () => {
  const CARD_CLASS =
    "flex items-start gap-3 rounded-xl border border-border/60 bg-card/40 p-3 transition-colors hover:border-primary/40";
  const AVATAR_TEXT_CLASS =
    "flex size-9 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-sm font-semibold uppercase text-primary";
  const TITLE_CLASS = "truncate text-sm font-medium text-foreground";
  const SUBTITLE_CLASS = "truncate text-xs text-muted-foreground";
  const DESCRIPTION_CLASS = "mt-1 line-clamp-2 text-xs leading-relaxed text-muted-foreground";
  const CHIP_CLASS = "chip chip--default chip--sm chip--secondary";

  const NIGHT_OWL = {
    title: "Night Owl",
    subtitle: "sarah.drasner",
    description: "A theme for the night owls",
    badge: "3.6M 次安装",
  };

  it("卡片行：外层 / 首字母块 / 标题 / 徽标 / 发布者 / 简介的 class 与金标准逐字一致", () => {
    const { container } = render(
      <ListItemView {...NIGHT_OWL} avatarText variant="card" />,
    );

    const root = container.querySelector('[data-slot="plugin-list-item"]') as HTMLElement;
    expect(root.className).toBe(CARD_CLASS);

    // 首字母块：DOM 里是小写原字母，大写靠 CSS `uppercase`
    const avatar = root.firstElementChild as HTMLElement;
    expect(avatar.tagName).toBe("SPAN");
    expect(avatar.getAttribute("aria-hidden")).toBe("true");
    expect(avatar.className).toBe(AVATAR_TEXT_CLASS);
    expect(avatar.textContent).toBe("s");

    const column = root.children[1] as HTMLElement;
    expect(column.className).toBe("min-w-0 flex-1");

    const titleRow = column.firstElementChild as HTMLElement;
    expect(titleRow.className).toBe("flex flex-wrap items-center gap-1.5");
    expect((titleRow.firstElementChild as HTMLElement).className).toBe(TITLE_CLASS);
    expect(titleRow.firstElementChild?.textContent).toBe("Night Owl");

    const chip = titleRow.querySelector('[data-slot="chip"]') as HTMLElement;
    expect(chip.className).toBe(CHIP_CLASS);
    expect(chip.querySelector('[data-slot="chip-label"]')?.textContent).toBe("3.6M 次安装");

    const publisher = column.children[1] as HTMLElement;
    expect(publisher.className).toBe(SUBTITLE_CLASS);
    expect(publisher.textContent).toBe("sarah.drasner");

    const description = column.children[2] as HTMLElement;
    expect(description.className).toBe(DESCRIPTION_CLASS);
    expect(description.textContent).toBe("A theme for the night owls");
  });

  it("首字母块：取副标题首字母；没有副标题取标题；都没有用 ?", () => {
    const withSubtitle = render(<ListItemView title="Night Owl" subtitle="sarah.drasner" avatarText variant="card" />);
    expect(
      withSubtitle.container.querySelector('[data-slot="plugin-list-item"]')?.firstElementChild?.textContent,
    ).toBe("s");

    const titleOnly = render(<ListItemView title="Night Owl" avatarText variant="card" />);
    expect(
      titleOnly.container.querySelector('[data-slot="plugin-list-item"]')?.firstElementChild?.textContent,
    ).toBe("N");

    const nothing = render(<ListItemView title="" avatarText variant="card" />);
    expect(
      nothing.container.querySelector('[data-slot="plugin-list-item"]')?.firstElementChild?.textContent,
    ).toBe("?");
  });

  it("avatarText 不是 true 就不画首字母块；头像图不安全时仍回落首字母块", () => {
    const off = render(<ListItemView {...NIGHT_OWL} variant="card" />);
    expect(off.container.querySelector('span[aria-hidden="true"]')).toBeNull();
    expect(off.container.querySelector("img")).toBeNull();

    const unsafe = render(
      <ListItemView {...NIGHT_OWL} avatar="http://example.com/a.png" avatarText variant="card" />,
    );
    expect(unsafe.container.querySelector("img")).toBeNull();
    expect(unsafe.container.querySelector('[data-slot="plugin-list-item"]')?.firstElementChild?.textContent).toBe("s");
  });

  it("K0 行（不传 variant）几何不变：外层 class、标题无 font-medium、徽标带色调、首字母块 size-8", () => {
    const { container } = render(
      <ListItemView
        title="订阅源 A"
        subtitle="https://a.example/feed"
        description="这一行在 K0 行里不画"
        badge="正常"
        badgeTone="success"
        avatarText
      />,
    );

    const root = container.querySelector('[data-slot="plugin-list-item"]') as HTMLElement;
    expect(root.className).toBe("flex min-w-0 items-center gap-3 px-1 py-2");
    expect(screen.getByText("订阅源 A").className).toBe("truncate text-sm text-foreground");
    expect(screen.getByText("订阅源 A").className).not.toContain("font-medium");
    expect(container.querySelector('[data-slot="chip"]')?.className).toBe(
      "chip chip--success chip--sm chip--soft shrink-0",
    );
    // 首字母块在普通行里是 size-8（卡片行才是 size-9）
    expect((root.firstElementChild as HTMLElement).className).toBe(
      "flex size-8 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-sm font-semibold uppercase text-primary",
    );
    // 简介是通用 knob：普通行也画（K0 插件不传这个键，所以 K0 行不变）
    expect(screen.getByText("这一行在 K0 行里不画").className).toBe(DESCRIPTION_CLASS);
  });

  it("行内动作：secondary → button--secondary，default → ghost，primary / danger 各自对应", () => {
    render(
      <ListItemView
        title="Night Owl"
        variant="card"
        actions={[
          { id: "import", label: "导入", style: "secondary" },
          { id: "plain", label: "普通", style: "default" },
          { id: "go", label: "主要", style: "primary" },
          { id: "rm", label: "危险", style: "danger" },
        ]}
      />,
    );

    expect(screen.getByRole("button", { name: "导入" }).className).toContain("button--secondary");
    expect(screen.getByRole("button", { name: "普通" }).className).toContain("button--ghost");
    expect(screen.getByRole("button", { name: "主要" }).className).toContain("button--primary");
    expect(screen.getByRole("button", { name: "危险" }).className).toContain("button--danger");
    // 行内按钮统一 shrink-0（窄屏不换行）
    for (const name of ["导入", "普通", "主要", "危险"]) {
      expect(screen.getByRole("button", { name }).className).toContain("shrink-0");
    }
  });

  it("进行中：宿主画 Spinner，不画插件声明的图标", () => {
    const { container } = render(
      <ListItemView
        title="Night Owl"
        variant="card"
        actions={[{ id: "import", label: "导入中…", icon: "loader2", style: "secondary", pending: true }]}
      />,
    );

    const button = screen.getByRole("button", { name: /导入中/ });
    expect(button.querySelector('[data-slot="spinner"]')).not.toBeNull();
    expect(container.querySelector("svg.lucide-loader2")).toBeNull();
  });

  it("已完成态：Check 图标 + 文案，按钮**不** disabled（再点一次重新导入）", () => {
    const onAction = vi.fn();
    const done: ResolvedRowAction = {
      id: "import",
      label: "已导入",
      icon: "check",
      style: "secondary",
    };
    const { container } = render(
      <ListItemView title="Night Owl" variant="card" actions={[done]} onAction={onAction} />,
    );

    const button = screen.getByRole("button", { name: "已导入" });
    expect(button.className).toBe("button button--sm button--secondary shrink-0");
    expect(container.querySelector("svg.lucide-check")).not.toBeNull();
    expect(button.hasAttribute("disabled")).toBe(false);
    expect(button.getAttribute("aria-disabled")).not.toBe("true");
    expect(button.getAttribute("tabindex")).toBe("0");

    press(button);
    expect(onAction).toHaveBeenCalledTimes(1);
  });

  it("插件自己声明 disabled 才禁用：点了不触发", () => {
    const onAction = vi.fn();
    render(
      <ListItemView
        title="Night Owl"
        variant="card"
        actions={[{ id: "import", label: "已导入", style: "secondary", disabled: true }]}
        onAction={onAction}
      />,
    );

    const button = screen.getByRole("button", { name: "已导入" });
    expect(button.hasAttribute("disabled") || button.getAttribute("aria-disabled") === "true").toBe(true);
    press(button);
    expect(onAction).not.toHaveBeenCalled();
  });

  it("行文案取值：descriptionProp / badgeProp 间接键优先，否则同名直接键，都没有就空", () => {
    // 间接键（K1 插件 item.props 里就是这么发的）
    expect(
      pickRowText({ descriptionProp: "description", description: "简介" }, "description", ctx),
    ).toBe("简介");
    expect(pickRowText({ badgeProp: "badge", badge: "3.6M 次安装" }, "badge", ctx)).toBe("3.6M 次安装");
    // 间接键指向别的键名
    expect(pickRowText({ descriptionProp: "summary", summary: "别的键" }, "description", ctx)).toBe(
      "别的键",
    );
    // 间接键指向不存在的键 ⇒ 回落同名直接键
    expect(pickRowText({ descriptionProp: "nope", description: "简介" }, "description", ctx)).toBe("简介");
    // 都没有 ⇒ 空串
    expect(pickRowText({ title: "x" }, "description", ctx)).toBe("");
    // 走插件字典
    expect(pickRowText({ description: { $t: "sub" } }, "description", ctx)).toBe("副标题");
  });

  it("组件树里的 list-item 节点：简介 / 徽标 / 首字母块 / 卡片形态都接得上", () => {
    const { container } = render(
      <ComponentTree
        ctx={ctx}
        nodes={[
          node("list-item", {
            title: "Night Owl",
            subtitle: "sarah.drasner",
            descriptionProp: "description",
            description: "A theme for the night owls",
            badgeProp: "badge",
            badge: "3.6M 次安装",
            avatarText: true,
            variant: "card",
          }),
        ]}
      />,
    );

    const root = container.querySelector('[data-slot="plugin-list-item"]') as HTMLElement;
    expect(root.className).toBe(CARD_CLASS);
    expect(screen.getByText("A theme for the night owls").className).toBe(DESCRIPTION_CLASS);
    expect(screen.getByText("3.6M 次安装")).toBeTruthy();
    expect(root.firstElementChild?.textContent).toBe("s");
  });

  it("插件把 avatarText / variant 写成非布尔 / 未知值 ⇒ 按 K0 行画，不猜", () => {
    const { container } = render(
      <ComponentTree
        ctx={ctx}
        nodes={[node("list-item", { title: "Night Owl", avatarText: "yes", variant: "fancy" })]}
      />,
    );

    const root = container.querySelector('[data-slot="plugin-list-item"]') as HTMLElement;
    expect(root.className).toBe("flex min-w-0 items-center gap-3 px-1 py-2");
    expect(root.firstElementChild?.tagName).not.toBe("SPAN");
  });
});

describe("ComponentTree · 资产路径图标", () => {
  it("empty 节点的包内资产图标渲染为 img，pluginId 取自 ctx", () => {
    render(
      <ComponentTree
        ctx={ctx}
        nodes={[node("empty", { title: "没有结果", icon: "icons/empty.svg" })]}
      />,
    );
    expect(document.querySelector("img")?.getAttribute("src")).toBe(
      "/api/plugin-icons/demo/assets/icons/empty.svg",
    );
  });

  it("ListItemView 动作的包内资产图标渲染为 img", () => {
    const assetActions: ResolvedRowAction[] = [
      { id: "probe", label: "探测", icon: "icons/action.svg", style: "default" },
    ];
    render(<ListItemView title="订阅源 A" actions={assetActions} pluginId="demo" />);
    expect(document.querySelector("img")?.getAttribute("src")).toBe(
      "/api/plugin-icons/demo/assets/icons/action.svg",
    );
  });
});
