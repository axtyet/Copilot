import { request } from "@/api";

/**
 * 远程访问（Cloudflare 隧道 / Tailscale）插件清单前端契约。
 *
 * 与后端 `GET /api/remote-access` 一一对应（backend/internal/service/remote_access_service.go）：
 * 条目只含已安装且 manifest 声明 `remote.access` 的插件；`endpoints` 恒为数组（空 `[]`）。
 * Message / Endpoints 由插件保证不含凭据。
 */

/** 访问地址类型：公网隧道 / 仅 Tailnet / 登录引导链接。 */
export type RemoteAccessEndpointKind = "public" | "tailnet" | "login" | string;

export interface RemoteAccessEndpoint {
  /** 界面展示名，如「临时隧道」「自有域名」「Tailnet」。 */
  label: string;
  /** 访问地址（http(s) URL）。 */
  url: string;
  kind?: RemoteAccessEndpointKind;
}

/** 插件上报的运行状态（与后端 State 枚举一致；未知状态按文案兜底渲染）。 */
export type RemoteAccessState =
  | "unconfigured"
  | "starting"
  | "needs_login"
  | "running"
  | "error"
  | "stopped"
  | "disabled"
  | "unauthorized";

export interface RemoteAccessItem {
  pluginId: string;
  name: string;
  description: string;
  version?: string;
  /** 插件是否已启用。 */
  enabled: boolean;
  /** 声明的 remote.access 等权限是否已授权。 */
  granted: boolean;
  state: string;
  /** 人话状态说明 / 可操作提示（不含凭据）。 */
  message?: string;
  /** 出错时的补充错误信息（不含凭据）。 */
  error?: string;
  endpoints: RemoteAccessEndpoint[];
}

interface RemoteAccessListResult {
  items: RemoteAccessItem[];
}

/** 拉取远程访问清单；空 slice 后端可能序列化成 null，这里统一摊成空数组。 */
export function fetchRemoteAccess(): Promise<RemoteAccessItem[]> {
  return request<RemoteAccessListResult>("/api/remote-access").then(
    (data) => data?.items ?? [],
  );
}
