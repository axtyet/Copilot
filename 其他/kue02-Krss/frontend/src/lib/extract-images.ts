import { getProxiedImageUrl, toAbsoluteUrl } from "./image-proxy";
import { isSafeUrl } from "./url";

/**
 * Extract image URLs from HTML content.
 * Filters out data URIs and returns unique URLs.
 */
export function extractImagesFromHtml(html: string): string[] {
  if (!html) return [];

  const doc = new DOMParser().parseFromString(html, "text/html");
  const imgs = doc.querySelectorAll("img");

  const urls = new Set<string>();

  for (const img of imgs) {
    const src =
      img.src ||
      img.getAttribute("data-src") ||
      img.getAttribute("data-lazy-src");
    if (src && !src.startsWith("data:") && isSafeUrl(src)) {
      urls.add(src);
    }
  }

  return Array.from(urls);
}

/** 常见图床缩放/格式参数：同一张图的这些变体算同一张 */
const SIZE_QUERY_KEYS = new Set([
  "w",
  "width",
  "h",
  "height",
  "size",
  "quality",
  "q",
  "format",
  "fit",
  "crop",
  "resize",
  "auto",
  "dpr",
  "imageview2",
  "x-oss-process",
  "imwidth",
  "imheight",
  "imquality",
]);

/** 只影响格式/编码、不代表缩放变体的参数（如 ?format=jpg） */
const FORMAT_ONLY_QUERY_KEYS = new Set(["format"]);

/** `name=orig|original` 是原图标记：不进身份 key，也不算缩放 */
const ORIGINAL_NAME_VALUES = /^(orig|original)$/i;

/** `name=` 仅在这些取值下视为尺寸变体（Twitter/pbs 图床：small/medium/large） */
const SIZE_NAME_VALUES =
  /^(small|medium|large|thumb|thumbnail|tiny|mini|normal|\d+x\d+)$/i;

interface ImageIdentity {
  /** 同一张图（忽略协议、缩放参数、路径尺寸后缀）的身份 */
  key: string;
  /** 这个地址是否带缩放标记（尺寸参数 / 路径后缀） */
  resized: boolean;
  /** 显式原图标记（?name=orig|original） */
  explicitOriginal: boolean;
  /** 缩放变体之间的质量分：能读到的最大边长（路径 -WxH / w|width / name=small|large 等） */
  quality: number;
}

/** 图床 name= 档位对应的近似边长（按质量从大到小选同组最优） */
const NAME_SIZE_SCORE: Record<string, number> = {
  large: 4096,
  medium: 1200,
  normal: 640,
  small: 680,
  thumb: 150,
  thumbnail: 150,
  tiny: 16,
  mini: 16,
};

function parseNameScore(value: string): number {
  const dims = value.match(/^(\d{1,4})x(\d{1,4})$/);
  if (dims) return Math.max(Number(dims[1]), Number(dims[2]));
  return NAME_SIZE_SCORE[value.toLowerCase()] ?? 0;
}

/**
 * `size` / `resize` / `fit` / `crop` 这类尺寸参数的质量分：
 * - 纯数字（`size=800`、`resize=300px`）：按数值读；
 * - 宽高对（`resize=300,200`、`size=800x1200`）取较长边；Photon 的四段写法
 *   `crop=100,50,300,200` 第一对才是尺寸（后面那对是偏移），所以取第一对；
 * - 其余一律 0：`fit=cover`、`crop=entropy`、`crop=16:9`、`size=50%` 这类非尺寸取值
 *   不能当像素读，也就不会压过同组里同样没标尺寸的变体。
 */
function parseSizeParam(value: string): number {
  const text = value.trim();
  const plain = text.match(/^(\d{1,5}(?:\.\d+)?)(?:px)?$/i);
  if (plain) return Number(plain[1]);
  const pair = text.match(/(\d{1,5}(?:\.\d+)?)\s*[,x×]\s*(\d{1,5}(?:\.\d+)?)/);
  if (!pair) return 0;
  return Math.max(Number(pair[1]), Number(pair[2]));
}

