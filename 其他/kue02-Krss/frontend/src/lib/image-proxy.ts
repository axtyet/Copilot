/**
 * Convert relative URL to absolute URL based on the article link
 */
import { API_BASE_URL, apiUrl } from "@/lib/server-url";
import { LS_KEYS, readLocalValue } from "@/lib/settings-storage";

export function toAbsoluteUrl(
  url: string,
  baseUrl: string | undefined,
): string | null {
  if (!url) return null;

  // Already absolute URL
  if (url.startsWith("http://") || url.startsWith("https://")) {
    return url;
  }

  // Protocol-relative URL
  if (url.startsWith("//")) {
    return `https:${url}`;
  }

  // Data URI or already proxied - return as is
  if (url.startsWith("data:") || url.startsWith("/api/")) {
    return url;
  }

  // Relative URL - need base URL
  if (!baseUrl) return null;

  try {
    const base = new URL(baseUrl);

    // Absolute path (starts with /)
    if (url.startsWith("/")) {
      return `${base.origin}${url}`;
    }

    // Relative path
    const basePath = base.pathname.substring(
      0,
      base.pathname.lastIndexOf("/") + 1,
    );
    return `${base.origin}${basePath}${url}`;
  } catch {
    return null;
  }
}

/**
 * Encode string to Base64 URL-safe format
 * Handles Unicode characters by encoding to UTF-8 first
 */
function toBase64Url(str: string): string {
  // Convert Unicode string to UTF-8 bytes, then to base64
  const utf8 = encodeURIComponent(str).replace(/%([0-9A-F]{2})/g, (_, p1) =>
    String.fromCharCode(parseInt(p1, 16)),
  );
  return btoa(utf8).replace(/\+/g, "-").replace(/\//g, "_");
}

/**
 * Get proxied image URL
 */
export function getProxiedImageUrl(src: string, articleUrl?: string): string {
  const absoluteUrl = toAbsoluteUrl(src, articleUrl);
  if (!absoluteUrl) return src;

  // Skip data URIs; 已代理的相对地址要补上服务器基址（App 内源是 mygo://localhost）
  if (absoluteUrl.startsWith("data:")) {
    return absoluteUrl;
  }
  if (absoluteUrl.startsWith("/api/")) {
    return apiUrl(absoluteUrl);
  }

  let url = apiUrl(`/api/proxy/image/${toBase64Url(absoluteUrl)}`);
  // Pass article URL as referer for CDN anti-hotlinking
  if (articleUrl) {
    url += `?ref=${toBase64Url(articleUrl)}`;
  }
  return url;
}

/**
 * 音频代理地址（issue #13）：与图片同一接口（/api/proxy/image 支持 Range 与 audio/*）。
 * App（自定义 scheme）里 `<audio>` 带不了 Authorization 头、跨站也不带 cookie，
 * 因此非空 API_BASE_URL 时把 token 附在查询串里（后端只对媒体代理路径认 query token）。
 */
export function getProxiedAudioUrl(src: string, articleUrl?: string): string {
  let url = getProxiedImageUrl(src, articleUrl);
  if (API_BASE_URL && !url.startsWith("data:")) {
    const token = readLocalValue(LS_KEYS.authToken);
    if (token) {
      url += `${url.includes("?") ? "&" : "?"}token=${encodeURIComponent(token)}`;
    }
  }
  return url;
}

/**
 * 视频代理地址：与图片同一接口（支持 Range 206 流式与 video/*）。
 *
 * 网页同源构建靠 cookie 鉴权，但 cookie 可能被其它实例的 JWT secret 顶失效；App 自定义
 * scheme 里 `<video>` 又带不了 Authorization 头、跨站也不带 cookie。因此网页与 App 构建
 * 都把登录 token 附在查询串里（后端只对只读的 /api/proxy/image/* 认 query token，访问日志
 * 只记 path、不落查询串）。token 缺失就不附；已有 `?ref=` 时用 `&` 拼接。
 */
export function getProxiedVideoUrl(src: string, articleUrl?: string): string {
  let url = getProxiedImageUrl(src, articleUrl);
  if (url.startsWith("data:")) {
    return url;
  }
  const token = readLocalValue(LS_KEYS.authToken);
  if (token) {
    url += `${url.includes("?") ? "&" : "?"}token=${encodeURIComponent(token)}`;
  }
  return url;
}
