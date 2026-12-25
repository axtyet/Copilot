import { useState } from "react";
import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { Select, type SelectSection } from "./select";

/**
 * 这一层是真组件测试（不 mock HeroUI）：`ReadingAppearanceEditor` 那边把 Select mock 成按钮列表，
 * 分组渲染、空串哨兵、选中回写这些**只有真组件才会出错**的部分覆盖不到。
 *
 * 未覆盖「多选 + sections」：react-aria 的 ListBox 在 jsdom 里点选项只改 aria-selected、
 * 不触发 onSelectionChange（真浏览器正常，e2e 已实测），写出来是假绿用例，故不写。
 */

const sections: SelectSection[] = [
  {
    label: "标题层级",
    options: [
      { value: "title", label: "标题" },
      { value: "h2", label: "二级标题" },
    ],
  },
  {
    label: "行内",
    options: [
      { value: "", label: "跟随主题" },
      { value: "link", label: "链接" },
    ],
  },
];

function Harness({
  initial = "title",
  onValue,
}: {
  initial?: string;
  onValue?: (value: string) => void;
}) {
  const [value, setValue] = useState(initial);
  return (
    <>
      <span data-testid="value">{value === "" ? "<empty>" : value}</span>
      <Select
        ariaLabel="角色"
        value={value}
        sections={sections}
        onChange={(next) => {
          setValue(next);
          onValue?.(next);
        }}
      />
    </>
  );
}

async function open(ariaLabel: string) {
  // HeroUI 的 Trigger 是个 button；react-aria 在 jsdom 里对 pointerdown 才会开弹层
  // 可访问名 = `aria-labelledby` 拼出来的「当前值 + aria-label」（如「标题 角色」），所以用正则匹配
  const trigger = screen.getByRole("button", { name: new RegExp(ariaLabel) });
  fireEvent.pointerDown(trigger, { pointerType: "mouse", button: 0 });
  fireEvent.mouseDown(trigger, { button: 0 });
  fireEvent.click(trigger);
  return trigger;
}

describe("Select", () => {
  it("sections 渲染分组标题，点选项回写 value", async () => {
    const seen: string[] = [];
    render(<Harness onValue={(v) => seen.push(v)} />);
    await open("角色");

    // 两个组标题都要出现（ListBox.Section 的 Header）
    expect(await screen.findByText("标题层级")).toBeTruthy();
    expect(screen.getByText("行内")).toBeTruthy();

    fireEvent.click(await screen.findByRole("option", { name: "二级标题" }));

    expect(seen).toEqual(["h2"]);
    expect(screen.getByTestId("value").textContent).toBe("h2");
  });

  it("sections 分支下 value === '' 也能选中「跟随主题」并原样回写空串", async () => {
    const seen: string[] = [];
    render(<Harness initial="" onValue={(v) => seen.push(v)} />);
    // 空串走哨兵 key，触发器上应显示选项名而不是 placeholder
    expect(screen.getByTestId("value").textContent).toBe("<empty>");

    await open("角色");
    fireEvent.click(await screen.findByRole("option", { name: "链接" }));
    expect(seen).toEqual(["link"]);

    await open("角色");
    fireEvent.click(await screen.findByRole("option", { name: "跟随主题" }));
    // 哨兵 key 必须被换回 ""，调用方拿到的仍是空串契约
    expect(seen).toEqual(["link", ""]);
    expect(screen.getByTestId("value").textContent).toBe("<empty>");
  });

  it("选项带 icon 时，触发器当前值和下拉项都显示图标", async () => {
    render(
      <Select
        ariaLabel="内容形态"
        value="video"
        options={[
          {
            value: "video",
            label: "视频",
            icon: <svg data-testid="kind-icon" />,
          },
          { value: "article", label: "文章", icon: <svg data-testid="kind-icon" /> },
        ]}
        onChange={() => {}}
      />,
    );
    // 触发器上的当前值带图标
    expect(screen.getAllByTestId("kind-icon")).toHaveLength(1);
    await open("内容形态");
    // 展开后两个选项各有一个图标
    expect(await screen.findAllByTestId("kind-icon")).toHaveLength(3);
    expect(screen.getByRole("option", { name: "文章" })).toBeTruthy();
  });

  it("平铺 options 照旧可用（老调用方不回归）", async () => {
    const seen: string[] = [];
    render(
      <Select
        ariaLabel="传输"
        value="rss"
        options={[
          { value: "rss", label: "RSS" },
          { value: "sse", label: "SSE", disabled: true },
        ]}
        onChange={(v) => seen.push(v)}
      />,
    );
    await open("传输");
    expect(await screen.findByRole("option", { name: "RSS" })).toBeTruthy();
    expect(screen.queryByText("标题层级")).toBeNull();
  });
});
