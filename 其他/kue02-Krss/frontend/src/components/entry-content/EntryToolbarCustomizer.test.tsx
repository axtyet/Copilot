import { useState } from "react";
import {
  cleanup,
  fireEvent,
  render,
  screen,
  within,
} from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { defaultEntryToolbar, type EntryToolbarItem } from "@/lib/entry-toolbar";

const ui = vi.hoisted(() => ({
  stored: undefined as EntryToolbarItem[] | undefined,
  setEntryToolbar: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) =>
    key === "entryToolbar" ? ui.stored : undefined,
  useUISettingActions: () => ({ setEntryToolbar: ui.setEntryToolbar }),
}));

import {
  CustomEntryToolbarDialog,
  EntryToolbarCustomizer,
} from "@/components/entry-content/EntryToolbarCustomizer";

function idsIn(placement: "toolbar" | "more" | "hidden") {
  const zone = screen.getByTestId(`entry-toolbar-dropzone-${placement}`);
  return Array.from(zone.querySelectorAll("[data-toolbar-tile]")).map((el) =>
    el.getAttribute("data-toolbar-tile"),
  );
}

/** 受控编辑器：把 onChange 写回本地草稿，模拟弹层里的真实编辑。 */
function ControlledCustomizer({
  initial,
}: {
  initial?: EntryToolbarItem[];
}) {
  const [items, setItems] = useState<EntryToolbarItem[]>(
    initial ?? defaultEntryToolbar(),
  );
  return (
    <EntryToolbarCustomizer
      items={items}
      onChange={(next) => {
        ui.setEntryToolbar(next);
        setItems(next);
      }}
    />
  );
}

