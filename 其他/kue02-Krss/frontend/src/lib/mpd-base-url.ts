/**
 * DASH MPD 的 BaseURL 归一化工具。
 *
 * 后端合成的 MPD 里 BaseURL 是站内相对路径（`/api/proxy/image/...`），浏览器直接
 * 交给 DashVideo 会按相对当前页解析，需要在前端补上当前 origin。这里只对**相对**
 * BaseURL 补 origin；已是绝对地址（`http(s)://…`）或协议相对（`//host/…`）的保持原样，
 * 避免把已有绝对地址拼坏。
 */

const BASE_URL_TAG_RE = /<BaseURL>([^<]*)<\/BaseURL>/g;
const ABSOLUTE_OR_PROTOCOL_RELATIVE_RE = /^(https?:)?\/\//i;

/** 相对路径补全 origin；绝对 / 协议相对地址原样返回。 */
export function resolveMpdBaseUrls(mpd: string, origin: string): string {
  return mpd.replace(BASE_URL_TAG_RE, (_match, inner: string) => {
    const raw = inner.trim();
    if (!raw || ABSOLUTE_OR_PROTOCOL_RELATIVE_RE.test(raw)) {
      return `<BaseURL>${inner}</BaseURL>`;
    }
    const resolved = raw.startsWith("/") ? `${origin}${raw}` : `${origin}/${raw}`;
    return `<BaseURL>${resolved}</BaseURL>`;
  });
}
