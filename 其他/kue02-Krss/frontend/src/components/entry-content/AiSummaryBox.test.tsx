import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { AiSummaryBox } from "./AiSummaryBox";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

afterEach(cleanup);

function openMenu() {
  fireEvent.contextMenu(screen.getByText("一段摘要"));
}

describe("AiSummaryBox 右键重新摘要", () => {
  it("右键摘要出现「重新摘要」，点击后触发回调", () => {
    const onRegenerate = vi.fn();
    render(
      <AiSummaryBox
        content="一段摘要"
        onRegenerate={onRegenerate}
      />,
    );

    openMenu();
    const item = screen.getByText("entry.regenerate_summary");
    fireEvent.click(item);
    expect(onRegenerate).toHaveBeenCalledTimes(1);
  });

  it("没有回调时不挂右键菜单", () => {
    render(<AiSummaryBox content="一段摘要" />);
    openMenu();
    expect(screen.queryByText("entry.regenerate_summary")).toBeNull();
  });
});
