import { getProxiedAudioUrl } from "@/lib/image-proxy";
import type { Entry } from "@/types/api";

const AUDIO_EXTENSIONS = new Set([
  ".mp3",
  ".m4a",
  ".aac",
  ".ogg",
  ".opus",
  ".wav",
  ".flac",
]);

/** 按 enclosure MIME 优先、URL 后缀兜底，决定下载文件扩展名 */
export function episodeFileExtension(
  contentType: string | undefined,
  audioUrl: string | undefined,
): string {
  const type = (contentType ?? "").toLowerCase().split(";")[0]?.trim() ?? "";
  if (type === "audio/mpeg" || type === "audio/mp3") return ".mp3";
  if (type === "audio/aac" || type === "audio/aacp") return ".aac";
  if (type === "audio/mp4" || type === "audio/x-m4a" || type === "audio/m4a") {
    return ".m4a";
  }
  if (type === "audio/ogg" || type === "audio/opus") return ".ogg";
  if (type === "audio/wav" || type === "audio/x-wav" || type === "audio/wave") {
    return ".wav";
  }
  if (type === "audio/flac" || type === "audio/x-flac") return ".flac";

  if (audioUrl) {
    try {
      const pathname = new URL(audioUrl, "https://example.com").pathname;
      const match = pathname.toLowerCase().match(/(\.[a-z0-9]+)$/);
      if (match?.[1] && AUDIO_EXTENSIONS.has(match[1])) return match[1];
    } catch {
      // URL 非法时退回 .mp3
    }
  }
  return ".mp3";
}

/** 用节目标题生成安全的下载文件名（去掉路径分隔符/控制字符，限制长度） */
export function episodeDownloadFilename(entry: Entry): string {
  const withoutControls = Array.from((entry.title ?? "").normalize("NFKC"))
    .filter((char) => {
      const code = char.charCodeAt(0);
      return code >= 0x20 && code !== 0x7f;
    })
    .join("");
  const raw = withoutControls
    .replace(/[\\/:*?"<>|]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .replace(/[. ]+$/g, "");
  const base = Array.from(raw).slice(0, 120).join("") || "podcast";
  return `${base}${episodeFileExtension(entry.enclosureType, entry.enclosureUrl)}`;
}

/**
 * 下载单集：走媒体代理（带 token，跨站 CDN 也能下），用同源 download 属性落盘。
 * 返回 false 表示这一集没有音频地址。
 */
export function downloadPodcastEpisode(entry: Entry): boolean {
  if (!entry.enclosureUrl) return false;
  const href = getProxiedAudioUrl(entry.enclosureUrl, entry.url ?? undefined);
  const anchor = document.createElement("a");
  anchor.href = href;
  anchor.download = episodeDownloadFilename(entry);
  anchor.rel = "noopener";
  anchor.style.display = "none";
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
  return true;
}
