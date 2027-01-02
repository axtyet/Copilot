/**
 * K1 · `PluginRadixModal`（`ModalSpec.container: "radix"`）容器规则测试。
 *
 * 断言落到 className / 角色 / 几何 / 行为，不做快照。
 * className 的期望值逐字取自金标准 `/tmp/k1-golden/dom/modal-imported-light.html`。
 */
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { Dialog, DialogContent, DialogTitle } from "@/components/ui/dialog";
import { PluginRadixModal } from "./PluginRadixModal";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

/** 金标准里 DialogContent 的 class（640px = size lg）。 */
const GOLDEN_CONTENT_CLASS =
  "fixed left-1/2 top-1/2 z-[200] -translate-x-1/2 -translate-y-1/2 rounded-xl border border-border bg-background shadow-lg duration-200 data-[state=open]:animate-in data-[state=closed]:animate-out data-[state=closed]:fade-out-0 data-[state=open]:fade-in-0 data-[state=closed]:zoom-out-95 data-[state=open]:zoom-in-95 data-[state=closed]:slide-out-to-left-1/2 data-[state=closed]:slide-out-to-top-[48%] data-[state=open]:slide-in-from-left-1/2 data-[state=open]:slide-in-from-top-[48%] flex max-h-[85vh] w-[640px] max-w-[92vw] flex-col gap-0 overflow-hidden p-0 max-sm:top-auto max-sm:bottom-0 max-sm:left-0 max-sm:max-h-[85dvh] max-sm:w-full max-sm:max-w-none max-sm:translate-x-0 max-sm:translate-y-0 max-sm:rounded-b-none";

const ORIGINAL_MATCH_MEDIA = window.matchMedia;

/** 只认 `(hover: none)`：触屏 true / 桌面 false。 */
function stubHoverNone(hoverNone: boolean) {
  Object.defineProperty(window, "matchMedia", {
    value: vi.fn((query: string) => ({
      matches: query.includes("hover: none") ? hoverNone : false,
      media: query,
      onchange: null,
      addEventListener: () => {},
      removeEventListener: () => {},
      addListener: () => {},
      removeListener: () => {},
      dispatchEvent: () => false,
    })),
    configurable: true,
    writable: true,
  });
}

function restoreMatchMedia() {
  if (ORIGINAL_MATCH_MEDIA) {
    Object.defineProperty(window, "matchMedia", {
      value: ORIGINAL_MATCH_MEDIA,
      configurable: true,
      writable: true,
    });
  } else {
    Reflect.deleteProperty(window, "matchMedia");
  }
}

const TITLE = "导入 VS Code 主题";
const DESCRIPTION = "搜索 VS Code Marketplace 的配色主题，只导入配色（不含语法高亮）";
const NOTE = "导入的配色会同步到你的所有设备";

function renderModal(onClose = vi.fn(), testId = "radix-modal") {
  render(
    <PluginRadixModal
      isOpen
      onClose={onClose}
      title={TITLE}
      description={DESCRIPTION}
      icon="store"
      size="lg"
      data-testid={testId}
      footer={
        <>
          <span className="hidden text-[11px] text-muted-foreground sm:block">{NOTE}</span>
          <button type="button" onClick={onClose}>
            关闭
          </button>
        </>
      }
    >
      <div>正文</div>
    </PluginRadixModal>,
  );
  return onClose;
}

/** Radix 的 outside-pointer 监听是 `setTimeout(0)` 之后才挂上的。 */
async function flushOutsideListeners() {
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, 0));
  });
}

beforeEach(() => {
  vi.clearAllMocks();
});

afterEach(() => {
  cleanup();
  restoreMatchMedia();
});

