import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { EntryToc } from "./EntryToc";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

function makeViewport(html: string) {
  const container = document.createElement("div");
  container.className = "entry-content-viewport";
  container.innerHTML = html;
  container.scrollTo = vi.fn();
  return container;
}

const articleHtml = `
  <article class="entry-content">
    <header><h1>文章大标题</h1></header>
    <div class="ai-summary-content"><h3>AI 摘要</h3></div>
    <div class="prose">
      <h2>第一章</h2>
      <p>正文</p>
      <h3>1.1 小节</h3>
    </div>
  </article>
`;

function hoverZone(): HTMLElement {
  const el = document.querySelector<HTMLElement>("[data-toc-hover]");
  if (!el) throw new Error("hover zone not found");
  return el;
}

describe("EntryToc 正文悬浮目录", () => {
  it("没标题时不渲染", async () => {
    const container = makeViewport(`<article class="entry-content"><div class="prose"><p>没有标题</p></div></article>`);
    render(<EntryToc scrollNode={container} entryId="e1" />);

    await waitFor(() => {
      expect(screen.queryByLabelText("entry.toc")).toBeNull();
    });
    expect(document.querySelector("[data-toc-root]")).toBeNull();
  });

  it("收集「文章标题 + 正文小标题」，界面自带的块（AI 摘要）不算", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" tocDefaultExpanded />);

    const nav = await screen.findByLabelText("appearance_reading.toc_panel");
    await waitFor(() => {
      expect(within(nav).getAllByRole("button")).toHaveLength(3);
    });

    expect(screen.getByText("文章大标题")).toBeTruthy();
    expect(screen.getByText("第一章")).toBeTruthy();
    expect(screen.getByText("1.1 小节")).toBeTruthy();
    expect(screen.queryByText("AI 摘要")).toBeNull();
  });

  it("默认收起：常驻细竖条（胶囊），面板默认不显示", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" />);

    await waitFor(() => {
      expect(document.querySelector("[data-toc-root]")).toBeTruthy();
    });
    expect(document.querySelector("[data-toc-hover]")).toBeTruthy();
    // 胶囊常显，面板默认不显示
    expect(document.querySelector("[data-toc-bar]")).toBeTruthy();
    expect(document.querySelector("[data-toc-panel]")).toBeNull();
    expect(
      document.querySelector("[data-toc-root]")?.getAttribute("data-expanded"),
    ).toBe("false");
  });

  it("鼠标移入感应带显示目录（细长条 + 悬浮面板），移出隐藏", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" />);

    await waitFor(() => {
      expect(document.querySelector("[data-toc-hover]")).toBeTruthy();
    });

    fireEvent.mouseEnter(hoverZone());
    await waitFor(() => {
      expect(document.querySelector("[data-toc-bar]")).toBeTruthy();
      expect(document.querySelector("[data-toc-panel]")).toBeTruthy();
    });

    fireEvent.mouseLeave(hoverZone());
    await waitFor(() => {
      expect(document.querySelector("[data-toc-panel]")).toBeNull();
      // 胶囊常显，移出只收起面板
      expect(document.querySelector("[data-toc-bar]")).toBeTruthy();
    });
  });

  it("hover 只是临时显示；常显（tocDefaultExpanded）时移出仍保持面板", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" tocDefaultExpanded />);

    const panel = await waitFor(() => {
      const el = document.querySelector("[data-toc-panel]");
      expect(el).toBeTruthy();
      return el as HTMLElement;
    });
    expect(panel.getAttribute("data-pinned")).toBe("false");
    expect(
      document.querySelector("[data-toc-root]")?.getAttribute("data-expanded"),
    ).toBe("true");

    fireEvent.mouseLeave(hoverZone());
    expect(document.querySelector("[data-toc-panel]")).toBeTruthy();
  });

  it("单击目录条转为常显（不再依赖 hover 才显示）", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" />);

    await waitFor(() => {
      expect(document.querySelector("[data-toc-hover]")).toBeTruthy();
    });
    fireEvent.mouseEnter(hoverZone());
    const bar = await screen.findByLabelText("entry.toc");
    fireEvent.click(bar);

    await waitFor(() => {
      expect(
        document.querySelector("[data-toc-root]")?.getAttribute("data-expanded"),
      ).toBe("true");
    });
    // 移出后仍常显
    fireEvent.mouseLeave(hoverZone());
    expect(document.querySelector("[data-toc-panel]")).toBeTruthy();
  });

  it("点收起按钮退出常显，面板消失", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" tocDefaultExpanded />);

    const collapse = await screen.findByLabelText("appearance_reading.toc_collapse");
    fireEvent.click(collapse);

    await waitFor(() => {
      expect(document.querySelector("[data-toc-panel]")).toBeNull();
    });
    expect(
      document.querySelector("[data-toc-root]")?.getAttribute("data-expanded"),
    ).toBe("false");
  });

  it("展开/收起时通过 onExpandedChange 通知外部（供正文让位判断）", async () => {
    const container = makeViewport(articleHtml);
    const onExpandedChange = vi.fn();
    render(
      <EntryToc
        scrollNode={container}
        entryId="e1"
        onExpandedChange={onExpandedChange}
      />,
    );

    await waitFor(() => {
      expect(document.querySelector("[data-toc-hover]")).toBeTruthy();
    });
    fireEvent.mouseEnter(hoverZone());
    const bar = await screen.findByLabelText("entry.toc");
    fireEvent.click(bar);
    expect(onExpandedChange).toHaveBeenLastCalledWith(true);

    const collapse = await screen.findByLabelText("appearance_reading.toc_collapse");
    fireEvent.click(collapse);
    expect(onExpandedChange).toHaveBeenLastCalledWith(false);
  });

  it("点固定按钮回调 onTocChange 带 pinned:true 并出现固定样式", async () => {
    const container = makeViewport(articleHtml);
    const onTocChange = vi.fn();
    render(
      <EntryToc
        scrollNode={container}
        entryId="e1"
        tocDefaultExpanded
        onTocChange={onTocChange}
      />,
    );

    const pin = await screen.findByLabelText("appearance_reading.toc_pin");
    fireEvent.click(pin);

    expect(onTocChange).toHaveBeenCalledWith({ pinned: true });
    await waitFor(() => {
      expect(
        document.querySelector("[data-toc-root]")?.getAttribute("data-pinned"),
      ).toBe("true");
    });
    expect(screen.getByLabelText("appearance_reading.toc_unpin")).toBeTruthy();
  });

  it("tocSide=left 时贴左边", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" tocSide="left" tocDefaultExpanded />);

    const panel = await waitFor(() => {
      const el = document.querySelector("[data-toc-panel]");
      expect(el).toBeTruthy();
      return el as HTMLElement;
    });
    expect(panel.getAttribute("data-side")).toBe("left");
    expect(
      document.querySelector("[data-toc-root]")?.getAttribute("data-side"),
    ).toBe("left");
  });

  it("按住目录条即可拖动（无需长按）：按下即出现参考线，松手消失", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" />);

    await waitFor(() => {
      expect(document.querySelector("[data-toc-hover]")).toBeTruthy();
    });
    fireEvent.mouseEnter(hoverZone());
    const bar = await screen.findByLabelText("entry.toc");

    // 按下即进入拖动并立刻显示参考线（无长按、无等待、无需先移动）
    fireEvent.pointerDown(bar, { pointerType: "mouse", button: 0, clientX: 100, clientY: 100 });
    expect(document.querySelector("[data-toc-guides]")).toBeTruthy();

    // 移动继续跟随，参考线仍在
    fireEvent.pointerMove(window, { clientX: 140, clientY: 120 });
    await waitFor(() => {
      expect(document.querySelector("[data-toc-guides]")).toBeTruthy();
    });

    // 松手：参考线消失
    fireEvent.pointerUp(window, { clientX: 140, clientY: 120 });
    await waitFor(() => {
      expect(document.querySelector("[data-toc-guides]")).toBeNull();
    });
  });

  it("拖动时给出左右吸附线 + ghost 预览框", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" tocSide="left" />);

    await waitFor(() => {
      expect(document.querySelector("[data-toc-hover]")).toBeTruthy();
    });
    fireEvent.mouseEnter(hoverZone());
    const bar = await screen.findByLabelText("entry.toc");
    fireEvent.pointerDown(bar, { pointerType: "mouse", button: 0, clientX: 20, clientY: 60 });
    // 移动超过 3px 才出现参考线
    fireEvent.pointerMove(window, { clientX: 80, clientY: 90 });

    const guides = await waitFor(() => {
      const el = document.querySelector("[data-toc-guides]");
      expect(el).toBeTruthy();
      return el as HTMLElement;
    });
    // 左侧吸附线 + 半透明 ghost 预览框
    expect(guides.querySelectorAll("span").length).toBeGreaterThanOrEqual(2);
  });

  // 给根节点一个确定的尺寸，让吸附/ghost 的坐标可断言（jsdom 默认全为 0）
  function mockRootRect(width: number, height: number) {
    const root = document.querySelector<HTMLElement>("[data-toc-root]");
    if (!root) throw new Error("root not found");
    vi.spyOn(root, "getBoundingClientRect").mockReturnValue({
      x: 0,
      y: 0,
      left: 0,
      top: 0,
      width,
      height,
      right: width,
      bottom: height,
      toJSON() {
        return {};
      },
    } as DOMRect);
    fireEvent(window, new Event("resize"));
    return root;
  }

  it("拖动松手吸附到最近候选并写回 onTocChange(side, offsetY)", async () => {
    const container = makeViewport(articleHtml);
    const onTocChange = vi.fn();
    render(<EntryToc scrollNode={container} entryId="e1" onTocChange={onTocChange} />);

    await waitFor(() => {
      expect(document.querySelector("[data-toc-hover]")).toBeTruthy();
    });
    fireEvent.mouseEnter(hoverZone());
    const bar = await screen.findByLabelText("entry.toc");
    mockRootRect(400, 600);

    // 按下 y=100，指针移到 y=400 → 元素中心落在正文中点 300（候选 midY），吸附后 offsetY=0.5；x=40 在左半 → left
    fireEvent.pointerDown(bar, { pointerType: "mouse", button: 0, clientX: 100, clientY: 100 });
    fireEvent.pointerMove(window, { clientX: 140, clientY: 400 });
    fireEvent.pointerUp(window, { clientX: 140, clientY: 400 });

    await waitFor(() => {
      expect(onTocChange).toHaveBeenCalledWith({ side: "left", offsetY: 0.5 });
    });
  });

  it("偏离所有候选超过阈值时不吸附，按实际落点写回 offsetY", async () => {
    const container = makeViewport(articleHtml);
    const onTocChange = vi.fn();
    render(<EntryToc scrollNode={container} entryId="e1" onTocChange={onTocChange} />);

    await waitFor(() => {
      expect(document.querySelector("[data-toc-hover]")).toBeTruthy();
    });
    fireEvent.mouseEnter(hoverZone());
    const bar = await screen.findByLabelText("entry.toc");
    mockRootRect(400, 600);

    // 元素中心落在 180：距候选 66/300/534 均 > SNAP_Y(56) → 不吸附，offsetY=180/600=0.3
    fireEvent.pointerDown(bar, { pointerType: "mouse", button: 0, clientX: 100, clientY: 100 });
    fireEvent.pointerMove(window, { clientX: 140, clientY: 280 });
    fireEvent.pointerUp(window, { clientX: 140, clientY: 280 });

    await waitFor(() => {
      expect(onTocChange).toHaveBeenCalledWith({ side: "left", offsetY: 0.3 });
    });
  });

  it("细条拖动的 ghost 预览框按细条真实尺寸、贴 MARGIN 边绘制", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" />);

    await waitFor(() => {
      expect(document.querySelector("[data-toc-hover]")).toBeTruthy();
    });
    fireEvent.mouseEnter(hoverZone());
    const bar = await screen.findByLabelText("entry.toc");
    mockRootRect(400, 600);

    fireEvent.pointerDown(bar, { pointerType: "mouse", button: 0, clientX: 100, clientY: 100 });
    fireEvent.pointerMove(window, { clientX: 140, clientY: 400 });
    const guides = await waitFor(() => {
      const el = document.querySelector("[data-toc-guides]");
      expect(el).toBeTruthy();
      return el as HTMLElement;
    });
    const spans = guides.querySelectorAll("span");
    // [0] 竖线贴边 GUIDE_INSET=5；[1] 吸附到中点 dragSnapY=300；[2] ghost 按细条热区尺寸 14×112、贴 EDGE_GAP=10、top=300-56=244
    expect((spans[0] as HTMLElement).style.left).toBe("5px");
    expect((spans[1] as HTMLElement).style.top).toBe("300px");
    const ghost = spans[2] as HTMLElement;
    expect(ghost.style.width).toBe("14px");
    expect(ghost.style.height).toBe("112px");
    expect(ghost.style.left).toBe("10px");
    expect(ghost.style.top).toBe("244px");
  });

  it("点标题会滚动正文容器到该标题", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" tocDefaultExpanded />);

    const button = await screen.findByText("1.1 小节");
    fireEvent.click(button);

    expect(container.scrollTo).toHaveBeenCalledTimes(1);
    expect(container.scrollTo).toHaveBeenCalledWith({
      top: expect.any(Number),
      behavior: "smooth",
    });
  });

  it("会给标题补 id 与滚动留白，跳转有落点", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" />);

    await waitFor(() => {
      expect(container.querySelectorAll(".prose h2[id]").length).toBe(1);
    });

    const heading = container.querySelector<HTMLElement>(".prose h2");
    expect(heading?.id).toBeTruthy();
    expect(heading?.style.scrollMarginTop).toBe("72px");
  });

  it("移动端抽屉贴边方向跟随 tocSide（左）", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" isMobile tocSide="left" />);

    const trigger = await screen.findByLabelText("entry.toc");
    fireEvent.click(trigger);

    const dialog = await screen.findByRole("dialog");
    expect(dialog.className).toContain("left-0");
    expect(dialog.className).not.toContain("right-0");
  });

  it("移动端抽屉默认贴右边", async () => {
    const container = makeViewport(articleHtml);
    render(<EntryToc scrollNode={container} entryId="e1" isMobile />);

    const trigger = await screen.findByLabelText("entry.toc");
    fireEvent.click(trigger);

    const dialog = await screen.findByRole("dialog");
    expect(dialog.className).toContain("right-0");
  });

  it("移动端长按约 300ms 抓起竖轨，拖动松手写回 onTocChange(side, offsetY)", async () => {
    const container = makeViewport(articleHtml);
    const onTocChange = vi.fn();
    render(
      <EntryToc scrollNode={container} entryId="e1" isMobile onTocChange={onTocChange} />,
    );

    const trigger = await screen.findByLabelText("entry.toc");
    fireEvent.pointerDown(trigger, {
      pointerId: 1,
      pointerType: "touch",
      clientX: 300,
      clientY: 400,
    });

    // 到长按阈值前单击不应触发拖动
    expect(onTocChange).not.toHaveBeenCalled();

    await waitFor(
      () => {
        expect(trigger.className).toContain("scale-110");
      },
      { timeout: 1000 },
    );

    fireEvent.pointerMove(window, { pointerId: 1, clientX: 20, clientY: 300 });
    fireEvent.pointerUp(window, { pointerId: 1, clientX: 20, clientY: 300 });

    expect(onTocChange).toHaveBeenCalledTimes(1);
    const payload = onTocChange.mock.calls[0]?.[0] as {
      side: string;
      offsetY: number;
    };
    expect(payload.side).toBe("left");
    expect(payload.offsetY).toBeCloseTo(300 / window.innerHeight, 5);
    // 松手后回到静态竖轨态
    await waitFor(() => {
      expect(trigger.className).not.toContain("scale-110");
    });
  });

  it("移动端短按（未到长按阈值）不写回位置，仍打开抽屉", async () => {
    const container = makeViewport(articleHtml);
    const onTocChange = vi.fn();
    render(
      <EntryToc scrollNode={container} entryId="e1" isMobile onTocChange={onTocChange} />,
    );

    const trigger = await screen.findByLabelText("entry.toc");
    fireEvent.pointerDown(trigger, {
      pointerId: 2,
      pointerType: "touch",
      clientX: 300,
      clientY: 400,
    });
    fireEvent.pointerUp(window, { pointerId: 2, clientX: 300, clientY: 400 });
    fireEvent.click(trigger);

    expect(onTocChange).not.toHaveBeenCalled();
    expect(await screen.findByRole("dialog")).toBeTruthy();
  });
});
