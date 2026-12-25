import { render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it } from "vitest";
import { EntryBriefLine } from "./EntryBriefLine";
import { useEntryBriefStore } from "@/stores/entry-brief-store";

beforeEach(() => {
  useEntryBriefStore.setState({
    language: "zh-CN",
    featureEnabled: false,
    items: {},
    pending: {},
  });
});

describe("EntryBriefLine", () => {
  it("功能关闭或未请求时不渲染任何内容", () => {
    const { container } = render(<EntryBriefLine entryId="1" />);
    expect(container.childElementCount).toBe(0);
  });

  it("就绪时显示一句话", () => {
    useEntryBriefStore.setState({
      featureEnabled: true,
      items: {
        "1": {
          brief: "推荐开源自托管 RSS 阅读器 FreshRSS：支持多账号与 Fever API。",
          status: "ready",
        },
      },
    });
    render(<EntryBriefLine entryId="1" />);
    expect(
      screen.getByText("推荐开源自托管 RSS 阅读器 FreshRSS：支持多账号与 Fever API。"),
    ).toBeTruthy();
  });

  it("完整换行展示，不做省略截断", () => {
    useEntryBriefStore.setState({
      featureEnabled: true,
      items: {
        "1": {
          brief: "推荐开源自托管 RSS 阅读器 FreshRSS：支持多账号与 Fever API，可替代已停运的 Google Reader。",
          status: "ready",
        },
      },
    });
    const { container } = render(<EntryBriefLine entryId="1" />);
    const line = container.querySelector("[data-entry-brief]");
    const text = line?.querySelector("span");
    expect(text?.textContent).toBe(
      "推荐开源自托管 RSS 阅读器 FreshRSS：支持多账号与 Fever API，可替代已停运的 Google Reader。",
    );
    expect(text?.className).toContain("whitespace-normal");
    expect(text?.className).not.toContain("line-clamp");
    expect(line?.getAttribute("title")).toBeNull();
  });

  it("重写期间 pending 优先于旧句子（先显示骨架）", () => {
    useEntryBriefStore.setState({
      featureEnabled: true,
      pending: { "1": true },
      items: {
        "1": { brief: "旧的一句", status: "ready" },
      },
    });
    const { container } = render(<EntryBriefLine entryId="1" />);
    expect(container.querySelector("[data-entry-brief-pending]")).not.toBeNull();
    expect(container.querySelector("[data-entry-brief]")).toBeNull();
  });

  it("生成中显示一行骨架；失败后隐藏", () => {
    useEntryBriefStore.setState({
      featureEnabled: true,
      pending: { "1": true },
    });
    const { container, rerender } = render(<EntryBriefLine entryId="1" />);
    expect(container.querySelector("[data-entry-brief-pending]")).not.toBeNull();
    expect(container.querySelector("[data-entry-brief]")).toBeNull();

    useEntryBriefStore.setState({
      pending: {},
      items: { "1": { brief: "", status: "failed", error: "boom" } },
    });
    rerender(<EntryBriefLine entryId="1" />);
    expect(container.childElementCount).toBe(0);
  });
});
