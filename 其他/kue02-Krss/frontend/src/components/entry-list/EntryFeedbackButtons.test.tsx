import { describe, it, expect, vi, beforeEach } from "vitest";
import { fireEvent, render, screen } from "@testing-library/react";
import { EntryFeedbackButtons, entryFeedbackHoverClass } from "./EntryFeedbackButtons";
import type { Entry } from "@/types/api";

const { setInterestedMutate, setNotInterestedMutate } = vi.hoisted(() => ({
  setInterestedMutate: vi.fn(),
  setNotInterestedMutate: vi.fn(),
}));

vi.mock("@/hooks/useEntries", () => ({
  useSetInterested: () => ({ mutate: setInterestedMutate }),
  useSetNotInterested: () => ({ mutate: setNotInterestedMutate }),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
  }),
}));

const baseEntry: Entry = {
  id: "e1",
  feedId: "f1",
  title: "条目",
  content: "",
  read: false,
  starred: false,
  muted: false,
  publishedAt: "2026-12-24T00:00:00Z",
  createdAt: "2026-12-24T00:00:00Z",
  updatedAt: "2026-12-24T00:00:00Z",
};

beforeEach(() => {
  vi.clearAllMocks();
});

describe("EntryFeedbackButtons", () => {
  it("直接渲染感兴趣 / 不感兴趣两个图标按钮，并带桌面悬停 / 移动端常显样式", () => {
    render(<EntryFeedbackButtons entry={baseEntry} className={entryFeedbackHoverClass} />);

    const interested = screen.getByTestId("entry-interested-button");
    const notInterested = screen.getByTestId("entry-not-interested-button");
    expect(interested.getAttribute("aria-label")).toBe("entry.interested");
    expect(notInterested.getAttribute("aria-label")).toBe("entry.not_interested");
    expect(interested.getAttribute("aria-pressed")).toBe("false");
    expect(notInterested.getAttribute("aria-pressed")).toBe("false");

    const wrapper = screen.getByTestId("entry-feedback-actions");
    expect(wrapper.className).toContain("sm:opacity-0");
    expect(wrapper.className).toContain("sm:group-hover:opacity-100");
  });

  it("点感兴趣调用 useSetInterested({value:true})，且不冒泡到卡片点击", () => {
    const onParentClick = vi.fn();
    render(
      <div onClick={onParentClick}>
        <EntryFeedbackButtons entry={baseEntry} />
      </div>,
    );

    fireEvent.click(screen.getByTestId("entry-interested-button"));
    expect(setInterestedMutate).toHaveBeenCalledTimes(1);
    expect(setInterestedMutate).toHaveBeenCalledWith(
      { id: "e1", value: true },
      expect.objectContaining({ onError: expect.any(Function) }),
    );
    expect(onParentClick).not.toHaveBeenCalled();
  });

  it("已感兴趣时再点 = 撤销（value:false），aria-pressed=true", () => {
    render(<EntryFeedbackButtons entry={{ ...baseEntry, interested: true }} />);

    const interested = screen.getByTestId("entry-interested-button");
    expect(interested.getAttribute("aria-pressed")).toBe("true");
    expect(interested.getAttribute("aria-label")).toBe("entry.interested_off");
    expect(interested.className).toContain("text-emerald-600");

    fireEvent.click(interested);
    expect(setInterestedMutate).toHaveBeenCalledWith(
      { id: "e1", value: false },
      expect.anything(),
    );
  });

  it("点不感兴趣调用 useSetNotInterested({value:true})；已不感兴趣时再点撤销", () => {
    const { rerender } = render(<EntryFeedbackButtons entry={baseEntry} />);
    fireEvent.click(screen.getByTestId("entry-not-interested-button"));
    expect(setNotInterestedMutate).toHaveBeenCalledWith(
      { id: "e1", value: true },
      expect.anything(),
    );

    rerender(<EntryFeedbackButtons entry={{ ...baseEntry, notInterested: true }} />);
    const notInterested = screen.getByTestId("entry-not-interested-button");
    expect(notInterested.getAttribute("aria-pressed")).toBe("true");
    expect(notInterested.className).toContain("text-destructive");
    fireEvent.click(notInterested);
    expect(setNotInterestedMutate).toHaveBeenLastCalledWith(
      { id: "e1", value: false },
      expect.anything(),
    );
  });
});
