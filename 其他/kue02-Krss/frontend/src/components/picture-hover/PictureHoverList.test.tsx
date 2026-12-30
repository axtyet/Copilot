import { fireEvent, render } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));
vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({ data: { summaryLanguage: "zh-CN" } }),
}));
vi.mock("@/hooks/useEntries", () => ({
  useSetInterested: () => ({ mutate: vi.fn() }),
  useSetNotInterested: () => ({ mutate: vi.fn() }),
}));

import { PictureHoverList } from "./PictureHoverList";

const entry = {
  id: "1",
  feedId: "10",
  title: "A picture",
  url: "https://example.com/post",
  content: "",
  thumbnailUrl: "https://example.com/a.jpg",
  read: false,
  starred: false,
  muted: false,
  createdAt: "2026-01-01T00:00:00Z",
  updatedAt: "2026-01-01T00:00:00Z",
} as unknown as Entry;

const feed = { id: "10", title: "F", type: "picture", iconPath: undefined } as unknown as Feed;

describe("PictureHoverList 订阅图标角标", () => {
  it("默认设置下渲染角标组件，点角标跳订阅", () => {
    const onSelectFeedFromEntry = vi.fn();
    const onSelectEntry = vi.fn();
    const { container } = render(
      <PictureHoverList
        items={[{ entry, feed }]}
        onSelectEntry={onSelectEntry}
        onSelectFeedFromEntry={onSelectFeedFromEntry}
      />,
    );
    const badge = container.querySelector('[data-slot="feed-icon-badges"]');
    expect(badge).not.toBeNull();
    fireEvent.click(badge!);
    expect(onSelectFeedFromEntry).toHaveBeenCalledWith("10");
    expect(onSelectEntry).not.toHaveBeenCalled();
  });
});
