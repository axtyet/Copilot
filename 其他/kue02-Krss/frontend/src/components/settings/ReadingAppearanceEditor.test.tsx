import { fireEvent, render, screen, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";

const setUISetting = vi.hoisted(() => vi.fn());

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@/hooks/useUISettings", async () => {
  const { useSyncExternalStore } = await import("react");
  const initial = () => ({
    readingStyle: {},
    entryFontFamily: "",
    entryFontSize: 16,
    entryLineHeight: 1.8,
    entryFontWeight: 400,
    entryFontColor: "",
    entryBoldFontColor: "",
    showLineNumbers: true,
  });
  // 有状态的小 store：setUISetting 之后要真的能重渲染，否则「全部恢复默认」的可用态无法断言。
  let store: Record<string, unknown> = initial();
  const listeners = new Set<() => void>();
  const subscribe = (fn: () => void) => {
    listeners.add(fn);
    return () => {
      listeners.delete(fn);
    };
  };
  return {
    __resetUIStore: () => {
      store = initial();
      listeners.forEach((fn) => fn());
    },
    __setUIKey: (key: string, value: unknown) => {
      store = { ...store, [key]: value };
      listeners.forEach((fn) => fn());
    },
    useUISettingKey: (key: string) =>
      useSyncExternalStore(
        subscribe,
        () => store[key],
        () => store[key],
      ),
    setUISetting: (key: string, value: unknown) => {
      setUISetting(key, value);
      store = { ...store, [key]: value };
      listeners.forEach((fn) => fn());
    },
    useUISettingActions: () => ({
      setShowLineNumbers: (value: boolean) => {
        setUISetting("showLineNumbers", value);
        store = { ...store, showLineNumbers: value };
        listeners.forEach((fn) => fn());
      },
    }),
  };
});

vi.mock("@/hooks/useLocalFonts", () => ({
  useLocalFonts: () => [],
}));

vi.mock("@/components/ui/segmented-control", () => ({
  SegmentedControl: ({
    value,
    onValueChange,
    options,
  }: {
    value: string;
    onValueChange: (v: string) => void;
    options: { value: string; label: string }[];
  }) => (
    <div data-value={value}>
      {options.map((option) => (
        <button
          key={option.value}
          type="button"
          data-testid={`seg-${option.value}`}
          onClick={() => onValueChange(option.value)}
        >
          {option.value}
        </button>
      ))}
    </div>
  ),
}));

vi.mock("@/components/ui/select", () => ({
  Select: ({
    value,
    onChange,
    options,
    sections,
    ariaLabel,
  }: {
    value: string;
    onChange: (v: string) => void;
    options?: { value: string; label: string }[];
    sections?: { label: string; options: { value: string; label: string }[] }[];
    ariaLabel?: string;
  }) => {
    // 分组按原结构渲染（不拍平），这样用例才能断言「某个角色确实落在它那一组里」。
    const renderOption = (option: { value: string; label: string }) => (
      <button key={option.value} type="button" onClick={() => onChange(option.value)}>
        {option.label}
      </button>
    );
    if (sections) {
      return (
        <div data-value={value} data-label={ariaLabel}>
          {sections.map((section) => (
            <div key={section.label} data-testid={`select-group-${section.label}`}>
              <span>{section.label}</span>
              {section.options.map(renderOption)}
            </div>
          ))}
        </div>
      );
    }
    return (
      <div data-value={value} data-label={ariaLabel}>
        {(options ?? []).map(renderOption)}
      </div>
    );
  },
}));

vi.mock("@/components/settings/tabs/EntryColorPicker", () => ({
  EntryColorPicker: ({ onChange }: { onChange: (hex: string) => void }) => (
    <button type="button" data-testid="color-picker" onClick={() => onChange("#ff0000")}>
      color
    </button>
  ),
}));

import { ReadingAppearanceEditor } from "@/components/settings/ReadingAppearanceEditor";
import * as uiSettingsModule from "@/hooks/useUISettings";

// 这个导出只存在于上面的 vi.mock 工厂里，真实模块没有，所以按测试专用形状断言一下。
const { __resetUIStore, __setUIKey } = uiSettingsModule as unknown as {
  __resetUIStore: () => void;
  __setUIKey: (key: string, value: unknown) => void;
};

