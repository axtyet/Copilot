import type { SelectionType } from "@/hooks/useSelection";
import type { ListViewType } from "@/types/api";

export interface RouteState {
  selection: SelectionType;
  entryId: string | null;
  unreadOnly: boolean;
  contentType: ListViewType;
}

function parseContentType(value: string | null): ListViewType {
  if (
    value === "picture" ||
    value === "notification" ||
    value === "social" ||
    value === "video" ||
    value === "podcast"
  ) {
    return value;
  }
  if (value === "recommended") {
    return "recommended";
  }
  if (value === "allview") {
    return "allview";
  }
  return "article";
}

/**
 * 星标叠加层：`starred=true` 表示在当前条目列表上叠加星标筛选；
 * `starredScope=all` 表示「全部星标」（全局，不带范围）。
 *
 * 兼容旧链接 `/starred(/:entryId)?scope=view|all`：解析成「全部」基础选择 + 星标叠加，
 * `scope=all` 即全局全部星标，其余视为当前列表范围。
 */
function readStarredOverlay(search: string): {
  starred?: boolean;
  starredAll?: boolean;
} {
  const params = new URLSearchParams(search);
  const starred = params.get("starred") === "true";
  const starredAll = params.get("starredScope") === "all";
  if (!starred) return {};
  return { starred: true, starredAll };
}

/**
 * 解析 URL 到路由状态。
 * `defaultUnreadOnly` = 地址栏没带 `?unread` 时用哪一档（由调用方从界面设置传入）。
 */
export function parseRoute(
  pathname: string,
  search: string,
  defaultUnreadOnly = true,
): RouteState {
  const params = new URLSearchParams(search);
  const unreadParam = params.get("unread");
  const unreadOnly =
    unreadParam === "true"
      ? true
      : unreadParam === "false"
        ? false
        : defaultUnreadOnly;
  const contentType = parseContentType(params.get("type"));

  const segments = pathname.replace(/^\//, "").split("/").filter(Boolean);

  // Legacy: `/starred/:entryId?`（旧全局星标视图）→ 全部 + 星标叠加
  if (segments[0] === "starred") {
    const legacyScopeAll = params.get("scope") === "all";
    return {
      selection: {
        type: "all",
        starred: true,
        starredAll: legacyScopeAll,
      },
      entryId: segments[1] ?? null,
      unreadOnly: false,
      contentType,
    };
  }

  if (segments[0] === "feed" && segments[1]) {
    return {
      selection: {
        type: "feed",
        feedId: segments[1],
        ...readStarredOverlay(search),
      },
      entryId: segments[2] ?? null,
      unreadOnly,
      contentType,
    };
  }

  if (segments[0] === "folder" && segments[1]) {
    return {
      selection: {
        type: "folder",
        folderId: segments[1],
        ...readStarredOverlay(search),
      },
      entryId: segments[2] ?? null,
      unreadOnly,
      contentType,
    };
  }

  if (segments[0] === "favorites") {
    return {
      selection: { type: "favorites" },
      entryId: segments[1] ?? null,
      unreadOnly: false,
      contentType,
    };
  }

  // 默认：/all 或 /
  return {
    selection: { type: "all", ...readStarredOverlay(search) },
    entryId: segments[1] ?? null,
    unreadOnly,
    contentType,
  };
}

export function buildPath(
  selection: SelectionType,
  entryId?: string | null,
  unreadOnly?: boolean,
  contentType?: ListViewType,
): string {
  const params = new URLSearchParams();
  if (unreadOnly !== undefined) {
    params.set("unread", unreadOnly ? "true" : "false");
  }

  let path: string;
  switch (selection.type) {
    case "feed":
      path = entryId ? `/feed/${selection.feedId}/${entryId}` : `/feed/${selection.feedId}`;
      break;
    case "folder":
      path = entryId ? `/folder/${selection.folderId}/${entryId}` : `/folder/${selection.folderId}`;
      break;
    case "favorites":
      path = entryId ? `/favorites/${entryId}` : "/favorites";
      break;
    default:
      path = entryId ? `/all/${entryId}` : "/all";
  }

  if (selection.starred) {
    params.set("starred", "true");
    if (selection.starredAll) params.set("starredScope", "all");
  }
  if (contentType) params.set("type", contentType);

  const query = params.toString();
  return query ? `${path}?${query}` : path;
}

/** 判断路径是否为「添加订阅源」页（弹窗层，不影响主列表路由） */
export function isAddFeedPath(pathname: string): boolean {
  return pathname === "/add-feed";
}
