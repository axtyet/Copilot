import { describe, it, expect, vi, beforeEach } from "vitest";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { EntryFeedbackButtons, entryFeedbackHoverClass } from "./EntryFeedbackButtons";
import type { Entry } from "@/types/api";

const hoisted = vi.hoisted(() => {
  const tFn = (key: string) => key;
  return {
    tFn,
    setInterestedMutate: vi.fn(),
    setNotInterestedMutate: vi.fn(
      (_vars: unknown, opts?: { onSuccess?: () => void; onError?: () => void }) => {
        opts?.onSuccess?.();
      },
    ),
    optionsApi: {
      getRecommendFeedbackOptions: vi.fn(async () => ({
        entryId: "e1",
        feed: { id: "f1", title: "订阅" },
        author: { key: "author-key", label: "作者" },
        tags: [{ id: "t1", name: "标签", slug: "tag" }],
        notInterested: true,
        moreLike: false,
      })),
      createRecommendConstraint: vi.fn(),
    },
  };
});

vi.mock("@/hooks/useEntries", () => ({
  useSetInterested: () => ({ mutate: hoisted.setInterestedMutate }),
  useSetNotInterested: () => ({ mutate: hoisted.setNotInterestedMutate }),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: hoisted.tFn }),
}));

vi.mock("@/api", () => hoisted.optionsApi);

vi.mock("@/stores/toast-store", () => ({ showToast: vi.fn() }));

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

function renderButtons(entry: Entry) {
  return render(
    <QueryClientProvider client={new QueryClient()}>
      <EntryFeedbackButtons entry={entry} className={entryFeedbackHoverClass} />
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
});

describe("EntryFeedbackButtons", () => {
  it("直接渲染感兴趣 / 不感兴趣两个图标按钮，并带桌面悬停 / 移动端常显样式", () => {
    renderButtons(baseEntry);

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
        <QueryClientProvider client={new QueryClient()}>
          <EntryFeedbackButtons entry={baseEntry} />
        </QueryClientProvider>
      </div>,
    );

    fireEvent.click(screen.getByTestId("entry-interested-button"));
    expect(hoisted.setInterestedMutate).toHaveBeenCalledTimes(1);
    expect(hoisted.setInterestedMutate).toHaveBeenCalledWith(
      { id: "e1", value: true },
      expect.objectContaining({ onError: expect.any(Function) }),
    );
    expect(onParentClick).not.toHaveBeenCalled();
  });

  it("已感兴趣时再点 = 撤销（value:false），aria-pressed=true", () => {
    renderButtons({ ...baseEntry, interested: true });

    const interested = screen.getByTestId("entry-interested-button");
    expect(interested.getAttribute("aria-pressed")).toBe("true");
    expect(interested.getAttribute("aria-label")).toBe("entry.interested_off");
    expect(interested.className).toContain("text-emerald-600");

    fireEvent.click(interested);
    expect(hoisted.setInterestedMutate).toHaveBeenCalledWith(
      { id: "e1", value: false },
      expect.anything(),
    );
  });

  it("点不感兴趣调用 useSetNotInterested({value:true})；已不感兴趣时再点撤销", () => {
    const { rerender } = renderButtons(baseEntry);
    fireEvent.click(screen.getByTestId("entry-not-interested-button"));
    expect(hoisted.setNotInterestedMutate).toHaveBeenCalledWith(
      { id: "e1", value: true },
      expect.anything(),
    );

    rerender(
      <QueryClientProvider client={new QueryClient()}>
        <EntryFeedbackButtons entry={{ ...baseEntry, notInterested: true }} />
      </QueryClientProvider>,
    );
    const notInterested = screen.getByTestId("entry-not-interested-button");
    expect(notInterested.getAttribute("aria-pressed")).toBe("true");
    expect(notInterested.className).toContain("text-destructive");
    fireEvent.click(notInterested);
    expect(hoisted.setNotInterestedMutate).toHaveBeenLastCalledWith(
      { id: "e1", value: false },
      expect.anything(),
    );
  });

  it("点不感兴趣成功后出现带「撤销 / 调整」的提示条", async () => {
    renderButtons(baseEntry);
    fireEvent.click(screen.getByTestId("entry-not-interested-button"));

    await waitFor(() =>
      expect(screen.getByTestId("entry-feedback-banner")).toBeTruthy(),
    );
    expect(screen.getByTestId("feedback-undo")).toBeTruthy();
    expect(screen.getByTestId("feedback-adjust")).toBeTruthy();
  });

  it("提示条点撤销再次调 useSetNotInterested({value:false}) 并收起提示条", async () => {
    renderButtons(baseEntry);
    fireEvent.click(screen.getByTestId("entry-not-interested-button"));
    await waitFor(() => screen.getByTestId("entry-feedback-banner"));

    fireEvent.click(screen.getByTestId("feedback-undo"));
    expect(hoisted.setNotInterestedMutate).toHaveBeenLastCalledWith(
      { id: "e1", value: false },
      expect.anything(),
    );
  });

  it("提示条点调整打开反馈弹窗并加载选项", async () => {
    renderButtons(baseEntry);
    fireEvent.click(screen.getByTestId("entry-not-interested-button"));
    await waitFor(() => screen.getByTestId("entry-feedback-banner"));

    fireEvent.click(screen.getByTestId("feedback-adjust"));
    await waitFor(() =>
      expect(screen.getByText("feedback.adjust_title")).toBeTruthy(),
    );
    expect(hoisted.optionsApi.getRecommendFeedbackOptions).toHaveBeenCalledWith("e1");
  });
});
