/**
 * 把后端返回的知乎安全验证跳转地址转成同源内嵌代理地址。
 *
 * 只接受 zhihu.com 或当前站点（单测 fixture）下的 /account/ 路径，带上二维码会话 key（zk），
 * 真正的页面与接口由 Krss 后端代理到知乎，并复用同一个扫码会话 cookie jar。
 */
export function buildZhihuVerifyUrl(
  key: string,
  redirect?: string,
): string | null {
  if (!key || !redirect) return null;
  try {
    const origin =
      typeof window === "undefined" ? "http://localhost" : window.location.origin;
    const url = new URL(redirect, origin);
    const hostOk =
      /(^|\.)zhihu\.com$/i.test(url.hostname) ||
      (typeof window !== "undefined" &&
        url.hostname === window.location.hostname);
    if (!hostOk || !url.pathname.startsWith("/account/")) return null;
    url.searchParams.delete("zk");
    url.searchParams.set("zk", key);
    return `${url.pathname}?${url.searchParams.toString()}`;
  } catch {
    return null;
  }
}
