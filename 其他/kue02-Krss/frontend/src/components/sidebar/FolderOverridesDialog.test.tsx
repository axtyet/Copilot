import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import {
  act,
  render,
  screen,
  cleanup,
  fireEvent,
  within,
  waitFor,
} from "@testing-library/react";
import type { ReactNode } from "react";
import type { Feed } from "@/types/api";
import type { PluginContribution, PluginMeta } from "@/plugins/types";
import { FolderOverridesDialog } from "./FolderOverridesDialog";

// i18n 只做 key 透传，同时记录带参数的调用（用于断言摘要数量）
const {
  mockMutateAsync,
  mockT,
  dialogContentProps,
  mockPluginsState,
  mockFolderPanelContribs,
} = vi.hoisted(() => ({
  mockMutateAsync: vi.fn(),
  mockT: vi.fn((key: string, _params?: Record<string, unknown>) => key),
  dialogContentProps: [] as Array<Record<string, unknown>>,
  mockPluginsState: { current: [] as PluginMeta[] | undefined },
  mockFolderPanelContribs: { current: [] as PluginContribution[] },
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: mockT }),
}));

// 批量覆盖 hook：只关心收到的 payload
vi.mock("@/hooks/useFeeds", () => ({
  useUpdateFeedsOverrides: () => ({ mutateAsync: mockMutateAsync, isPending: false }),
}));

// 插件目录：测试里按需设置 mockPluginsState.current，findPluginById 保留真实实现
vi.mock("@/plugins/usePluginCatalog", async (importOriginal) => {
  const actual =
    await importOriginal<typeof import("@/plugins/usePluginCatalog")>();
  return {
    ...actual,
    usePluginCatalog: () => ({
      data: mockPluginsState.current,
      isLoading: false,
      isError: false,
    }),
  };
});

vi.mock("@/plugins/useContributions", () => ({
  useContributions: (surface: string) =>
    surface === "folder.edit" ? mockFolderPanelContribs.current : [],
}));

vi.mock("@/plugins/DeclarativePanel", () => ({
  PluginDeclarativePanel: (props: {
    plugin: string;
    loadAction: string;
    surface: string;
    selection?: Record<string, unknown>;
  }) => (
    <div
      data-testid={`mock-declarative-panel-${props.loadAction}`}
      data-plugin={props.plugin}
      data-surface={props.surface}
      data-selection={JSON.stringify(props.selection ?? {})}
    />
  ),
}));

// FeedAvatar 只验证 iconPath 是否传下来
vi.mock("@/components/ui/feed-avatar", () => ({
  FeedAvatar: ({ iconPath }: { iconPath?: string }) => (
    <span data-testid={`avatar-${iconPath ?? "none"}`} />
  ),
}));