/** 从 x-oss-process / imageview2 这类复合参数里抠出 w_300 / w/300 等尺寸 */
function parseCompositeSize(value: string): number {
  let best = 0;
  const re = /(?:^|[^\d])(?:w|width|h|height)[_/:=]?(\d{1,5})/gi;
  let match: RegExpExecArray | null;
  while ((match = re.exec(value)) !== null) {
    const size = Number(match[1]);
    if (Number.isFinite(size) && size > best) best = size;
  }
  return best;
}

/**
 * 给图片算一个「身份」：忽略协议、缩放查询参数、`-300x200` 这类路径尺寸后缀；
 * 同时标出它是不是缩放变体（原图优先逻辑用），并给缩放变体打质量分
 * （同组没有未缩放原图时，灯箱优先选较大的那一档）：
 * 路径 -WxH、w/width/h/height/imwidth/imheight、size/resize/fit/crop（单值或宽高对）、
 * name=small|large 档位、x-oss-process / imageview2 复合参数都参与。
 */
function analyzeImageIdentity(
  rawUrl: string,
  articleUrl?: string,
): ImageIdentity {
  const absolute = toAbsoluteUrl(rawUrl, articleUrl) ?? rawUrl;
  try {
    const parsed = new URL(absolute);
    let resized = false;
    let explicitOriginal = false;
    let quality = 0;

    let pathname = parsed.pathname;
    const pathSize = pathname.match(/[-_](\d{1,4})x(\d{1,4})(\.[A-Za-z0-9]+)$/);
    if (pathSize) {
      pathname = `${pathname.slice(0, pathSize.index)}${pathSize[3]}`;
      resized = true;
      quality = Math.max(
        quality,
        Number(pathSize[1]),
        Number(pathSize[2]),
      );
    }

    const keptParams: [string, string][] = [];
    parsed.searchParams.forEach((value, key) => {
      const lowerKey = key.toLowerCase();
      if (SIZE_QUERY_KEYS.has(lowerKey)) {
        if (!FORMAT_ONLY_QUERY_KEYS.has(lowerKey)) {
          resized = true;
        }
        if (
          lowerKey === "w" ||
          lowerKey === "width" ||
          lowerKey === "h" ||
          lowerKey === "height" ||
          lowerKey === "imwidth" ||
          lowerKey === "imheight" ||
          lowerKey === "size" ||
          lowerKey === "resize" ||
          lowerKey === "fit" ||
          lowerKey === "crop"
        ) {
          // size / resize / fit / crop 只认纯数字或宽高对，不回落 parseFloat
          //（否则 crop=16:9、size=50% 这类非尺寸取值会被当成像素）
          const size =
            lowerKey === "size" ||
            lowerKey === "resize" ||
            lowerKey === "fit" ||
            lowerKey === "crop"
              ? parseSizeParam(value)
              : Number.parseFloat(value);
          if (Number.isFinite(size) && size > quality) quality = size;
        } else if (
          lowerKey === "x-oss-process" ||
          lowerKey === "imageview2"
        ) {
          const size = parseCompositeSize(value);
          if (size > quality) quality = size;
        }
        return;
      }
      if (lowerKey === "name") {
        if (ORIGINAL_NAME_VALUES.test(value)) {
          explicitOriginal = true;
          return;
        }
        if (SIZE_NAME_VALUES.test(value)) {
          resized = true;
          const size = parseNameScore(value);
          if (size > quality) quality = size;
          return;
        }
      }
      keptParams.push([lowerKey, value]);
    });
    keptParams.sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));

    const query = keptParams.length
      ? `?${new URLSearchParams(keptParams).toString()}`
      : "";
    const port = parsed.port ? `:${parsed.port}` : "";
    return {
      key: `${parsed.hostname.toLowerCase()}${port}${pathname}${query}`,
      resized,
      explicitOriginal,
      quality,
    };
  } catch {
    return {
      key: `raw:${absolute}`,
      resized: false,
      explicitOriginal: false,
      quality: 0,
    };
  }
}