describe("容器几何与金标准逐字对齐", () => {
  it("DialogContent class 与金标准一致（lg = 640px，不用宿主默认的 w-full max-w-lg）", () => {
    renderModal();
    const dialog = screen.getByTestId("radix-modal");
    expect(dialog.getAttribute("role")).toBe("dialog");
    expect(dialog.className).toBe(GOLDEN_CONTENT_CLASS);
    expect(dialog.className).not.toMatch(/(^|\s)w-full(\s|$)/);
    expect(dialog.className).not.toContain("max-w-lg");
  });

  it("头部：图标块 / 标题 h2 / 描述的 class 与金标准一致", () => {
    renderModal();
    const dialog = screen.getByTestId("radix-modal");
    // 内容区第一个子元素是 dialog.tsx 的视觉隐藏兜底描述，头部是第一个 div
    const header = dialog.querySelector("div") as HTMLElement;
    expect(header.className).toBe(
      "flex shrink-0 items-start gap-3 border-b border-border/50 px-5 py-4",
    );

    const iconBox = header.firstElementChild as HTMLElement;
    expect(iconBox.className).toBe(
      "flex size-10 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary",
    );
    const svg = iconBox.querySelector("svg");
    expect(svg?.getAttribute("class")).toContain("lucide-store");
    expect(svg?.getAttribute("class")).toContain("size-5");
    expect(svg?.getAttribute("stroke-width")).toBe("1.75");

    const title = screen.getByRole("heading", { name: TITLE });
    expect(title.tagName).toBe("H2");
    expect(title.className).toBe("tracking-tight text-base font-semibold");

    const description = header.querySelector("p") as HTMLElement;
    expect(description.textContent).toBe(DESCRIPTION);
    expect(description.className).toBe("mt-1 text-xs leading-relaxed text-muted-foreground");
  });

  it("页脚条 class 与金标准一致，备注与关闭按钮都在里面", () => {
    renderModal();
    const dialog = screen.getByTestId("radix-modal");
    const footer = dialog.lastElementChild as HTMLElement;
    expect(footer.className).toBe(
      "flex shrink-0 items-center justify-between gap-2 border-t border-border/50 px-5 py-3",
    );
    expect(footer.querySelector("span")?.className).toBe(
      "hidden text-[11px] text-muted-foreground sm:block",
    );
    expect(footer.querySelector("span")?.textContent).toBe(NOTE);
    expect(footer.querySelector("button")?.textContent).toBe("关闭");
  });

  it("无障碍：aria-labelledby 指标题，aria-describedby 指视觉隐藏的兜底描述", () => {
    renderModal();
    const dialog = screen.getByTestId("radix-modal");
    const labelledBy = dialog.getAttribute("aria-labelledby") ?? "";
    expect(document.getElementById(labelledBy)?.textContent).toBe(TITLE);
    const describedBy = dialog.getAttribute("aria-describedby") ?? "";
    const fallback = document.getElementById(describedBy);
    expect(fallback?.className).toContain("sr-only");
    expect(fallback?.textContent).toBe("dialog.a11y");
  });
});

describe("规则 1：没有 X", () => {
  it("头部没有按钮、整窗没有 lucide-x / dialog-close，唯一的按钮是页脚关闭", () => {
    renderModal();
    const dialog = screen.getByTestId("radix-modal");
    const header = dialog.querySelector("div") as HTMLElement;
    expect(header.querySelector("button")).toBeNull();
    expect(dialog.querySelector("svg.lucide-x")).toBeNull();
    expect(dialog.querySelector('[data-slot="dialog-close"]')).toBeNull();
    expect(dialog.querySelectorAll("button")).toHaveLength(1);
    expect(dialog.querySelector("button")?.textContent).toBe("关闭");
  });

  it("页脚关闭按钮点了就关（关闭入口由贡献自己给）", () => {
    const onClose = renderModal();
    fireEvent.click(screen.getByRole("button", { name: "关闭" }));
    expect(onClose).toHaveBeenCalledTimes(1);
  });
});

