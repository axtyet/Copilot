import { describe, expect, it, vi, beforeEach } from "vitest";
import { fireEvent, render, screen } from "@testing-library/react";
import type { PluginDetailSpec } from "./types";

/**
 * 详情薄封装的映射测试（P3）：只验「按 detail 选哪个宿主详情组件、外层语义属性对不对」。
 * 宿主正文组件本身的行为不在这里验 —— 打桩成带 entryId 的占位即可。
 */
vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/components/entry-content/EntryContent", () => ({
  EntryContent: (props: { entryId: string | null }) => (
    <div data-testid="entry-content" data-entry-id={props.entryId ?? ""} />
  ),
}));

vi.mock("@/components/video/VideoDetail", () => ({
  VideoDetail: (props: { entryId: string }) => (
    <div data-testid="video-detail" data-entry-id={props.entryId} />
  ),
}));

import { PluginEntryDetail } from "./PluginEntryDetail";

function root(): HTMLElement {
  const el = document.querySelector<HTMLElement>("[data-plugin-detail]");
  if (!el) throw new Error("detail root missing");
  return el;
}

describe("PluginEntryDetail 详情映射（§5.3）", () => {
  beforeEach(() => vi.clearAllMocks());

  it("media.type=video 走 VideoDetail，并传出 entryId", () => {
    render(
      <PluginEntryDetail
        entryId="e42"
        detail={{ header: "hero", media: { type: "video" } }}
        onBack={() => undefined}
      />,
    );
    expect(screen.getByTestId("video-detail").getAttribute("data-entry-id")).toBe(
      "e42",
    );
    expect(screen.queryByTestId("entry-content")).toBeNull();
    expect(root().dataset.detailMedia).toBe("video");
    expect(root().dataset.detailHeader).toBe("hero");
  });

  it("media.type=image 走 EntryContent（宿主阅读器），不手写正文", () => {
    render(
      <PluginEntryDetail
        entryId="e7"
        detail={{ header: "title-meta", media: { type: "image", position: "left", aspect: "4:3" } }}
        onBack={() => undefined}
      />,
    );
    expect(screen.getByTestId("entry-content").getAttribute("data-entry-id")).toBe(
      "e7",
    );
    expect(screen.queryByTestId("video-detail")).toBeNull();
    expect(root().dataset.detailMediaPosition).toBe("left");
    expect(root().dataset.detailMediaAspect).toBe("4:3");
  });

  it("无 detail / 未知取值 → minimal + none，回退不白屏", () => {
    render(<PluginEntryDetail entryId="e1" onBack={() => undefined} />);
    expect(root().dataset.detailHeader).toBe("minimal");
    expect(root().dataset.detailMedia).toBe("none");
    expect(screen.getByTestId("entry-content")).toBeTruthy();

    const unknown: PluginDetailSpec = { header: "fancy", media: { type: "hologram" } };
    const { container } = render(
      <PluginEntryDetail entryId="e2" detail={unknown} onBack={() => undefined} />,
    );
    const el = container.querySelector<HTMLElement>("[data-plugin-detail]")!;
    expect(el.dataset.detailHeader).toBe("minimal");
    expect(el.dataset.detailMedia).toBe("none");
  });

  it("返回按钮触发 onBack", () => {
    const onBack = vi.fn();
    render(<PluginEntryDetail entryId="e3" onBack={onBack} />);
    fireEvent.click(screen.getByText("plugins.plugin_view_back"));
    expect(onBack).toHaveBeenCalledTimes(1);
  });
});
