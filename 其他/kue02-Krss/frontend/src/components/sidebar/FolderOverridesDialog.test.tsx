import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { render, screen, cleanup, fireEvent, within } from "@testing-library/react";
import type { ReactNode } from "react";
import { FolderOverridesDialog } from "./FolderOverridesDialog";

// i18n 只做 key 透传，测试里用 key 直接当文案定位
vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

// 批量覆盖的 hook：只关心它收到的 payload，不连后端
const { mockMutateAsync } = vi.hoisted(() => ({
  mockMutateAsync: vi.fn(),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useUpdateFeedsOverrides: () => ({ mutateAsync: mockMutateAsync, isPending: false }),
}));

// 把 Radix Dialog 换成纯 div，避免 jsdom 里的 portal / 焦点管理
vi.mock("@/components/ui/dialog", () => ({
  Dialog: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  DialogContent: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  DialogHeader: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  DialogTitle: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));

/** 在指定 label 的那一行里点某个档位按钮 */
function clickOptionInRow(rowLabel: string, optionLabel: string) {
  const row = screen.getByText(rowLabel).closest("div");
  if (!row) throw new Error(`row not found: ${rowLabel}`);
  fireEvent.click(within(row).getByRole("button", { name: optionLabel }));
}

function renderDialog() {
  return render(
    <FolderOverridesDialog
      open
      onOpenChange={vi.fn()}
      folderName="技术"
      feedIds={["f1", "f2"]}
    />,
  );
}

beforeEach(() => {
  mockMutateAsync.mockReset();
  mockMutateAsync.mockResolvedValue({ total: 2, succeeded: 2, failed: 0 });
});

afterEach(() => {
  cleanup();
});

describe("FolderOverridesDialog", () => {
  it("渲染新增的自动质量打分 / R18 / 代理三行", () => {
    renderDialog();

    expect(screen.getByText("feeds.quality_auto_score")).toBeTruthy();
    expect(screen.getByText("feeds.r18_content")).toBeTruthy();
    expect(screen.getByText("proxy.override_label")).toBeTruthy();
  });

  it("默认全部「不修改」时提交：六个覆盖项都传 undefined（省略字段，后端保持原值）", async () => {
    renderDialog();

    fireEvent.click(screen.getByRole("button", { name: "actions.save" }));

    expect(mockMutateAsync).toHaveBeenCalledWith({
      feedIds: ["f1", "f2"],
      autoTranslate: undefined,
      autoSummary: undefined,
      qualityAutoScore: undefined,
      readerMode: undefined,
      isR18: undefined,
      proxyMode: undefined,
    });
  });

  it("选自动翻译=开 / 自动摘要=跟随全局 / 质量=开 / 打开方式=关 / R18=开 / 代理=走代理 后提交，payload 正确", async () => {
    renderDialog();

    clickOptionInRow("feeds.auto_translate", "feeds.on");
    clickOptionInRow("feeds.auto_summary", "feeds.follow_global");
    clickOptionInRow("feeds.quality_auto_score", "feeds.on");
    clickOptionInRow("feeds.reader_mode", "feeds.reader_mode_off");
    clickOptionInRow("feeds.r18_content", "feeds.on");
    clickOptionInRow("proxy.override_label", "proxy.use_proxy");

    fireEvent.click(screen.getByRole("button", { name: "actions.save" }));

    expect(mockMutateAsync).toHaveBeenCalledWith({
      feedIds: ["f1", "f2"],
      autoTranslate: true,
      autoSummary: null,
      qualityAutoScore: true,
      readerMode: false,
      isR18: true,
      proxyMode: "proxy",
    });
  });

  it("先选开再点「不修改」回到 undefined", async () => {
    renderDialog();

    clickOptionInRow("feeds.auto_translate", "feeds.on");
    clickOptionInRow("feeds.auto_translate", "feeds.bulk_keep_unchanged");

    fireEvent.click(screen.getByRole("button", { name: "actions.save" }));

    expect(mockMutateAsync).toHaveBeenCalledWith(
      expect.objectContaining({ autoTranslate: undefined }),
    );
  });

  it("部分失败时显示失败条数、不关闭对话框", async () => {
    const onOpenChange = vi.fn();
    mockMutateAsync.mockResolvedValue({ total: 2, succeeded: 1, failed: 1 });
    render(
      <FolderOverridesDialog
        open
        onOpenChange={onOpenChange}
        folderName="技术"
        feedIds={["f1", "f2"]}
      />,
    );

    fireEvent.click(screen.getByRole("button", { name: "actions.save" }));

    expect(await screen.findByText("feeds.bulk_update_partial")).toBeTruthy();
    expect(onOpenChange).not.toHaveBeenCalledWith(false);
  });
});
