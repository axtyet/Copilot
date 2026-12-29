import type { MobileEntryPagerProps } from "./MobileEntryPager";

type PagerBackProps = Pick<MobileEntryPagerProps, "onBack" | "onBackDragOffset">;

/**
 * 跟手返回只在文章视图正文启用：非文章视图不传 onBack / onBackDragOffset，
 * pager 的 backZoneActive 会跟着变为 false，整屏手势都归滑动切篇。
 */
export function getMobileEntryPagerBackProps(
  contentType: string,
  onBack: NonNullable<MobileEntryPagerProps["onBack"]>,
  onBackDragOffset: NonNullable<MobileEntryPagerProps["onBackDragOffset"]>,
): PagerBackProps {
  if (contentType !== "article") return {};
  return { onBack, onBackDragOffset };
}