describe("ReadingAppearanceEditor", () => {
  beforeEach(() => {
    setUISetting.mockClear();
    __resetUIStore();
  });

  it("渲染可点击预览与角色按钮，切到引用后可选斜体并写入 readingStyle", () => {
    render(<ReadingAppearanceEditor showSample />);

    // 预览存在
    expect(screen.getByText("示例标题：正文外观实时预览")).toBeTruthy();

    // 默认 body 角色有「字体」属性标签
    expect(
      screen.getByText("appearance_reading.role_prop_fontFamily"),
    ).toBeTruthy();

    // 切到「引用」角色（角色按钮的 label 即 i18n key）
    fireEvent.click(screen.getByText("appearance_reading.role_quote"));

    // 引用角色暴露「字体样式」属性
    expect(
      screen.getByText("appearance_reading.role_prop_fontStyle"),
    ).toBeTruthy();

    // 选斜体
    fireEvent.click(screen.getByTestId("seg-italic"));
    expect(setUISetting).toHaveBeenCalledWith("readingStyle", {
      quote: { fontStyle: "italic" },
    });
  });

  it("角色下拉按 4 组覆盖全部 13 个角色，且每个角色落在自己的组里", () => {
    render(<ReadingAppearanceEditor showSample />);
    const expected: Record<string, string[]> = {
      headings: ["title", "h2", "h3", "h4", "headingSmall"],
      paragraphs: ["body", "meta"],
      blocks: ["quote", "code", "table", "image"],
      inline: ["link", "strong"],
    };
    const seen = new Set<string>();
    for (const [group, roles] of Object.entries(expected)) {
      const groupNode = screen.getByTestId(
        `select-group-appearance_reading.role_group_${group}`,
      );
      for (const role of roles) {
        // 组标题也在组容器里，所以限定查 button
        const option = within(groupNode).getByRole("button", {
          name: `appearance_reading.role_${role}`,
        });
        expect(option).toBeTruthy();
        seen.add(role);
      }
    }
    // 13 个角色一个不多一个不少，且没有落单到组外的
    expect(seen.size).toBe(13);
    const rendered = screen
      .getAllByRole("button")
      .map((button) => button.textContent ?? "")
      .filter((label) => label.startsWith("appearance_reading.role_") && label !== "appearance_reading.role_reset");
    expect(rendered).toHaveLength(13);
  });

  it("代码块行号收进「代码」角色面板，切到其他角色不显示", () => {
    render(<ReadingAppearanceEditor showSample />);
    expect(screen.queryByText("appearance_reading.code_line_numbers")).toBeNull();

    fireEvent.click(screen.getByText("appearance_reading.role_code"));
    const label = screen.getByText("appearance_reading.code_line_numbers");
    expect(label).toBeTruthy();
    const row = label.closest("div.flex") as HTMLElement;
    expect(
      within(row).getByTestId("seg-on").parentElement?.getAttribute("data-value"),
    ).toBe("on");
    // 左侧样例预览的代码块同步显示行号标记（CSS 计数器按 data-line-numbers 画行号）
    const previewPre = document.querySelector(
      '.reading-role-preview pre',
    ) as HTMLElement;
    expect(previewPre.getAttribute("data-line-numbers")).toBe("true");
    fireEvent.click(within(row).getByTestId("seg-off"));
    expect(setUISetting).toHaveBeenCalledWith("showLineNumbers", false);
    expect(previewPre.getAttribute("data-line-numbers")).toBeNull();

    fireEvent.click(screen.getByText("appearance_reading.role_quote"));
    expect(screen.queryByText("appearance_reading.code_line_numbers")).toBeNull();
  });

  it("没有任何覆盖时不显示任何恢复默认按钮", () => {
    render(<ReadingAppearanceEditor showSample />);
    expect(screen.queryByLabelText("appearance_reading.role_reset_all")).toBeNull();
    expect(screen.queryByText("appearance_reading.role_reset")).toBeNull();
    expect(screen.queryByLabelText("appearance_reading.role_reset")).toBeNull();
  });

  it("修改后才出现对应重置按钮；未改的字体子值不显示重置", () => {
    render(<ReadingAppearanceEditor showSample />);
    // 默认同一字体模式：字体下拉 + 「分别设置」切换可控
    expect(screen.getByTestId("seg-same")).toBeTruthy();
    expect(screen.getByTestId("seg-split")).toBeTruthy();
    // 切到分别设置：中文/英文两个字体下拉出现，均未修改时不显示重置 icon
    fireEvent.click(screen.getByTestId("seg-split"));
    expect(setUISetting).toHaveBeenCalledWith("readingStyle", {
      body: { fontFamilyCjk: "" },
    });
    expect(screen.getByText("appearance_reading.role_font_chinese")).toBeTruthy();
    expect(screen.getByText("appearance_reading.role_font_english")).toBeTruthy();
    expect(screen.queryByLabelText("appearance_reading.role_reset")).toBeNull();
    // 底部角色级「恢复默认」只在有覆盖后出现
    expect(screen.getByText("appearance_reading.role_reset")).toBeTruthy();

    // 只改中文字体：只有中文那项出现单独重置 icon
    const zhSelect = document.querySelector(
      '[data-label="appearance_reading.role_font_chinese"]',
    ) as HTMLElement;
    fireEvent.click(within(zhSelect).getByText("reading_font.serif"));
    expect(setUISetting).toHaveBeenCalledWith("readingStyle", {
      body: { fontFamilyCjk: "serif" },
    });
    expect(screen.getAllByLabelText("appearance_reading.role_reset")).toHaveLength(1);
  });

  it("同一字体模式选择一个字体写入英文主字体，重置只在修改后出现", () => {
    render(<ReadingAppearanceEditor showSample />);
    const fontSelect = document.querySelector(
      '[data-value=""][data-label="appearance_reading.role_prop_fontFamily"]',
    ) as HTMLElement;
    fireEvent.click(within(fontSelect).getByText("reading_font.serif"));
    expect(setUISetting).toHaveBeenCalledWith("entryFontFamily", "serif");
    expect(screen.getAllByLabelText("appearance_reading.role_reset")).toHaveLength(1);
    fireEvent.click(screen.getByLabelText("appearance_reading.role_reset"));
    expect(setUISetting).toHaveBeenCalledWith("entryFontFamily", "");
  });

  it("标题角色分别设置中英字体时原子写入两个字段", () => {
    render(<ReadingAppearanceEditor showSample />);
    fireEvent.click(screen.getByText("appearance_reading.role_title"));
    fireEvent.click(screen.getByTestId("seg-split"));
    expect(setUISetting).toHaveBeenCalledWith("readingStyle", {
      title: { fontFamilyCjk: "" },
    });
    // 中文字体选衬线
    const zhSelect = document.querySelector(
      '[data-label="appearance_reading.role_font_chinese"]',
    ) as HTMLElement;
    fireEvent.click(within(zhSelect).getByText("reading_font.serif"));
    expect(setUISetting).toHaveBeenLastCalledWith("readingStyle", {
      title: { fontFamilyCjk: "serif" },
    });
    // 英文字体也选衬线：两个字段同时保留
    const enSelect = document.querySelector(
      '[data-label="appearance_reading.role_font_english"]',
    ) as HTMLElement;
    fireEvent.click(within(enSelect).getByText("reading_font.serif"));
    expect(setUISetting).toHaveBeenLastCalledWith("readingStyle", {
      title: { fontFamily: "serif", fontFamilyCjk: "serif" },
    });
  });

  it("「全部恢复默认」确认后清空 readingStyle 并把旧扁平键写回默认", async () => {
    render(<ReadingAppearanceEditor showSample />);

    // 先改一项，让按钮可用（引用角色的斜体）
    fireEvent.click(screen.getByText("appearance_reading.role_quote"));
    fireEvent.click(screen.getByTestId("seg-italic"));
    setUISetting.mockClear();

    const button = screen
      .getByLabelText("appearance_reading.role_reset_all")
      .closest("button") as HTMLButtonElement;
    fireEvent.click(button);

    // 确认弹窗出现后点确认
    fireEvent.click(await screen.findByText("appearance_reading.role_reset_all_confirm"));

    expect(setUISetting).toHaveBeenCalledWith("readingStyle", {});
    expect(setUISetting).toHaveBeenCalledWith("entryFontSize", 16);
    expect(setUISetting).toHaveBeenCalledWith("entryLineHeight", 1.8);
    expect(setUISetting).toHaveBeenCalledWith("entryFontWeight", 400);
    expect(setUISetting).toHaveBeenCalledWith("entryFontFamily", "");
    expect(setUISetting).toHaveBeenCalledWith("entryFontColor", "");
    expect(setUISetting).toHaveBeenCalledWith("entryBoldFontColor", "");
  });

  it("正文修改字号后只显示字号的重置按钮，点击写回默认 16", () => {
    __setUIKey("entryFontSize", 18);
    render(<ReadingAppearanceEditor showSample />);

    const resets = screen.getAllByLabelText("appearance_reading.role_reset");
    expect(resets).toHaveLength(1);
    const reset = resets[0];
    if (!reset) throw new Error("未找到正文字号重置按钮");
    fireEvent.click(reset);
    expect(setUISetting).toHaveBeenCalledWith("entryFontSize", 16);
  });
});