export interface EntryImageSourceVariants {
  /** 缩略图优先（基线顺序）：封面 / 文章行 / 悬停列表等场景用，不改其它视图取图行为 */
  thumbnailFirst: string[];
  /** 同一张图有原图变体时取原图（占位顺序不变）：灯箱画廊 / 逐张展开用 */
  preferOriginal: string[];
}

/**
 * 条目的原始图片地址（不经过代理）的两套视图：
 * thumbnailUrl 排第一，随后是正文里的图片（按出现顺序）。
 *
 * 去重规则：
 * - 代理后等价的地址（相对路径 / 协议相对 / 绝对地址）算同一张，恢复
 *   基线 `getEntryImages` 的代理后去重行为；
 * - 明显是尺寸变体的同一张图（如缩略图 `photo-300.jpg` 与正文 `photo.jpg`、
 *   `?name=small` 与 `?name=orig`）只算一张，避免单图条目被误判成多图；
 * - `thumbnailFirst` 保留最先出现的地址（缩略图优先，与基线一致，不放大列表小图流量）；
 * - `preferOriginal` 在同一张图有未缩放/原图变体时改用原图（灯箱/画廊避免低清），
 *   顺序与张数两套完全一致。
 */
export function getEntryImageSourceVariants(
  thumbnailUrl?: string,
  content?: string,
  articleUrl?: string,
): EntryImageSourceVariants {
  const candidates: string[] = [];
  if (thumbnailUrl) candidates.push(thumbnailUrl);
  if (content) candidates.push(...extractImagesFromHtml(content));

  const order: string[] = [];
  const groups = new Map<
    string,
    {
      first: string;
      best: string;
      bestCategory: number;
      bestQuality: number;
    }
  >();

  for (const candidate of candidates) {
    const identity = analyzeImageIdentity(candidate, articleUrl);
    // 显式原图 > 未缩放原图 > 较大的缩放变体
    const category = identity.explicitOriginal
      ? 2
      : identity.resized
        ? 0
        : 1;
    const existing = groups.get(identity.key);
    if (!existing) {
      order.push(identity.key);
      groups.set(identity.key, {
        first: candidate,
        best: candidate,
        bestCategory: category,
        bestQuality: identity.quality,
      });
      continue;
    }
    if (
      category > existing.bestCategory ||
      (category === existing.bestCategory &&
        category === 0 &&
        identity.quality > existing.bestQuality)
    ) {
      existing.best = candidate;
      existing.bestCategory = category;
      existing.bestQuality = identity.quality;
    }
  }

  const thumbnailFirst: string[] = [];
  const preferOriginal: string[] = [];
  for (const key of order) {
    const group = groups.get(key);
    if (!group) continue;
    thumbnailFirst.push(group.first);
    preferOriginal.push(group.best);
  }
  return { thumbnailFirst, preferOriginal };
}

/**
 * 条目的原始图片地址（不经过代理）：
 * 默认缩略图优先（其它视图沿用）；传 `{ preferOriginal: true }` 时同图优先原图（灯箱/画廊）。
 */
export function getEntryImageSources(
  thumbnailUrl?: string,
  content?: string,
  articleUrl?: string,
  options?: { preferOriginal?: boolean },
): string[] {
  const variants = getEntryImageSourceVariants(
    thumbnailUrl,
    content,
    articleUrl,
  );
  return options?.preferOriginal
    ? variants.preferOriginal
    : variants.thumbnailFirst;
}

/**
 * Get all images for an entry, combining thumbnailUrl and content images.
 * All URLs are proxied through the backend to handle anti-bot protection.
 */
export function getEntryImages(
  thumbnailUrl?: string,
  content?: string,
  articleUrl?: string,
): string[] {
  return getEntryImageSources(thumbnailUrl, content, articleUrl).map((img) =>
    getProxiedImageUrl(img, articleUrl),
  );
}