// Radix Dialog 在 jsdom 里 portal/焦点行为复杂：按 open 渲染并暴露 props 供断言守卫
vi.mock("@/components/ui/dialog", () => ({
  Dialog: ({ open = true, children }: { open?: boolean; children: ReactNode }) =>
    open ? <div>{children}</div> : null,
  DialogContent: (props: Record<string, unknown> & { children?: ReactNode }) => {
    dialogContentProps.push(props);
    return <div>{props.children}</div>;
  },
  DialogTitle: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));

function feed(overrides: Partial<Feed> = {}): Feed {
  return {
    id: "f1",
    folderId: "folder-1",
    title: "订阅一",
    url: "https://example.com/rss",
    type: "article",
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    iconPath: "icon-one.png",
    ...overrides,
  };
}

const defaultFeeds = [
  feed({ id: "f1", title: "订阅一", iconPath: "icon-one.png" }),
  feed({ id: "f2", title: "订阅二", iconPath: "icon-two.png" }),
];

function renderDialog(
  feeds: Feed[] = defaultFeeds,
  onOpenChange = vi.fn(),
  folderId = "folder-1",
) {
  return render(
    <FolderOverridesDialog
      open
      onOpenChange={onOpenChange}
      folderId={folderId}
      folderName="技术"
      feeds={feeds}
    />,
  );
}

function goToSection(label: string) {
  fireEvent.click(screen.getByRole("button", { name: label }));
}

function rowOf(rowLabel: string) {
  const row = screen.getByText(rowLabel).closest("[data-override-row]") as
    | HTMLElement
    | null;
  if (!row) throw new Error(`row not found: ${rowLabel}`);
  return row;
}

function clickOptionInRow(rowLabel: string, optionLabel: string) {
  fireEvent.click(
    within(rowOf(rowLabel)).getByRole("button", { name: optionLabel }),
  );
}

async function openConfirm() {
  fireEvent.click(screen.getByRole("button", { name: "actions.save" }));
  return screen.findByText("feeds.folder_overrides_confirm_title");
}

beforeEach(() => {
  mockMutateAsync.mockReset();
  mockMutateAsync.mockResolvedValue({ total: 1, succeeded: 1, failed: 0 });
  mockT.mockClear();
  dialogContentProps.length = 0;
  mockPluginsState.current = [];
  mockFolderPanelContribs.current = [];
});

afterEach(() => {
  cleanup();
});

describe("FolderOverridesDialog", () => {
  it("桌面双栏分区：AI 设置默认三行，切到阅读与网络显示正文/代理", () => {
    renderDialog();
    expect(screen.getByText("feeds.folder_overrides_menu")).toBeTruthy();
    expect(screen.getByText("feeds.auto_translate")).toBeTruthy();
    expect(screen.getByText("feeds.auto_summary")).toBeTruthy();
    expect(screen.getByText("feeds.quality_auto_score")).toBeTruthy();
    expect(mockT).toHaveBeenCalledWith("feeds.folder_overrides_feed_count", {
      count: 2,
    });

    goToSection("feeds.folder_overrides_section_reading_network");
    expect(screen.getByText("feeds.reader_mode")).toBeTruthy();
    expect(screen.getByText("proxy.override_label")).toBeTruthy();
    expect(screen.queryByText("feeds.auto_translate")).toBeNull();
  });

  it("默认全部「不修改」时保存按钮禁用，不能空提交也不弹确认", () => {
    renderDialog();
    const save = screen.getByRole("button", {
      name: "actions.save",
    }) as HTMLButtonElement;
    expect(save.disabled).toBe(true);
    fireEvent.click(save);
    expect(screen.queryByText("feeds.folder_overrides_confirm_title")).toBeNull();
    expect(mockMutateAsync).not.toHaveBeenCalled();
  });

  it("先选开再点「不修改」回到未选择，保存按钮重新禁用", () => {
    renderDialog();
    clickOptionInRow("feeds.auto_translate", "feeds.on");
    const save = screen.getByRole("button", {
      name: "actions.save",
    }) as HTMLButtonElement;
    expect(save.disabled).toBe(false);

    clickOptionInRow("feeds.auto_translate", "feeds.bulk_keep_unchanged");
    expect(
      within(rowOf("feeds.auto_translate"))
        .getByRole("button", { name: "feeds.bulk_keep_unchanged" })
        .getAttribute("aria-pressed"),
    ).toBe("true");
    expect(save.disabled).toBe(true);
  });

  it("点保存先弹确认层且未提交；摘要/分组/名称/avatar/diff 正确；确认后才按变化项提交并关闭两层", async () => {
    const onOpenChange = vi.fn();
    const feeds = [
      feed({ id: "f1", title: "订阅一", iconPath: "icon-one.png" }),
      feed({
        id: "f2",
        title: "有自定义的订阅",
        iconPath: "icon-two.png",
        autoTranslate: false,
        proxyMode: "proxy",
      }),
      // 已与目标一致，不应出现在确认列表和 feedIds 中
      feed({
        id: "f3",
        title: "已是目标",
        autoTranslate: true,
        proxyMode: "proxy",
      }),
    ];
    renderDialog(feeds, onOpenChange);

    clickOptionInRow("feeds.auto_translate", "feeds.on");
    goToSection("feeds.folder_overrides_section_reading_network");
    clickOptionInRow("proxy.override_label", "proxy.use_proxy");
    await openConfirm();

    expect(mockMutateAsync).not.toHaveBeenCalled();
    expect(mockT).toHaveBeenCalledWith("feeds.folder_overrides_confirm_summary", {
      changed: 2,
      total: 3,
    });

    expect(screen.queryByText("已是目标")).toBeNull();
    const row1 = document.querySelector(
      '[data-confirm-feed="f1"]',
    ) as HTMLElement;
    const row2 = document.querySelector(
      '[data-confirm-feed="f2"]',
    ) as HTMLElement;
    expect(row2).not.toBeNull();
    expect(row1.textContent).toContain("订阅一");
    expect(row1.querySelector('[data-testid="avatar-icon-one.png"]')).not.toBeNull();
    expect(row2.querySelector('[data-testid="avatar-icon-two.png"]')).not.toBeNull();
    expect(row2.textContent).toContain("feeds.folder_overrides_has_custom");
    const diffRow = row1.querySelector(
      '[data-diff-field="autoTranslate"]',
    ) as HTMLElement;
    expect(diffRow.textContent).toContain("feeds.auto_translate");
    expect(diffRow.textContent).toContain("feeds.follow_global");
    expect(diffRow.textContent).toContain("feeds.on");
    expect(diffRow.querySelector("svg")).not.toBeNull();
    const proxyDiff = row1.querySelector(
      '[data-diff-field="proxyMode"]',
    ) as HTMLElement;
    expect(proxyDiff.textContent).toContain("proxy.follow_parent");
    expect(proxyDiff.textContent).toContain("proxy.use_proxy");

    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
    );
    await waitFor(() => {
      expect(mockMutateAsync).toHaveBeenCalledWith({
        feedIds: ["f1", "f2"],
        autoTranslate: true,
        autoSummary: undefined,
        qualityAutoScore: undefined,
        articleMode: undefined,
        proxyMode: "proxy",
      });
    });
    await waitFor(() => {
      expect(onOpenChange).toHaveBeenCalledWith(false);
    });
    expect(screen.queryByText("feeds.folder_overrides_confirm_title")).toBeNull();
  });

  it("阅读与网络选「原文网站」→ 确认层显示旧值→site，只提交实际变化的订阅", async () => {
    const onOpenChange = vi.fn();
    const feeds = [
      feed({ id: "f1", title: "跟随全局的订阅" }),
      feed({ id: "f2", title: "已是原文网站", articleMode: "site" }),
      feed({ id: "f3", title: "阅读模式的订阅", articleMode: "reader" }),
    ];
    renderDialog(feeds, onOpenChange);
    goToSection("feeds.folder_overrides_section_reading_network");
    clickOptionInRow("feeds.reader_mode", "feeds.reader_mode_site");
    await openConfirm();

    const changedRow = document.querySelector(
      '[data-confirm-feed="f3"]',
    ) as HTMLElement;
    expect(changedRow).not.toBeNull();
    const diffRow = changedRow.querySelector(
      '[data-diff-field="articleMode"]',
    ) as HTMLElement;
    expect(diffRow.textContent).toContain("feeds.reader_mode");
    expect(diffRow.textContent).toContain("feeds.reader_mode_on");
    expect(diffRow.textContent).toContain("feeds.reader_mode_site");
    expect(document.querySelector('[data-confirm-feed="f2"]')).toBeNull();

    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
    );
    await waitFor(() => {
      expect(mockMutateAsync).toHaveBeenCalledWith({
        feedIds: ["f1", "f3"],
        autoTranslate: undefined,
        autoSummary: undefined,
        qualityAutoScore: undefined,
        articleMode: "site",
        proxyMode: undefined,
      });
    });
  });

  it("确认列表按「已有自定义 / 其他」分组：已有自定义徽标只给前者", async () => {
    const feeds = [
      // 当前 autoTranslate=false（显式关，已有自定义）→ 目标是开
      feed({ id: "custom", title: "自定义订阅", autoTranslate: false }),
      // 当前 undefined（默认跟随全局）→ 目标是开，不算已有自定义
      feed({ id: "plain", title: "普通订阅" }),
    ];
    renderDialog(feeds);
    clickOptionInRow("feeds.auto_translate", "feeds.on");
    await openConfirm();

    const customHeading = screen.getByText("feeds.folder_overrides_changed_custom");
    const otherHeading = screen.getByText("feeds.folder_overrides_changed_other");
    expect(customHeading).toBeTruthy();
    expect(otherHeading).toBeTruthy();
    const customSection = customHeading.parentElement!;
    const otherSection = otherHeading.parentElement!;
    expect(within(customSection).getByText("自定义订阅")).toBeTruthy();
    expect(within(customSection).getByText("feeds.folder_overrides_has_custom")).toBeTruthy();
    expect(within(customSection).queryByText("普通订阅")).toBeNull();
    expect(within(otherSection).getByText("普通订阅")).toBeTruthy();
    expect(within(otherSection).queryByText("feeds.folder_overrides_has_custom")).toBeNull();

    const customDiff = customSection.querySelector(
      '[data-diff-field="autoTranslate"]',
    ) as HTMLElement;
    expect(customDiff.textContent).toContain("feeds.off");
  });

  it("多字段组合 payload：确认后才提交，feedIds 只带实际变化的订阅（跳过已相同项）", async () => {
    const onOpenChange = vi.fn();
    const feeds = [
      feed({ id: "f1", title: "默认订阅" }),
      // 只 autoSummary 不同（on → 跟随全局）
      feed({
        id: "f2",
        title: "部分不同",
        autoTranslate: true,
        autoSummary: true,
        qualityAutoScore: true,
        articleMode: "rss",
        proxyMode: "proxy",
      }),
      // 所有被选字段都与目标一致
      feed({
        id: "f3",
        title: "无需改变",
        autoTranslate: true,
        autoSummary: null,
        qualityAutoScore: true,
        articleMode: "rss",
        proxyMode: "proxy",
      }),
    ];
    renderDialog(feeds, onOpenChange);

    clickOptionInRow("feeds.auto_translate", "feeds.on");
    clickOptionInRow("feeds.auto_summary", "feeds.follow_global");
    clickOptionInRow("feeds.quality_auto_score", "feeds.on");
    goToSection("feeds.folder_overrides_section_reading_network");
    clickOptionInRow("feeds.reader_mode", "feeds.reader_mode_off");
    clickOptionInRow("proxy.override_label", "proxy.use_proxy");
    await openConfirm();

    expect(screen.queryByText("无需改变")).toBeNull();
    expect(mockT).toHaveBeenCalledWith("feeds.folder_overrides_confirm_summary", {
      changed: 2,
      total: 3,
    });
    // f2 的 autoSummary 是 on → 跟随全局
    const row2 = document.querySelector('[data-confirm-feed="f2"]') as HTMLElement;
    const f2Diff = row2.querySelector(
      '[data-diff-field="autoSummary"]',
    ) as HTMLElement;
    expect(f2Diff.textContent).toContain("feeds.on");
    expect(f2Diff.textContent).toContain("feeds.follow_global");

    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
    );
    await waitFor(() => {
      expect(mockMutateAsync).toHaveBeenCalledWith({
        feedIds: ["f1", "f2"],
        autoTranslate: true,
        autoSummary: null,
        qualityAutoScore: true,
        articleMode: "rss",
        proxyMode: "proxy",
      });
    });
  });

  it("切 tab 不丢已选档位，保存后仍提交两个 tab 的全部字段", async () => {
    renderDialog([feed({ id: "f1", title: "订阅一" })]);
    clickOptionInRow("feeds.auto_translate", "feeds.on");
    goToSection("feeds.folder_overrides_section_reading_network");
    clickOptionInRow("feeds.reader_mode", "feeds.reader_mode_on");
    clickOptionInRow("proxy.override_label", "proxy.direct");

    goToSection("feeds.edit_section_ai");
    expect(
      within(rowOf("feeds.auto_translate"))
        .getByRole("button", { name: "feeds.on" })
        .getAttribute("aria-pressed"),
    ).toBe("true");
    expect(
      within(rowOf("feeds.auto_summary"))
        .getByRole("button", { name: "feeds.bulk_keep_unchanged" })
        .getAttribute("aria-pressed"),
    ).toBe("true");

    await openConfirm();
    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
    );
    await waitFor(() => {
      expect(mockMutateAsync).toHaveBeenCalledWith({
        feedIds: ["f1"],
        autoTranslate: true,
        autoSummary: undefined,
        qualityAutoScore: undefined,
        articleMode: "reader",
        proxyMode: "direct",
      });
    });
  });

  it("取消确认回到主弹窗并保留已选档位，不提交", async () => {
    renderDialog();
    clickOptionInRow("feeds.auto_translate", "feeds.on");
    await openConfirm();
    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_back" }),
    );
    expect(screen.queryByText("feeds.folder_overrides_confirm_title")).toBeNull();
    expect(mockMutateAsync).not.toHaveBeenCalled();
    expect(
      within(rowOf("feeds.auto_translate"))
        .getByRole("button", { name: "feeds.on" })
        .getAttribute("aria-pressed"),
    ).toBe("true");
    expect(
      (screen.getByRole("button", { name: "actions.save" }) as HTMLButtonElement)
        .disabled,
    ).toBe(false);
  });

  it("选了字段但实际 0 变化：确认弹窗显示无变化、确认按钮禁用、可返回", async () => {
    renderDialog([feed({ id: "f1", autoTranslate: true })]);
    clickOptionInRow("feeds.auto_translate", "feeds.on");
    await openConfirm();

    expect(screen.getByText("feeds.folder_overrides_no_changes")).toBeTruthy();
    expect(mockT).toHaveBeenCalledWith("feeds.folder_overrides_confirm_summary", {
      changed: 0,
      total: 1,
    });
    const confirmButton = screen.getByRole("button", {
      name: "feeds.folder_overrides_confirm_action",
    }) as HTMLButtonElement;
    expect(confirmButton.disabled).toBe(true);
    fireEvent.click(confirmButton);
    expect(mockMutateAsync).not.toHaveBeenCalled();

    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_back" }),
    );
    expect(screen.queryByText("feeds.folder_overrides_confirm_title")).toBeNull();
    expect(
      within(rowOf("feeds.auto_translate"))
        .getByRole("button", { name: "feeds.on" })
        .getAttribute("aria-pressed"),
    ).toBe("true");
  });

  it("打开时重置分区与全部档位（关闭再打开回到默认 AI / 全不修改）", () => {
    const onOpenChange = vi.fn();
    const { rerender } = renderDialog(defaultFeeds, onOpenChange);
    clickOptionInRow("feeds.auto_translate", "feeds.on");
    goToSection("feeds.folder_overrides_section_reading_network");

    rerender(
      <FolderOverridesDialog
        open={false}
        onOpenChange={onOpenChange}
        folderName="技术"
        feeds={defaultFeeds}
      />,
    );
    rerender(
      <FolderOverridesDialog
        open
        onOpenChange={onOpenChange}
        folderName="技术"
        feeds={defaultFeeds}
      />,
    );

    expect(
      screen
        .getByRole("button", { name: "feeds.edit_section_ai" })
        .getAttribute("aria-current"),
    ).toBe("true");
    expect(
      within(rowOf("feeds.auto_translate"))
        .getByRole("button", { name: "feeds.bulk_keep_unchanged" })
        .getAttribute("aria-pressed"),
    ).toBe("true");
    expect(
      (screen.getByRole("button", { name: "actions.save" }) as HTMLButtonElement)
        .disabled,
    ).toBe(true);
  });

  it("feeds 为空时禁用保存且不提交", () => {
    renderDialog([]);
    const save = screen.getByRole("button", {
      name: "actions.save",
    }) as HTMLButtonElement;
    expect(save.disabled).toBe(true);
    fireEvent.click(save);
    expect(mockMutateAsync).not.toHaveBeenCalled();
    expect(mockT).toHaveBeenCalledWith("feeds.folder_overrides_feed_count", {
      count: 0,
    });
  });

  it("部分失败：关闭确认层、主弹窗保留并显示错误、档位不丢，可再保存重试", async () => {
    const onOpenChange = vi.fn();
    mockMutateAsync.mockResolvedValueOnce({ total: 2, succeeded: 1, failed: 1 });
    renderDialog(defaultFeeds, onOpenChange);
    clickOptionInRow("feeds.auto_translate", "feeds.on");
    await openConfirm();
    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
    );

    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("feeds.bulk_update_partial");
    expect(alert.querySelector("svg")).not.toBeNull();
    expect(screen.queryByText("feeds.folder_overrides_confirm_title")).toBeNull();
    expect(onOpenChange).not.toHaveBeenCalledWith(false);
    expect(
      within(rowOf("feeds.auto_translate"))
        .getByRole("button", { name: "feeds.on" })
        .getAttribute("aria-pressed"),
    ).toBe("true");

    // 重试：再次弹确认层，确认后再次请求
    await openConfirm();
    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
    );
    await waitFor(() => expect(mockMutateAsync).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(onOpenChange).toHaveBeenCalledWith(false));
  });

  it("请求抛错：关闭确认层、主弹窗显示失败错误且保留档位", async () => {
    const onOpenChange = vi.fn();
    mockMutateAsync.mockRejectedValueOnce(new Error("boom"));
    renderDialog(defaultFeeds, onOpenChange);
    clickOptionInRow("feeds.auto_translate", "feeds.on");
    await openConfirm();
    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
    );

    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("feeds.bulk_update_failed");
    expect(screen.queryByText("feeds.folder_overrides_confirm_title")).toBeNull();
    expect(onOpenChange).not.toHaveBeenCalledWith(false);
    expect(
      within(rowOf("feeds.auto_translate"))
        .getByRole("button", { name: "feeds.on" })
        .getAttribute("aria-pressed"),
    ).toBe("true");
  });

  it("确认层打开时主弹窗的 Esc 与遮罩关闭被阻止（只关确认层）", async () => {
    renderDialog();
    clickOptionInRow("feeds.auto_translate", "feeds.on");
    await openConfirm();
    const mainProps = [...dialogContentProps]
      .reverse()
      .find((props) => typeof props.onEscapeKeyDown === "function");
    expect(mainProps).toBeTruthy();
    const escapeEvent = { preventDefault: vi.fn() };
    (mainProps!.onEscapeKeyDown as (e: { preventDefault: () => void }) => void)(
      escapeEvent,
    );
    expect(escapeEvent.preventDefault).toHaveBeenCalled();
    const outsideEvent = { preventDefault: vi.fn() };
    (
      mainProps!.onInteractOutside as (e: {
        preventDefault: () => void;
      }) => void
    )(outsideEvent);
    expect(outsideEvent.preventDefault).toHaveBeenCalled();
    // 确认层自己的返回按钮只收确认层，主弹窗仍在
    fireEvent.click(
      screen.getByRole("button", { name: "feeds.folder_overrides_confirm_back" }),
    );
    expect(screen.queryByText("feeds.folder_overrides_confirm_title")).toBeNull();
    expect(screen.getByText("feeds.auto_translate")).toBeTruthy();
  });

  it("取消与关闭按钮均关闭主弹窗，不提交", () => {
    const onOpenChange = vi.fn();
    renderDialog(defaultFeeds, onOpenChange);
    fireEvent.click(screen.getByRole("button", { name: "actions.cancel" }));
    fireEvent.click(screen.getByRole("button", { name: "entry.close" }));
    expect(onOpenChange).toHaveBeenCalledWith(false);
    expect(mockMutateAsync).not.toHaveBeenCalled();
  });

  it("移动端全屏壳：三个等宽 tab、内容切区、确认层可用且带 safe-area 容器", async () => {
    const originalWidth = window.innerWidth;
    Object.defineProperty(window, "innerWidth", {
      writable: true,
      configurable: true,
      value: 390,
    });
    try {
      renderDialog([feed({ id: "f1", title: "订阅一" })]);
      act(() => {
        window.dispatchEvent(new Event("resize"));
      });
      const tabs = screen.getAllByRole("tab");
      expect(tabs).toHaveLength(3);
      expect(tabs.map((tab) => tab.textContent)).toEqual([
        "feeds.edit_section_ai",
        "feeds.folder_overrides_section_reading_network",
        "feeds.edit_section_plugins",
      ]);
      expect(tabs[0]!.getAttribute("aria-selected")).toBe("true");
      expect(document.querySelector(".safe-area-inset")).not.toBeNull();

      // 切 tab 选择阅读模式并保存 → 弹确认层
      fireEvent.click(tabs[1]!);
      expect(
        screen.getByRole("tab", {
          name: "feeds.folder_overrides_section_reading_network",
        }).getAttribute("aria-selected"),
      ).toBe("true");
      clickOptionInRow("feeds.reader_mode", "feeds.reader_mode_on");
      await openConfirm();
      const confirmAction = screen.getByRole("button", {
        name: "feeds.folder_overrides_confirm_action",
      });
      expect(confirmAction).toBeTruthy();
      expect(document.querySelectorAll(".safe-area-inset").length).toBeGreaterThanOrEqual(1);
      fireEvent.click(confirmAction);
      await waitFor(() => {
        expect(mockMutateAsync).toHaveBeenCalledWith(
          expect.objectContaining({ feedIds: ["f1"], articleMode: "reader" }),
        );
      });
    } finally {
      Object.defineProperty(window, "innerWidth", {
        writable: true,
        configurable: true,
        value: originalWidth,
      });
    }
  });

  describe("来自插件页签（按子树托管订阅逐个设置 syncFields）", () => {
    function buildMinifluxMeta(overrides: Partial<PluginMeta> = {}): PluginMeta {
      return {
        id: "miniflux",
        name: "Miniflux适配",
        description: "",
        version: "0.5.0",
        builtin: false,
        transport: "http",
        enabled: true,
        actions: [],
        sections: [],
        sync: {
          feedFields: [
            {
              id: "scraper_rules",
              label: "采集规则",
              type: "textarea",
              help: "原样提交给 Miniflux 的采集规则",
              contexts: ["edit"],
            },
            {
              id: "rewrite_rules",
              label: "重写规则",
              type: "textarea",
              contexts: ["edit", "create"],
            },
            {
              id: "mode",
              label: "模式",
              type: "select",
              options: [
                { value: "a", label: "模式 A" },
                { value: "b", label: "模式 B" },
              ],
              contexts: ["edit"],
            },
            {
              id: "secret",
              label: "密钥",
              type: "password",
              contexts: ["edit"],
            },
            {
              id: "create_only",
              label: "仅创建",
              type: "text",
              contexts: ["create"],
            },
          ],
        },
        ...overrides,
      };
    }

    function pluginFeed(overrides: Partial<Feed> = {}): Feed {
      return feed({
        sourceType: "plugin",
        syncSource: { pluginId: "miniflux", label: "Miniflux" },
        syncFields: {
          scraper_rules: "",
          rewrite_rules: "",
          mode: "a",
          secret: "",
        },
        ...overrides,
      });
    }

    it("左侧导航第三项为「来自插件」；无插件托管订阅时显示虚线空态", () => {
      renderDialog();
      const pluginButton = screen.getByRole("button", {
        name: "feeds.edit_section_plugins",
      });
      expect(pluginButton).toBeTruthy();
      goToSection("feeds.edit_section_plugins");
      const empty = screen.getByTestId("folder-overrides-plugins-empty");
      expect(
        within(empty).getByText("feeds.folder_overrides_plugins_empty_title"),
      ).toBeTruthy();
      expect(
        within(empty).getByText("feeds.folder_overrides_plugins_empty_desc"),
      ).toBeTruthy();
      expect(screen.queryByTestId("folder-overrides-plugins-pane")?.querySelector("svg")).not.toBeNull();
    });

    it("文件夹编辑弹窗「来自插件」渲染 folder.edit 声明式面板并传入 folderId", () => {
      mockPluginsState.current = [
        buildMinifluxMeta({
          id: "r18guard",
          name: "R18 保护",
          description: "",
          sync: undefined,
        }),
      ];
      mockFolderPanelContribs.current = [
        {
          id: "folder-panel",
          plugin: "r18guard",
          surface: "folder.edit",
          action: "folderPanel",
          label: "文件夹 R18 保护",
          panel: true,
          selection: "none",
          refresh: [],
        },
      ];
      renderDialog(defaultFeeds, vi.fn(), "folder-9");
      goToSection("feeds.edit_section_plugins");
      const group = screen.getByTestId("folder-override-plugin-group-r18guard");
      expect(within(group).getByText("R18 保护")).toBeTruthy();
      const panel = within(group).getByTestId("mock-declarative-panel-folderPanel");
      expect(panel.getAttribute("data-plugin")).toBe("r18guard");
      expect(panel.getAttribute("data-surface")).toBe("folder.edit");
      expect(panel.getAttribute("data-selection")).toBe('{"folderId":"folder-9"}');
      // 纯面板插件分组不显示同步源订阅数徽标（只有同步源字段分组才带 feeds 计数）
      expect(within(group).queryByText("feeds.folder_overrides_plugin_feed_count")).toBeNull();
    });

    it("同一插件的同步字段与 folder.edit 面板合并进同一张卡片；无 folderId 不渲染面板", () => {
      mockPluginsState.current = [buildMinifluxMeta()];
      mockFolderPanelContribs.current = [
        {
          id: "folder-panel",
          plugin: "miniflux",
          surface: "folder.edit",
          action: "folderPanel",
          label: "",
          panel: true,
          selection: "none",
          refresh: [],
        },
      ];
      const { rerender } = renderDialog(
        [pluginFeed({ id: "f1", title: "订阅一" })],
        vi.fn(),
        "folder-7",
      );
      goToSection("feeds.edit_section_plugins");
      expect(screen.getAllByTestId("folder-override-plugin-group-miniflux")).toHaveLength(1);
      expect(screen.getByTestId("mock-declarative-panel-folderPanel").getAttribute("data-selection"))
        .toBe('{"folderId":"folder-7"}');
      expect(within(rowOf("采集规则")).getByRole("button", { name: "feeds.bulk_keep_unchanged" })).toBeTruthy();

      rerender(
        <FolderOverridesDialog
          open
          onOpenChange={vi.fn()}
          folderName="技术"
          feeds={[pluginFeed({ id: "f1", title: "订阅一" })]}
        />,
      );
      expect(screen.queryByTestId("mock-declarative-panel-folderPanel")).toBeNull();
    });

    it("按插件分组渲染 contexts 含 edit 的字段与 help；不渲染 create-only 字段", () => {
      mockPluginsState.current = [buildMinifluxMeta()];
      renderDialog(
        [
          pluginFeed({ id: "f-parent", title: "父订阅" }),
          feed({ id: "local", title: "本地 RSS" }),
        ],
      );
      goToSection("feeds.edit_section_plugins");
      const group = screen.getByTestId("folder-override-plugin-group-miniflux");
      expect(within(group).getByText("Miniflux适配")).toBeTruthy();
      expect(within(group).getByText("采集规则")).toBeTruthy();
      expect(within(group).getByText("原样提交给 Miniflux 的采集规则")).toBeTruthy();
      expect(within(group).getByText("重写规则")).toBeTruthy();
      expect(within(group).getByText("模式")).toBeTruthy();
      expect(within(group).getByText("密钥")).toBeTruthy();
      expect(within(group).queryByText("仅创建")).toBeNull();
      expect(mockT).toHaveBeenCalledWith("feeds.folder_overrides_plugin_feed_count", {
        count: 1,
      });
      // 默认全部「不修改」，没有字段控件
      expect(within(group).queryByRole("textbox")).toBeNull();
      const save = screen.getByRole("button", { name: "actions.save" }) as HTMLButtonElement;
      expect(save.disabled).toBe(true);
    });

    it("显式空串区分不修改：确认层只列真实变化订阅与字段，局部 syncFields 只带变化字段，其他插件/本地订阅不动", async () => {
      mockPluginsState.current = [buildMinifluxMeta()];
      const feeds = [
        pluginFeed({
          id: "f-parent",
          title: "父订阅",
          syncFields: {
            scraper_rules: "旧采集",
            rewrite_rules: "旧重写",
            mode: "a",
            secret: "",
          },
        }),
        pluginFeed({
          id: "f-child",
          title: "子订阅",
          syncFields: {
            scraper_rules: "",
            rewrite_rules: "旧重写",
            mode: "a",
            secret: "",
          },
        }),
        feed({
          id: "other-plugin",
          title: "其他插件订阅",
          sourceType: "plugin",
          syncSource: { pluginId: "other", label: "Other" },
          syncFields: { custom: "x" },
        }),
        feed({ id: "local", title: "本地订阅" }),
      ];
      mockMutateAsync.mockResolvedValue({ total: 2, succeeded: 2, failed: 0 });
      renderDialog(feeds, vi.fn());

      goToSection("feeds.edit_section_plugins");
      // 采集规则开启「设置」后清空为显式空串
      clickOptionInRow("采集规则", "feeds.folder_overrides_set_value");
      const scraper = within(rowOf("采集规则")).getByRole("textbox") as HTMLTextAreaElement;
      expect(scraper.value).toBe("");
      fireEvent.change(scraper, { target: { value: "" } });
      // 重写规则开启后填新值；其余字段保持不修改
      clickOptionInRow("重写规则", "feeds.folder_overrides_set_value");
      const rewrite = within(rowOf("重写规则")).getByRole("textbox") as HTMLTextAreaElement;
      fireEvent.change(rewrite, { target: { value: "新重写" } });

      expect(within(rowOf("模式")).queryByRole("button", { name: "模式 A" })).toBeNull();
      await openConfirm();
      expect(mockT).toHaveBeenCalledWith("feeds.folder_overrides_confirm_summary", {
        changed: 2,
        total: 4,
      });
      expect(screen.queryByText("其他插件订阅")).toBeNull();
      expect(screen.queryByText("本地订阅")).toBeNull();

      const parentRow = document.querySelector('[data-confirm-feed="f-parent"]') as HTMLElement;
      const childRow = document.querySelector('[data-confirm-feed="f-child"]') as HTMLElement;
      expect(parentRow).not.toBeNull();
      expect(childRow).not.toBeNull();
      const scraperDiff = parentRow.querySelector(
        '[data-diff-field="plugin:miniflux:scraper_rules"]',
      ) as HTMLElement;
      expect(scraperDiff.textContent).toContain("采集规则");
      expect(scraperDiff.textContent).toContain("旧采集");
      expect(scraperDiff.textContent).toContain("feeds.folder_overrides_plugin_empty_value");
      expect(childRow.querySelector('[data-diff-field="plugin:miniflux:scraper_rules"]')).toBeNull();
      const rewriteDiff = childRow.querySelector(
        '[data-diff-field="plugin:miniflux:rewrite_rules"]',
      ) as HTMLElement;
      expect(rewriteDiff.textContent).toContain("重写规则");
      expect(rewriteDiff.textContent).toContain("旧重写");
      expect(rewriteDiff.textContent).toContain("新重写");
      expect(parentRow.querySelector('[data-diff-field="plugin:miniflux:mode"]')).toBeNull();
      expect(parentRow.querySelector('[data-diff-field="plugin:miniflux:secret"]')).toBeNull();

      fireEvent.click(
        screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
      );
      await waitFor(() => {
        expect(mockMutateAsync).toHaveBeenCalledWith({
          feedIds: [],
          autoTranslate: undefined,
          autoSummary: undefined,
          qualityAutoScore: undefined,
          articleMode: undefined,
          proxyMode: undefined,
          pluginUpdates: [
            {
              id: "f-parent",
              title: "父订阅",
              folderId: "folder-1",
              syncFields: { scraper_rules: "", rewrite_rules: "新重写" },
            },
            {
              id: "f-child",
              title: "子订阅",
              folderId: "folder-1",
              syncFields: { rewrite_rules: "新重写" },
            },
          ],
        });
      });
    });

    it("select 字段开启设置时回显当前值，并提供空选项显式清空", async () => {
      mockPluginsState.current = [buildMinifluxMeta()];
      const feeds = [
        pluginFeed({
          id: "f-select",
          title: "select 订阅",
          syncFields: { scraper_rules: "", rewrite_rules: "", mode: "a", secret: "" },
        }),
      ];
      mockMutateAsync.mockResolvedValue({ total: 1, succeeded: 1, failed: 0 });
      renderDialog(feeds);
      goToSection("feeds.edit_section_plugins");
      clickOptionInRow("模式", "feeds.folder_overrides_set_value");
      const trigger = within(rowOf("模式")).getByRole("button", { name: /模式 A/ });
      fireEvent.pointerDown(trigger, { pointerType: "mouse", button: 0 });
      fireEvent.mouseDown(trigger, { button: 0 });
      fireEvent.click(trigger);
      fireEvent.click(
        await screen.findByRole("option", {
          name: "feeds.folder_overrides_plugin_empty_value",
        }),
      );
      await openConfirm();
      const diff = document.querySelector(
        '[data-confirm-feed="f-select"] [data-diff-field="plugin:miniflux:mode"]',
      );
      expect(diff?.textContent).toContain("模式");
      expect(diff?.textContent).toContain("feeds.folder_overrides_plugin_empty_value");
      fireEvent.click(
        screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
      );
      await waitFor(() => {
        expect(mockMutateAsync).toHaveBeenCalledWith({
          feedIds: [],
          autoTranslate: undefined,
          autoSummary: undefined,
          qualityAutoScore: undefined,
          articleMode: undefined,
          proxyMode: undefined,
          pluginUpdates: [
            {
              id: "f-select",
              title: "select 订阅",
              folderId: "folder-1",
              syncFields: { mode: "" },
            },
          ],
        });
      });
    });

    it("与 AI 覆盖同次操作：标准变更 feedIds 与插件局部更新分别提交，同一订阅两者都带上", async () => {
      mockPluginsState.current = [buildMinifluxMeta()];
      const feeds = [
        pluginFeed({
          id: "f-parent",
          title: "父订阅",
          autoTranslate: false,
          syncFields: { scraper_rules: "旧采集", rewrite_rules: "", mode: "a", secret: "" },
        }),
      ];
      mockMutateAsync.mockResolvedValue({ total: 1, succeeded: 1, failed: 0 });
      renderDialog(feeds, vi.fn());
      clickOptionInRow("feeds.auto_translate", "feeds.on");
      goToSection("feeds.edit_section_plugins");
      clickOptionInRow("采集规则", "feeds.folder_overrides_set_value");
      fireEvent.change(within(rowOf("采集规则")).getByRole("textbox"), {
        target: { value: "新采集" },
      });
      await openConfirm();
      const parentRow = document.querySelector('[data-confirm-feed="f-parent"]') as HTMLElement;
      expect(parentRow.querySelector('[data-diff-field="autoTranslate"]')).not.toBeNull();
      expect(parentRow.querySelector('[data-diff-field="plugin:miniflux:scraper_rules"]')).not.toBeNull();
      fireEvent.click(
        screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
      );
      await waitFor(() => {
        expect(mockMutateAsync).toHaveBeenCalledWith({
          feedIds: ["f-parent"],
          autoTranslate: true,
          autoSummary: undefined,
          qualityAutoScore: undefined,
          articleMode: undefined,
          proxyMode: undefined,
          pluginUpdates: [
            {
              id: "f-parent",
              title: "父订阅",
              folderId: "folder-1",
              syncFields: { scraper_rules: "新采集" },
            },
          ],
        });
      });
    });

    it("部分失败保留档位与错误；刷新后的真实值纳入重试，只重发仍未成功的订阅", async () => {
      mockPluginsState.current = [buildMinifluxMeta()];
      const initialFeeds = [
        pluginFeed({
          id: "f1",
          title: "订阅一",
          syncFields: { scraper_rules: "旧规则", rewrite_rules: "", mode: "a", secret: "" },
        }),
        pluginFeed({
          id: "f2",
          title: "订阅二",
          syncFields: { scraper_rules: "旧规则", rewrite_rules: "", mode: "a", secret: "" },
        }),
      ];
      mockMutateAsync.mockResolvedValueOnce({ total: 2, succeeded: 1, failed: 1 });
      mockMutateAsync.mockResolvedValueOnce({ total: 1, succeeded: 1, failed: 0 });
      const onOpenChange = vi.fn();
      const { rerender } = renderDialog(initialFeeds, onOpenChange);
      goToSection("feeds.edit_section_plugins");
      clickOptionInRow("采集规则", "feeds.folder_overrides_set_value");
      fireEvent.change(within(rowOf("采集规则")).getByRole("textbox"), {
        target: { value: "新规则" },
      });
      await openConfirm();
      fireEvent.click(
        screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
      );
      const alert = await screen.findByRole("alert");
      expect(alert.textContent).toContain("feeds.bulk_update_partial");
      expect(onOpenChange).not.toHaveBeenCalledWith(false);

      // 模拟缓存刷新：f1 已在服务端变成新规则，f2 仍是旧规则
      rerender(
        <FolderOverridesDialog
          open
          onOpenChange={onOpenChange}
          folderName="技术"
          feeds={[
            {
              ...initialFeeds[0]!,
              syncFields: { scraper_rules: "新规则", rewrite_rules: "", mode: "a", secret: "" },
            },
            initialFeeds[1]!,
          ]}
        />,
      );
      await openConfirm();
      expect(document.querySelector('[data-confirm-feed="f1"]')).toBeNull();
      expect(document.querySelector('[data-confirm-feed="f2"]')).not.toBeNull();
      fireEvent.click(
        screen.getByRole("button", { name: "feeds.folder_overrides_confirm_action" }),
      );
      await waitFor(() => {
        expect(mockMutateAsync).toHaveBeenLastCalledWith({
          feedIds: [],
          autoTranslate: undefined,
          autoSummary: undefined,
          qualityAutoScore: undefined,
          articleMode: undefined,
          proxyMode: undefined,
          pluginUpdates: [
            {
              id: "f2",
              title: "订阅二",
              folderId: "folder-1",
              syncFields: { scraper_rules: "新规则" },
            },
          ],
        });
      });
      await waitFor(() => expect(onOpenChange).toHaveBeenCalledWith(false));
    });

    it("插件停用或缺失字段时给出明确提示且不能选择/保存，不会误以为已保存", () => {
      mockPluginsState.current = [buildMinifluxMeta({ enabled: false })];
      renderDialog([pluginFeed({ id: "f1", title: "订阅一" })]);
      goToSection("feeds.edit_section_plugins");
      const notice = screen.getByTestId("folder-override-plugin-miniflux-notice");
      expect(mockT).toHaveBeenCalledWith("feeds.folder_overrides_plugin_unavailable", {
        plugin: "Miniflux适配",
      });
      expect(notice.textContent).toContain("feeds.folder_overrides_plugin_unavailable");
      expect(screen.queryByText("采集规则")).toBeNull();
      expect(
        (screen.getByRole("button", { name: "actions.save" }) as HTMLButtonElement)
          .disabled,
      ).toBe(true);
      cleanup();

      mockPluginsState.current = [
        buildMinifluxMeta({ sync: { feedFields: [] } }),
      ];
      renderDialog([pluginFeed({ id: "f1", title: "订阅一" })]);
      goToSection("feeds.edit_section_plugins");
      expect(
        screen.getByTestId("folder-override-plugin-miniflux-notice").textContent,
      ).toContain("feeds.folder_overrides_plugin_no_fields");
      expect(screen.queryByText("采集规则")).toBeNull();
    });
  });
});
