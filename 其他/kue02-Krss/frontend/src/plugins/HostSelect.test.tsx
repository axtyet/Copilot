import { useState } from "react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { HostSelect } from "./HostSelect";

const OPTIONS = [
  { value: "1", label: "少数派" },
  { value: "2", label: "V2EX" },
];

function MultiHarness({ onValuesChange }: { onValuesChange: (values: string[]) => void }) {
  const [values, setValues] = useState<string[]>([]);
  return (
    <HostSelect
      ariaLabel="按订阅分享"
      multiple
      values={values}
      onValuesChange={(next) => {
        setValues(next);
        onValuesChange(next);
      }}
      options={OPTIONS}
      placeholder="可多选订阅"
      renderTrigger={(selected) =>
        selected.length > 0 ? <span>已选 {selected.length} 项</span> : ""
      }
    />
  );
}

function press(element: Element) {
  fireEvent.mouseDown(element);
  fireEvent.mouseUp(element);
  fireEvent.click(element);
}

afterEach(() => cleanup());

describe("HostSelect · 宿主声明式下拉（HeroUI 控件组合，零原生 select）", () => {
  it("单选：分组标题 + 选项选中 + 回调；DOM 里无原生 <select>", async () => {
    const onChange = vi.fn();
    const { container } = render(
      <HostSelect
        ariaLabel="分享目标"
        value=""
        onChange={onChange}
        placeholder="请选择分享目标"
        sections={[
          {
            id: "views",
            label: "内容视图",
            options: [{ value: "view:article", label: "文章视图" }],
          },
          {
            id: "folders",
            label: "订阅文件夹",
            options: [
              { value: "folder:7", label: "技术", depth: 0 },
              { value: "folder:8", label: "阅读", depth: 1 },
            ],
          },
        ]}
      />,
    );
    expect(container.querySelectorAll("select")).toHaveLength(0);
    const trigger = screen.getByRole("button", { name: "分享目标" });
    expect(trigger.textContent).toContain("请选择分享目标");
    expect(trigger.getAttribute("aria-expanded")).toBe("false");

    press(trigger);
    expect(await screen.findByText("内容视图")).toBeTruthy();
    expect(screen.getByText("订阅文件夹")).toBeTruthy();
    expect(screen.getByRole("listbox")).toBeTruthy();

    const option = screen.getByRole("option", { name: /阅读/ });
    press(option);
    await waitFor(() => expect(onChange).toHaveBeenCalledWith("folder:8"));
    expect(trigger.getAttribute("aria-expanded")).toBe("false");
  });

  it("多选：逐项切换、回传 string[]、已选数量由触发区展示", async () => {
    const onValuesChange = vi.fn();
    const { container } = render(<MultiHarness onValuesChange={onValuesChange} />);
    expect(container.querySelectorAll("select")).toHaveLength(0);
    const trigger = screen.getByRole("button", { name: "按订阅分享" });
    press(trigger);
    press(await screen.findByRole("option", { name: /V2EX/ }));
    await waitFor(() => expect(onValuesChange).toHaveBeenLastCalledWith(["2"]));
    // 多选不自动关闭弹层
    expect(trigger.getAttribute("aria-expanded")).toBe("true");
    expect(trigger.textContent).toContain("已选 1 项");

    press(screen.getByRole("option", { name: /少数派/ }));
    await waitFor(() => expect(onValuesChange).toHaveBeenLastCalledWith(["2", "1"]));
    expect(trigger.textContent).toContain("已选 2 项");

    // 再点一次取消选择
    press(screen.getByRole("option", { name: /V2EX/ }));
    await waitFor(() => expect(onValuesChange).toHaveBeenLastCalledWith(["1"]));
    expect(trigger.textContent).toContain("已选 1 项");
  });

  it("禁用态不展开；多选无匹配占位项不可选", async () => {
    const { container, rerender } = render(
      <HostSelect ariaLabel="有效期" value="30" disabled onChange={() => {}} options={[{ value: "30", label: "30 天" }]} />,
    );
    const trigger = screen.getByRole("button", { name: "有效期" });
    expect(trigger.hasAttribute("disabled") || trigger.getAttribute("aria-disabled") === "true").toBe(true);
    press(trigger);
    expect(screen.queryByRole("listbox")).toBeNull();

    rerender(
      <HostSelect
        ariaLabel="按订阅分享"
        multiple
        values={[]}
        options={[{ value: "__none__", label: "没有匹配的订阅", disabled: true }]}
        placeholder="可多选订阅"
      />,
    );
    press(screen.getByRole("button", { name: "按订阅分享" }));
    const placeholder = await screen.findByRole("option", { name: /没有匹配的订阅/ });
    expect(placeholder.getAttribute("aria-disabled")).toBe("true");
    expect(container.querySelectorAll("select")).toHaveLength(0);
  });
});
