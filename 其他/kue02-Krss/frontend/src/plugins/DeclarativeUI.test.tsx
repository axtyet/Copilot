import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import type { FormSpec } from "./declarative";
import { DeclarativeFields } from "./DeclarativeUI";
import { useDeclarativeForm } from "./useDeclarativeForm";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) =>
      options && "count" in options ? `${key}:${String(options.count)}` : key,
    i18n: { language: "zh" },
  }),
}));

vi.mock("@/stores/toast-store", () => ({
  copyToClipboard: vi.fn().mockResolvedValue(true),
  showToast: vi.fn(),
}));

const SPEC: FormSpec = {
  title: "新建分享",
  fields: [
    {
      key: "target",
      type: "select",
      label: "分享目标",
      exclusiveGroup: "target",
      defaultValue: "",
      sections: [
        { id: "views", label: "内容视图", options: [{ value: "view:article", label: "文章视图" }] },
        { id: "folders", label: "订阅文件夹", options: [{ value: "folder:7", label: "技术" }] },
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
        { value: "1", label: "少数派" },
        { value: "2", label: "V2EX" },
      ],
    },
    { key: "webEnabled", type: "switch", label: "开放网页版", defaultValue: true },
  ],
  submit: { action: "createLink" },
};

function Harness() {
  const state = useDeclarativeForm(SPEC);
  return (
    <>
      <DeclarativeFields
        fields={SPEC.fields}
        values={state.values}
        fieldErrors={state.fieldErrors}
        invalid={state.invalid}
        resolve={(value) => (typeof value === "string" ? value : "")}
        onChange={state.changeField}
      />
      <output data-testid="values">{JSON.stringify(state.values)}</output>
    </>
  );
}

function press(element: Element) {
  fireEvent.mouseDown(element);
  fireEvent.mouseUp(element);
  fireEvent.click(element);
}

afterEach(() => cleanup());

describe("DeclarativeFields · 宿主表单控件", () => {
  it("目标与订阅互斥：先选文件夹再选订阅会清空目标；反向亦然；多选搜索保留已选项", async () => {
    const { container } = render(<Harness />);
    expect(container.querySelectorAll("select")).toHaveLength(0);
    const values = () => JSON.parse(screen.getByTestId("values").textContent ?? "{}");
    expect(values()).toMatchObject({ target: "", feeds: [], webEnabled: true });

    // 选目标：文件夹「技术」
    press(screen.getByRole("button", { name: "分享目标" }));
    press(await screen.findByRole("option", { name: /技术/ }));
    await waitFor(() => expect(values().target).toBe("folder:7"));

    // 选订阅：搜索 V2 过滤掉少数派
    const feedsTrigger = container.querySelector(
      'button[aria-label="或按订阅分享"]',
    ) as HTMLButtonElement;
    expect(feedsTrigger).not.toBeNull();
    press(feedsTrigger);
    // 搜索框放在宿主弹层内部（HeroUI Select 式弹层），打开多选后即可直接输入过滤
    const search = (await screen.findByLabelText(
      "plugin_area.form.search_placeholder",
    )) as HTMLInputElement;
    fireEvent.change(search, { target: { value: "V2" } });
    expect(await screen.findByRole("option", { name: /V2EX/ })).toBeTruthy();
    expect(screen.queryByRole("option", { name: /少数派/ })).toBeNull();
    press(screen.getByRole("option", { name: /V2EX/ }));
    await waitFor(() => {
      expect(values().target).toBe("");
      expect(values().feeds).toEqual(["2"]);
    });
    expect(feedsTrigger.textContent).toContain("plugin_area.form.selected_count:1");

    // 搜索清空后仍能继续选已选中的项；再选目标会清空订阅
    fireEvent.change(search, { target: { value: "" } });
    press(await screen.findByRole("option", { name: /少数派/ }));
    await waitFor(() => expect(values().feeds).toEqual(["2", "1"]));
    press(container.querySelector('button[aria-label="分享目标"]') as HTMLButtonElement);
    press(await screen.findByRole("option", { name: /文章视图/ }));
    await waitFor(() => {
      expect(values().target).toBe("view:article");
      expect(values().feeds).toEqual([]);
    });
    expect(container.querySelectorAll("select")).toHaveLength(0);
  });

  it("switch 走 HeroSwitch：点击切换布尔值", async () => {
    render(<Harness />);
    const values = () => JSON.parse(screen.getByTestId("values").textContent ?? "{}");
    const toggle = screen.getByRole("switch", { name: "开放网页版" });
    fireEvent.click(toggle);
    await waitFor(() => expect(values().webEnabled).toBe(false));
    fireEvent.click(toggle);
    await waitFor(() => expect(values().webEnabled).toBe(true));
  });
});
