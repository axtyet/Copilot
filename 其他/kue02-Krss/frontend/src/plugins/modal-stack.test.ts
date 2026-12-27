import { afterEach, describe, expect, it, vi } from "vitest";
import {
  hasOverlayAbove,
  isTopmostModal,
  listenEscape,
  registerOpenModal,
} from "./modal-stack";

/** 往 body 末尾挂一个 dialog（DOM 顺序在后面的 = 视觉上更上层）。 */
function appendDialog(pluginModalId?: string): HTMLElement {
  const el = document.createElement("div");
  el.setAttribute("role", "dialog");
  if (pluginModalId) el.setAttribute("data-plugin-modal-dialog", pluginModalId);
  document.body.appendChild(el);
  return el;
}

function pressEscape() {
  // 从 body 派发：真实按键会走 window（捕获）→ document → … → 目标。
  // 直接派发到 window 的话 document 上的监听根本不在传播路径上。
  document.body.dispatchEvent(
    new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }),
  );
}

afterEach(() => {
  document.body.innerHTML = "";
});

describe("插件模态框的 Esc 分层（审查 P2-2）", () => {
  it("只有栈顶响应，且这次 Esc 不会传到 document 上的监听（Radix 的位置）", () => {
    const onA = vi.fn();
    const onB = vi.fn();
    const onDocument = vi.fn();
    const unregisterA = registerOpenModal("a");
    const stopA = listenEscape("a", onA);
    const unregisterB = registerOpenModal("b");
    const stopB = listenEscape("b", onB);
    document.addEventListener("keydown", onDocument, true);

    expect(isTopmostModal("a")).toBe(false);
    expect(isTopmostModal("b")).toBe(true);
    pressEscape();

    expect(onB).toHaveBeenCalledTimes(1);
    expect(onA).not.toHaveBeenCalled();
    expect(onDocument).not.toHaveBeenCalled();

    document.removeEventListener("keydown", onDocument, true);
    stopA();
    stopB();
    unregisterA();
    unregisterB();
  });

  it("上层关掉后，下一次 Esc 轮到下层", () => {
    const onA = vi.fn();
    const onB = vi.fn();
    const unregisterA = registerOpenModal("a");
    const stopA = listenEscape("a", onA);
    const unregisterB = registerOpenModal("b");
    const stopB = listenEscape("b", onB);

    stopB();
    unregisterB();
    pressEscape();

    expect(onA).toHaveBeenCalledTimes(1);
    expect(onB).not.toHaveBeenCalled();

    stopA();
    unregisterA();
  });

  it("不是 Escape 的键不碰", () => {
    const onA = vi.fn();
    const unregisterA = registerOpenModal("a");
    const stopA = listenEscape("a", onA);

    document.body.dispatchEvent(
      new KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true }),
    );

    expect(onA).not.toHaveBeenCalled();
    stopA();
    unregisterA();
  });

  it("上面压着非插件浮层时不抢 Esc（那一层才是视觉最上层）", () => {
    const onA = vi.fn();
    const onDocument = vi.fn();
    const unregisterA = registerOpenModal("a");
    const stopA = listenEscape("a", onA);
    appendDialog("a");
    appendDialog(); // 非插件 dialog，DOM 顺序在后面
    document.addEventListener("keydown", onDocument, true);

    expect(hasOverlayAbove("a")).toBe(true);
    pressEscape();

    expect(onA).not.toHaveBeenCalled();
    expect(onDocument).toHaveBeenCalledTimes(1);

    document.removeEventListener("keydown", onDocument, true);
    stopA();
    unregisterA();
  });

  it("退场中的插件模态框（DOM 还在、已不在栈里）不算压在上面", () => {
    const onA = vi.fn();
    const unregisterA = registerOpenModal("a");
    const stopA = listenEscape("a", onA);
    appendDialog("a");
    appendDialog("b"); // b 正在退场：没登记过

    expect(hasOverlayAbove("a")).toBe(false);
    pressEscape();

    expect(onA).toHaveBeenCalledTimes(1);
    stopA();
    unregisterA();
  });

  it("自己就是最后一个 dialog / 另一个打开着的插件模态框在上面", () => {
    const unregisterA = registerOpenModal("a");
    const unregisterB = registerOpenModal("b");
    appendDialog("a");
    expect(hasOverlayAbove("a")).toBe(false);
    appendDialog("b");
    expect(hasOverlayAbove("a")).toBe(true);
    expect(hasOverlayAbove("b")).toBe(false);
    unregisterA();
    unregisterB();
  });
});
