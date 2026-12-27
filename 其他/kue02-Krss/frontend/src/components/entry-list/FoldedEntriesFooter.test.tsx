import { render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { FoldedEntriesFooter } from "./FoldedEntriesFooter";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

const baseProps = {
  open: false,
  onToggle: vi.fn(),
  entries: [],
  feeds: new Map(),
  selectedEntryId: null,
  onSelectEntry: vi.fn(),
};

describe("FoldedEntriesFooter 折叠页脚", () => {
  it("折叠条数为 0 时整段不渲染（不留禁用态按钮）", () => {
    render(<FoldedEntriesFooter {...baseProps} count={0} />);
    expect(screen.queryByTestId("folded-entries-toggle")).toBeNull();
  });

  it("折叠条数大于 0 时渲染「查看折叠」入口", () => {
    render(<FoldedEntriesFooter {...baseProps} count={3} />);
    expect(screen.getByTestId("folded-entries-toggle")).toBeTruthy();
  });
});
