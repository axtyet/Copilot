import { describe, expect, it } from "vitest";
import {
  pickNotificationCollapseAnchor,
  revealCollapsedNotification,
} from "./notification-collapse";

function rect(top: number, bottom: number): DOMRect {
  return {
    top,
    bottom,
    left: 0,
    right: 300,
    width: 300,
    height: bottom - top,
    x: 0,
    y: top,
    toJSON: () => ({}),
  } as DOMRect;
}

function setup(cards: { id: string; top: number; bottom: number }[]) {
  document.body.innerHTML = "";
  const scroller = document.createElement("div");
  scroller.dataset.testid = "entry-list-viewport";
  const root = document.createElement("div");
  scroller.appendChild(root);
  const map = new Map<string, HTMLElement>();
  for (const card of cards) {
    const node = document.createElement("div");
    node.dataset.entryId = card.id;
    node.getBoundingClientRect = () => rect(card.top, card.bottom);
    root.appendChild(node);
    map.set(card.id, node);
  }
  scroller.getBoundingClientRect = () => rect(64, 864);
  document.body.appendChild(scroller);
  return { scroller, root, map };
}

describe("notification-collapse", () => {
  it("收起多个展开项时选视口里露出最多的卡片作为锚点", () => {
    const { root } = setup([
      { id: "a", top: -4800, bottom: -4700 },
      { id: "b", top: 100, bottom: 500 },
      { id: "c", top: 600, bottom: 1000 },
    ]);
    expect(pickNotificationCollapseAnchor(root, ["a", "b", "c"])).toBe("b");
  });

  it("没有卡片露出时返回 null", () => {
    const { root } = setup([{ id: "a", top: -900, bottom: -800 }]);
    expect(pickNotificationCollapseAnchor(root, ["a"])).toBeNull();
  });

  it("收起后卡片顶部滚出视口时向上补回视口顶 + 12px", () => {
    const { scroller, root } = setup([
      { id: "a", top: -4874, bottom: -4730 },
    ]);
    scroller.scrollTop = 5000;
    revealCollapsedNotification(root, "a");
    expect(scroller.scrollTop).toBe(50);
  });

  it("卡片仍在视口内不动，底部超出时向下补回", () => {
    const { scroller, root, map } = setup([
      { id: "a", top: 76, bottom: 220 },
      { id: "b", top: 900, bottom: 1000 },
    ]);
    scroller.scrollTop = 0;
    revealCollapsedNotification(root, "a");
    expect(scroller.scrollTop).toBe(0);

    map.get("b")!.getBoundingClientRect = () => rect(900, 1000);
    scroller.scrollTop = 0;
    revealCollapsedNotification(root, "b");
    expect(scroller.scrollTop).toBe(148);
  });
});