describe("EntryToolbarCustomizer 三行直接拖拽", () => {
  beforeEach(() => {
    ui.stored = undefined;
    ui.setEntryToolbar.mockClear();
  });

  afterEach(() => cleanup());

  it("渲染工具栏 / 收起 / 隐藏三行，12 项按默认去向放好", () => {
    render(<ControlledCustomizer />);
    expect(screen.getByTestId("entry-toolbar-group-toolbar")).toBeTruthy();
    expect(screen.getByTestId("entry-toolbar-group-more")).toBeTruthy();
    expect(screen.getByTestId("entry-toolbar-group-hidden")).toBeTruthy();
    expect(screen.getByTestId("entry-toolbar-count-toolbar").textContent).toBe("10");
    expect(screen.getByTestId("entry-toolbar-count-more").textContent).toBe("2");
    expect(screen.getByTestId("entry-toolbar-count-hidden").textContent).toBe("0");
    expect(idsIn("toolbar")).toEqual([
      "star",
      "read",
      "summary",
      "quality",
      "similar",
      "translate",
      "originalsite",
      "readable",
      "openexternal",
      "share",
    ]);
    expect(idsIn("more")).toEqual(["speak", "appearance"]);
    expect(idsIn("hidden")).toEqual([]);
    expect(
      within(screen.getByTestId("entry-toolbar-dropzone-hidden")).getByText(
        "appearance_reading.entry_toolbar_empty",
      ),
    ).toBeTruthy();
  });

  it("关闭按钮在右上角（恢复默认右侧），没有改动时直接关闭、不弹保存确认", () => {
    const onOpenChange = vi.fn();
    render(<CustomEntryToolbarDialog open onOpenChange={onOpenChange} />);
    const close = screen.getByTestId("entry-toolbar-close");
    const reset = screen.getByTestId("entry-toolbar-reset");
    const title = screen.getByText("appearance_reading.entry_toolbar_title");
    expect(
      title.compareDocumentPosition(close) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      reset.compareDocumentPosition(close) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(close.getAttribute("aria-label")).toBe("actions.close");
    fireEvent.click(close);
    expect(onOpenChange).toHaveBeenCalledWith(false);
    expect(screen.queryByTestId("entry-toolbar-save-dialog")).toBeNull();
  });

  it("恢复默认在标题右上角，只改草稿；关闭时先问保存，保存后才写回", () => {
    ui.stored = defaultEntryToolbar().map((item) => ({
      ...item,
      placement: "hidden",
    }));
    const onOpenChange = vi.fn();
    render(<CustomEntryToolbarDialog open onOpenChange={onOpenChange} />);
    const reset = screen.getByTestId("entry-toolbar-reset");
    expect(reset.textContent).toContain(
      "appearance_reading.entry_toolbar_reset",
    );
    fireEvent.click(reset);
    expect(ui.setEntryToolbar).not.toHaveBeenCalled();
    expect(idsIn("toolbar")).toHaveLength(10);

    fireEvent.click(screen.getByTestId("entry-toolbar-close"));
    expect(screen.getByTestId("entry-toolbar-save-dialog")).toBeTruthy();
    expect(onOpenChange).not.toHaveBeenCalledWith(false);

    fireEvent.click(screen.getByTestId("entry-toolbar-save"));
    expect(ui.setEntryToolbar).toHaveBeenCalledWith(defaultEntryToolbar());
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it("有改动时关闭询问：取消回到编辑，不保存则丢弃且不写回", () => {
    ui.stored = defaultEntryToolbar();
    const onOpenChange = vi.fn();
    render(<CustomEntryToolbarDialog open onOpenChange={onOpenChange} />);
    const star = screen.getByTestId("entry-toolbar-item-star");
    fireEvent.keyDown(star, { key: "ArrowRight" });
    fireEvent.click(screen.getByTestId("entry-toolbar-close"));
    expect(screen.getByTestId("entry-toolbar-save-dialog")).toBeTruthy();

    fireEvent.click(screen.getByTestId("entry-toolbar-cancel"));
    expect(screen.queryByTestId("entry-toolbar-save-dialog")).toBeNull();
    expect(onOpenChange).not.toHaveBeenCalledWith(false);

    fireEvent.click(screen.getByTestId("entry-toolbar-close"));
    fireEvent.click(screen.getByTestId("entry-toolbar-discard"));
    expect(ui.setEntryToolbar).not.toHaveBeenCalled();
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it("键盘左右键 / 上下键也能重排与换行（不依赖指针）", () => {
    render(<ControlledCustomizer />);
    const star = screen.getByTestId("entry-toolbar-item-star");
    fireEvent.keyDown(star, { key: "ArrowRight" });
    expect(ui.setEntryToolbar).toHaveBeenCalled();
    const afterRight = ui.setEntryToolbar.mock.calls.at(-1)?.[0] as EntryToolbarItem[];
    expect(
      afterRight
        .filter((item) => item.placement === "toolbar")
        .map((item) => item.id)
        .slice(0, 3),
    ).toEqual(["read", "star", "summary"]);

    fireEvent.keyDown(star, { key: "ArrowDown" });
    const afterDown = ui.setEntryToolbar.mock.calls.at(-1)?.[0] as EntryToolbarItem[];
    expect(afterDown.find((item) => item.id === "star")?.placement).toBe("more");
  });

  it("直接拖拽图标跨行：把星标从工具栏拖到隐藏行", () => {
    render(<ControlledCustomizer />);
    const toolbarZone = screen.getByTestId("entry-toolbar-dropzone-toolbar");
    const moreZone = screen.getByTestId("entry-toolbar-dropzone-more");
    const hiddenZone = screen.getByTestId("entry-toolbar-dropzone-hidden");
    const rect = (top: number, height: number) => ({
      top,
      bottom: top + height,
      left: 0,
      right: 400,
      width: 400,
      height,
      x: 0,
      y: top,
      toJSON: () => ({}),
    });
    toolbarZone.getBoundingClientRect = () => rect(0, 150);
    moreZone.getBoundingClientRect = () => rect(160, 100);
    hiddenZone.getBoundingClientRect = () => rect(270, 100);

    const star = screen.getByTestId("entry-toolbar-item-star");
    fireEvent.pointerDown(star, {
      pointerId: 1,
      pointerType: "mouse",
      button: 0,
      clientX: 30,
      clientY: 30,
    });
    fireEvent.pointerMove(star, {
      pointerId: 1,
      pointerType: "mouse",
      clientX: 30,
      clientY: 300,
    });
    expect(screen.getByTestId("entry-toolbar-drag-ghost")).toBeTruthy();
    fireEvent.pointerUp(window, {
      pointerId: 1,
      pointerType: "mouse",
      clientX: 30,
      clientY: 300,
    });
    const moved = ui.setEntryToolbar.mock.calls.at(-1)?.[0] as EntryToolbarItem[];
    expect(moved.find((item) => item.id === "star")?.placement).toBe("hidden");
    expect(idsIn("hidden")).toEqual(["star"]);
    expect(screen.queryByTestId("entry-toolbar-drag-ghost")).toBeNull();
  });

  it("弹层标题旁用问号收纳拖动说明，不再内联说明段落", () => {
    render(<CustomEntryToolbarDialog open onOpenChange={vi.fn()} />);
    expect(
      screen.getByText("appearance_reading.entry_toolbar_title"),
    ).toBeTruthy();
    expect(
      screen.getByRole("button", { name: "common.more_info" }),
    ).toBeTruthy();
    expect(
      screen.queryByText("appearance_reading.entry_toolbar_description"),
    ).toBeNull();
    expect(screen.getByTestId("entry-toolbar-customizer")).toBeTruthy();
  });
});