describe("规则 2：点 / 触遮罩不关", () => {
  it("对照：同一个事件在裸 Radix 容器里会关（证明事件真的到了 Radix）", async () => {
    const onOpenChange = vi.fn();
    render(
      <Dialog open onOpenChange={onOpenChange}>
        <DialogContent data-testid="control">
          <DialogTitle>裸容器</DialogTitle>
        </DialogContent>
      </Dialog>,
    );
    await flushOutsideListeners();
    fireEvent.pointerDown(document.body);
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it("插件容器：遮罩上按下不关", async () => {
    const onClose = renderModal();
    await flushOutsideListeners();
    fireEvent.pointerDown(document.body);
    expect(onClose).not.toHaveBeenCalled();
    expect(screen.getByTestId("radix-modal")).toBeTruthy();
  });

  it("插件容器：焦点跑到外面（iOS 收键盘）也不关", async () => {
    const onClose = renderModal();
    await flushOutsideListeners();
    fireEvent.focusIn(document.body);
    expect(onClose).not.toHaveBeenCalled();
    expect(screen.getByTestId("radix-modal")).toBeTruthy();
  });
});

describe("规则 3：触屏不自动聚焦", () => {
  it("触屏（hover: none）：焦点不进对话框", () => {
    stubHoverNone(true);
    renderModal();
    const dialog = screen.getByTestId("radix-modal");
    expect(dialog.contains(document.activeElement)).toBe(false);
  });

  it("桌面（hover: none 不成立）：照常自动聚焦进对话框", () => {
    stubHoverNone(false);
    renderModal();
    const dialog = screen.getByTestId("radix-modal");
    expect(dialog.contains(document.activeElement)).toBe(true);
  });

  it("没有 matchMedia（老环境 / jsdom）不崩，按桌面处理", () => {
    Reflect.deleteProperty(window, "matchMedia");
    expect(() => renderModal()).not.toThrow();
    expect(screen.getByTestId("radix-modal")).toBeTruthy();
  });
});

describe("规则 4：Esc 只关最上层", () => {
  it("两层插件模态框叠着：只有上面那层响应，且只响应一次", () => {
    const closeLower = vi.fn();
    const closeUpper = vi.fn();
    render(
      <>
        <PluginRadixModal isOpen onClose={closeLower} title="下层" data-testid="lower">
          下层正文
        </PluginRadixModal>
        <PluginRadixModal isOpen onClose={closeUpper} title="上层" data-testid="upper">
          上层正文
        </PluginRadixModal>
      </>,
    );

    fireEvent.keyDown(window, { key: "Escape" });
    expect(closeUpper).toHaveBeenCalledTimes(1);
    expect(closeLower).not.toHaveBeenCalled();
  });

  it("上面那层关掉之后，Esc 才轮到下面那层", () => {
    const closeLower = vi.fn();
    const closeUpper = vi.fn();
    const tree = (upperOpen: boolean) => (
      <>
        <PluginRadixModal isOpen onClose={closeLower} title="下层" data-testid="lower">
          下层正文
        </PluginRadixModal>
        <PluginRadixModal
          isOpen={upperOpen}
          onClose={closeUpper}
          title="上层"
          data-testid="upper"
        >
          上层正文
        </PluginRadixModal>
      </>
    );

    const { rerender } = render(tree(true));
    rerender(tree(false));

    fireEvent.keyDown(window, { key: "Escape" });
    expect(closeLower).toHaveBeenCalledTimes(1);
    expect(closeUpper).not.toHaveBeenCalled();
  });

  it("别的键不触发关闭", () => {
    const onClose = renderModal();
    fireEvent.keyDown(window, { key: "Enter" });
    expect(onClose).not.toHaveBeenCalled();
  });
});

describe("PluginRadixModal 资产路径图标", () => {
  it("合法资产路径渲染为 img，src 指向宿主资产地址；缺 pluginId 不渲染", () => {
    render(
      <PluginRadixModal
        isOpen
        onClose={vi.fn()}
        title={TITLE}
        icon="icons/logo.svg"
        pluginId="probe-plugin"
        data-testid="radix-modal"
      >
        <div>正文</div>
      </PluginRadixModal>,
    );
    expect(document.querySelector("img")?.getAttribute("src")).toBe(
      "/api/plugin-icons/probe-plugin/assets/icons/logo.svg",
    );
  });

  it("资产路径缺 pluginId 时不渲染图标块", () => {
    render(
      <PluginRadixModal
        isOpen
        onClose={vi.fn()}
        title={TITLE}
        icon="icons/logo.svg"
        data-testid="radix-modal"
      >
        <div>正文</div>
      </PluginRadixModal>,
    );
    expect(document.querySelector("img")).toBeNull();
  });
});
