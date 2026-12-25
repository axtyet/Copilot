import { describe, expect, it } from "vitest";
import { render, screen } from "@testing-library/react";
import { EntryReasonChips } from "./EntryReasonChips";

const reasons = [
  { type: "interest", label: "常读话题", impact: "positive" as const },
  { type: "source", label: "同类来源", impact: "neutral" as const },
  { type: "fallback", label: "按新鲜度排序", impact: "neutral" as const },
  { type: "feedback", label: "反馈相关", impact: "negative" as const },
];

describe("EntryReasonChips", () => {
  it("最多展示 3 条理由，只显示 label 不显示分数", () => {
    render(<EntryReasonChips reasons={reasons} />);
    const chips = screen.getAllByTestId("entry-reason-chips");
    expect(chips).toHaveLength(1);
    expect(screen.getByText("常读话题")).toBeTruthy();
    expect(screen.getByText("同类来源")).toBeTruthy();
    expect(screen.getByText("按新鲜度排序")).toBeTruthy();
    // 第 4 条被截断
    expect(screen.queryByText("反馈相关")).toBeNull();
  });

  it("无 reasons 或空数组时不渲染", () => {
    const { rerender } = render(<EntryReasonChips />);
    expect(screen.queryByTestId("entry-reason-chips")).toBeNull();
    rerender(<EntryReasonChips reasons={[]} />);
    expect(screen.queryByTestId("entry-reason-chips")).toBeNull();
  });
});
