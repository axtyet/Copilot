import { describe, expect, it, vi } from "vitest";
import { getMobileEntryPagerBackProps } from "./mobile-entry-pager-back";

describe("getMobileEntryPagerBackProps", () => {
  const onBack = vi.fn();
  const onBackDragOffset = vi.fn();

  it("文章视图正文传入跟手返回与拖动回调", () => {
    expect(
      getMobileEntryPagerBackProps("article", onBack, onBackDragOffset),
    ).toEqual({ onBack, onBackDragOffset });
  });

  it.each([
    "recommended",
    "notification",
    "social",
    "picture",
    "video",
    "podcast",
  ])("%s 视图不传返回回调（整屏归滑动切篇）", (contentType) => {
    expect(
      getMobileEntryPagerBackProps(contentType, onBack, onBackDragOffset),
    ).toEqual({});
  });
});
