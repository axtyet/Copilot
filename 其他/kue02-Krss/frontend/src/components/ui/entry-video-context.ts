import { createContext, useContext } from "react";
import type { Entry, Feed, ListViewType } from "@/types/api";

/**
 * 内嵌视频宿主描述：标识「当前这棵正文子树属于哪一条条目」。
 *
 * 正文里的 `<video>`（ArticleContent 解析 HTML 生成）本身不知道自己属于哪条条目，
 * 视频小窗要跨视图跟随、点回正确来源，必须由条目级组件（列表卡片 / 正文详情 /
 * 收藏页）通过本 Context 把条目描述传下来。
 *
 * 视频详情（VideoDetail）不提供本 Context：它自己在 effect 里登记会话，
 * 内嵌播放器读到 null 就只做纯展示，不接入小窗。
 */
export interface EntryVideoHost {
  entry: Entry;
  feed?: Feed | null;
  /** 已读判定所属视图（article / social / recommended / notification / favorites…） */
  view?: ListViewType;
  /** 小窗点回时的导航地址；缺省由 store 按当前路由兜底 */
  returnHref?: string;
  /**
   * 是否为「详情宿主」（第三栏正文 / 社交详情 EntryContent，非列表卡片）。
   * 详情宿主从小窗点回时，内嵌视频续播到记录进度并自动起播；列表宿主即使有续播位置
   * 也不做无手势自动播放。
   */
  detail?: boolean;
}

export const EntryVideoContext = createContext<EntryVideoHost | null>(null);

/** 读取当前内嵌视频宿主；不在宿主子树内时为 null。 */
export function useEntryVideoHost(): EntryVideoHost | null {
  return useContext(EntryVideoContext);
}
