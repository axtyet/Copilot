import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { PluginModal } from "./PluginModal";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

const ORIGINAL_MATCH_MEDIA = window.matchMedia;

/** 只认 `(pointer: coarse)` 一条查询：触屏（true）/ 桌面（false）。 */
function stubPointer(coarse: boolean) {
  const listeners = new Set<() => void>();
  const query = {
    matches: coarse,
    media: "(pointer: coarse)",
    onchange: null,
    addEventListener: (_type: string, listener: () => void) => listeners.add(listener),
    removeEventListener: (_type: string, listener: () => void) => listeners.delete(listener),
    addListener: () => {},
    removeListener: () => {},
    dispatchEvent: () => false,
  };
  Object.defineProperty(window, "matchMedia", {
    value: vi.fn(() => query),
    configurable: true,
    writable: true,
  });
}

function renderModal(onClose = vi.fn(), children = <p>正文</p>) {
  render(
    <PluginModal isOpen onClose={onClose} title="订阅源健康检查" data-testid="m">
      {children}
    </PluginModal>,
  );
  return onClose;
}

afterEach(() => {
  cleanup();
  if (ORIGINAL_MATCH_MEDIA) {
    Object.defineProperty(window, "matchMedia", {
      value: ORIGINAL_MATCH_MEDIA,
      configurable: true,
      writable: true,
    });
  } else {
    Reflect.deleteProperty(window, "matchMedia");
  }
});

beforeEach(() => {
  vi.clearAllMocks();
});

describe("PluginModal 容器规则（设计文档 §9 F1）", () => {
  it("桌面：居中，标题与正文都在宿主容器里", async () => {
    stubPointer(false);
    renderModal();

    const dialog = await screen.findByTestId("m");
    expect(dialog.getAttribute("role")).toBe("dialog");
    expect(dialog.getAttribute("aria-label")).toBe("订阅源健康检查");
    expect(screen.getByText("正文")).toBeTruthy();
    expect(document.querySelector('[data-placement="center"]')).not.toBeNull();
    expect(document.querySelector('[data-placement="bottom"]')).toBeNull();
    // 通用宿主浮层槽：backdrop 层级落在屏幕效果灰度/纸纹与染色/压暗之间（100022）。
    expect(screen.getByTestId("m-backdrop").style.zIndex).toBe("100022");
  });

  it("点外面不关：背景上按下 + 松开 + click 都不关", async () => {
    stubPointer(false);
    const onClose = renderModal();
    await screen.findByTestId("m");

    const backdrop = screen.getByTestId("m-backdrop");
    fireEvent.pointerDown(backdrop, { pointerType: "mouse", button: 0, isPrimary: true });
    fireEvent.pointerUp(backdrop, { pointerType: "mouse", button: 0, isPrimary: true });
    fireEvent.mouseDown(backdrop);
    fireEvent.mouseUp(backdrop);
    fireEvent.click(backdrop);

    expect(onClose).not.toHaveBeenCalled();
    expect(screen.getByTestId("m")).toBeTruthy();
  });

  it("Esc 与关闭按钮能关（宿主自己的退出口）", async () => {
    stubPointer(false);
    const onClose = renderModal();
    const dialog = await screen.findByTestId("m");

    fireEvent.keyDown(dialog, { key: "Escape" });
    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1));
  });

  it("Esc 分层：这次按键不会传到 document 上的监听（Radix 设置模态框的位置）", async () => {
    stubPointer(false);
    const onClose = renderModal();
    const dialog = await screen.findByTestId("m");
    const onDocument = vi.fn();
    document.addEventListener("keydown", onDocument, true);

    fireEvent.keyDown(dialog, { key: "Escape" });
    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1));
    expect(onDocument).not.toHaveBeenCalled();

    document.removeEventListener("keydown", onDocument, true);
  });

  it("Esc 分层：插件模态框叠插件模态框（「详情」）时只有最上层关", async () => {
    stubPointer(false);
    const onOuterClose = vi.fn();
    const onInnerClose = vi.fn();
    render(
      <PluginModal isOpen onClose={onOuterClose} title="外层" data-testid="outer">
        <p>外层正文</p>
      </PluginModal>,
    );
    await screen.findByTestId("outer");
    render(
      <PluginModal isOpen onClose={onInnerClose} title="详情" data-testid="inner">
        <p>详情正文</p>
      </PluginModal>,
    );
    const inner = await screen.findByTestId("inner");

    fireEvent.keyDown(inner, { key: "Escape" });
    await waitFor(() => expect(onInnerClose).toHaveBeenCalledTimes(1));
    expect(onOuterClose).not.toHaveBeenCalled();
  });

  it("触屏：贴底，且焦点不落进输入框（不弹软键盘）", async () => {
    stubPointer(true);
    renderModal(vi.fn(), (
      <>
        <input aria-label="搜索" />
        <p>正文</p>
      </>
    ));

    await screen.findByTestId("m");
    await waitFor(() =>
      expect(document.querySelector('[data-placement="bottom"]')).not.toBeNull(),
    );
    expect(document.querySelector('[data-placement="center"]')).toBeNull();

    // 打开后焦点被收回对话框本身，不是输入框
    await waitFor(() => expect(document.activeElement?.tagName).not.toBe("INPUT"));
    const dialog = screen.getByTestId("m");
    expect(dialog.contains(document.activeElement)).toBe(true);
    expect(document.activeElement).toBe(dialog);
  });

  it("打开期间锁住页面滚动（滚动锁）", async () => {
    stubPointer(false);
    renderModal();
    await screen.findByTestId("m");

    // react-aria 的 usePreventScroll 锁的是 <html>，不是 <body>
    await waitFor(() => expect(document.documentElement.style.overflow).toBe("hidden"));
  });

  it("资产路径图标渲染为 img，src 指向宿主资产地址", async () => {
    stubPointer(false);
    render(
      <PluginModal
        isOpen
        onClose={vi.fn()}
        title="订阅源健康检查"
        icon="icons/logo.svg"
        pluginId="probe-plugin"
        data-testid="m"
      >
        <p>正文</p>
      </PluginModal>,
    );
    await screen.findByTestId("m");
    expect(document.querySelector("img")?.getAttribute("src")).toBe(
      "/api/plugin-icons/probe-plugin/assets/icons/logo.svg",
    );
  });

  it("isOpen=false：什么都不渲染", () => {
    stubPointer(false);
    render(
      <PluginModal isOpen={false} onClose={vi.fn()} title="订阅源健康检查" data-testid="m">
        <p>正文</p>
      </PluginModal>,
    );
    expect(screen.queryByTestId("m")).toBeNull();
    expect(screen.queryByText("正文")).toBeNull();
  });
});
