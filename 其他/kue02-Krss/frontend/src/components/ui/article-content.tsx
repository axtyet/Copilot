import {
  memo,
  useMemo,
  createElement,
  createContext,
  useCallback,
} from "react";
import { parseHtml } from "@/lib/parse-html";
import { getProxiedImageUrl } from "@/lib/image-proxy";
import { useImagePreviewStore } from "@/stores/image-preview-store";
import { ArticleImage, ArticleLinkContext } from "./article-image";
import { ArticleVideo } from "./article-video";
import { ArticleIframe } from "./article-iframe";

// Context for image preview - provides images list and open function
export interface ImagePreviewContextValue {
  images: string[];
  openPreview: (src: string) => void;
}

// eslint-disable-next-line react-refresh/only-export-components
export const ImagePreviewContext =
  createContext<ImagePreviewContextValue | null>(null);

// Extract image URLs from HTML content
function extractImagesFromHtml(html: string, articleUrl?: string): string[] {
  const images: string[] = [];
  // Match img tags and extract src attribute
  const imgRegex = /<img[^>]+src=["']([^"']+)["'][^>]*>/gi;
  let match;
  while ((match = imgRegex.exec(html)) !== null) {
    const src = match[1];
    if (src) {
      const proxiedSrc = getProxiedImageUrl(src, articleUrl);
      if (!images.includes(proxiedSrc)) {
        images.push(proxiedSrc);
      }
    }
  }
  return images;
}

// Global cache for image elements to prevent re-creation during content updates
// Key: articleUrl + imageSrc, Value: React element
const imageElementCache = new Map<string, React.ReactElement>();
/**
 * 50-2：正文头几张图算「首屏」，走 eager + fetchpriority=high。
 * 文字是 HTML 里现成的所以秒出，图片原来全是 loading="lazy" ⇒ 要等浏览器
 * 判定「快进视口了」才发请求，用户看到的就是「字都出来了，图还在等」。
 */
const PRIORITY_IMAGE_COUNT = 3;
const IMAGE_CACHE_MAX_SIZE = 200;
/** video 用同一个键规则单独一池：正文里的视频远少于图，20 足够覆盖一屏 */
const videoElementCache = new Map<string, React.ReactElement>();
const VIDEO_CACHE_MAX_SIZE = 20;
/** iframe 同理：正文更新（拉到全文 / 翻译）时不能把正在播放的内嵌视频重建重载。 */
const iframeElementCache = new Map<string, React.ReactElement>();
const IFRAME_CACHE_MAX_SIZE = 20;

// Simple LRU-like cleanup: remove oldest entries when cache exceeds max size
function pruneImageCache() {
  if (imageElementCache.size > IMAGE_CACHE_MAX_SIZE) {
    const keysToDelete = Array.from(imageElementCache.keys()).slice(
      0,
      imageElementCache.size - IMAGE_CACHE_MAX_SIZE,
    );
    keysToDelete.forEach((key) => imageElementCache.delete(key));
  }
}

function pruneVideoCache() {
  if (videoElementCache.size > VIDEO_CACHE_MAX_SIZE) {
    const keysToDelete = Array.from(videoElementCache.keys()).slice(
      0,
      videoElementCache.size - VIDEO_CACHE_MAX_SIZE,
    );
    keysToDelete.forEach((key) => videoElementCache.delete(key));
  }
}

function pruneIframeCache() {
  if (iframeElementCache.size > IFRAME_CACHE_MAX_SIZE) {
    const keysToDelete = Array.from(iframeElementCache.keys()).slice(
      0,
      iframeElementCache.size - IFRAME_CACHE_MAX_SIZE,
    );
    keysToDelete.forEach((key) => iframeElementCache.delete(key));
  }
}

export interface ArticleContentBlock {
  key: string;
  html: string;
  /** 双语对照（issue #31）：该块对应的原文 HTML；有值时先渲染原文块再渲染译文块。 */
  originalHtml?: string;
}

type ArticleContentProps =
  | {
      content: string;
      blocks?: never;
      articleUrl?: string;
      className?: string;
      /** 42-9：正文图片按容器宽自适应（社交视图/引文开启，文章视图维持 prose 原样） */
      fitImages?: boolean;
    }
  | {
      content?: never;
      blocks: ArticleContentBlock[];
      articleUrl?: string;
      className?: string;
      fitImages?: boolean;
    };

/**
 * Custom link component that opens in new tab
 */
function ArticleLink({
  href,
  children,
  ...props
}: React.AnchorHTMLAttributes<HTMLAnchorElement>) {
  return (
    <a href={href} target="_blank" rel="noopener noreferrer" {...props}>
      {children}
    </a>
  );
}

/**
 * Wrapper for table elements to enable horizontal scrolling on mobile
 */
function ArticleTable({
  children,
  ...props
}: React.TableHTMLAttributes<HTMLTableElement>) {
  return (
    <div className="article-table-wrapper overflow-x-auto max-w-full -webkit-overflow-scrolling-touch">
      <table {...props}>{children}</table>
    </div>
  );
}

const ArticleContentBlockRenderer = memo(function ArticleContentBlockRenderer({
  content,
  articleUrl,
  fitImages = false,
}: {
  content: string;
  articleUrl?: string;
  /** 42-9：正文图片按容器宽自适应（社交视图/引文开启，文章视图维持 prose 原样） */
  fitImages?: boolean;
}) {
  const renderedContent = useMemo(() => {
    if (!content) return null;
    // 50-2：这次解析里按顺序数图片序号（判定首屏那几张要 eager/高优先级）。
    // 局部变量而不是模块级：跨组件共享的计数器既会被并发解析串号，
    // 也会踩 react-hooks 的「不允许改外部变量」规则。
    let imagePriorityIndex = 0;

    const result = parseHtml(content, {
      components: {
        // eslint-disable-next-line @typescript-eslint/no-unused-vars
        img: ({ node: _, ...props }) => {
          const imgProps = props as React.ComponentProps<typeof ArticleImage>;
          const src = imgProps.src || "";
          // 50-2：按解析顺序给头几张打 priority（首屏图 eager + fetchpriority=high）。
          // 元素缓存键里带上它，换文档/换模式时不会把「高优先级」错用到别处。
          const priority = imagePriorityIndex < PRIORITY_IMAGE_COUNT;
          imagePriorityIndex += 1;
          // Use articleUrl + src as cache key
          // This ensures the same image is cached regardless of rendering mode
          // (string mode vs blocks mode), preventing flicker during translation
          // 42-9：fit 必须进 key —— 同一张图在文章视图（fit=false）与社交视图（fit=true）
          // 是两种盒子，共用缓存会把先渲染的那种盒子错误复用到另一种。
          const cacheKey = `${articleUrl || ""}-${src}-${fitImages ? "fit" : "raw"}-${priority ? "p" : "n"}`;

          // Reuse cached element to prevent re-creation during translation updates
          if (imageElementCache.has(cacheKey)) {
            return imageElementCache.get(cacheKey)!;
          }

          // Create new element and cache it
          const element = createElement(ArticleImage, {
            ...imgProps,
            fit: fitImages,
            priority,
            key: cacheKey,
          });
          imageElementCache.set(cacheKey, element);
          pruneImageCache();
          return element;
        },
        video: ({ node, ...props }) => {
          const videoProps = props as React.ComponentProps<typeof ArticleVideo>;
          const src = videoProps.src || "";
          // 与 img 同理做元素缓存（key = articleUrl + 节点偏移 + src）。
          // 不缓存的后果不仅是闪烁：`useAutoReadable` 拉到正文后 content 变化会让
          // 这里的 useMemo 重算，video 节点被**新元素替换**——即使用户正悬停播放，
          // 播放中的 <video> 会被卸载、换成一个从头开始的实例，悬停播放/进度条直接失效
          // （真机复现：阅读页 hover 后 video 反复卸载，readyState 永远 0）。
          // 复审 P2：source-only 视频的 src 为空，同一篇里多个会撞同一个 key；
          // 加上节点在原文里的 offset，保证每个 <video> 节点各自缓存。
          const nodeOffset = node?.position?.start?.offset ?? 0;
          const cacheKey = `${articleUrl || ""}-${nodeOffset}-${src}`;
          if (videoElementCache.has(cacheKey)) {
            return videoElementCache.get(cacheKey)!;
          }
          const element = createElement(ArticleVideo, {
            ...videoProps,
            key: cacheKey,
          });
          videoElementCache.set(cacheKey, element);
          pruneVideoCache();
          return element;
        },
        iframe: ({ node: iframeNode, ...props }) => {
          const nodeOffset = iframeNode?.position?.start?.offset ?? 0;
          const cacheKey = `${articleUrl || ""}-iframe-${nodeOffset}-${
            props.src || ""
          }`;
          if (iframeElementCache.has(cacheKey)) {
            return iframeElementCache.get(cacheKey)!;
          }
          const element = createElement(ArticleIframe, {
            ...(props as React.ComponentProps<typeof ArticleIframe>),
            key: cacheKey,
          });
          iframeElementCache.set(cacheKey, element);
          pruneIframeCache();
          return element;
        },
        // eslint-disable-next-line @typescript-eslint/no-unused-vars
        a: ({ node: _, ...props }) =>
          createElement(ArticleLink, props as React.ComponentProps<"a">),
        // eslint-disable-next-line @typescript-eslint/no-unused-vars
        table: ({ node: _, ...props }) =>
          createElement(ArticleTable, props as React.ComponentProps<"table">),
      },
    });

    return result.toContent();
  }, [content, articleUrl, fitImages]);

  return <>{renderedContent}</>;
});

/**
 * Article content renderer using React component tree
 * This allows React to diff only the changed parts, keeping images stable
 */
export function ArticleContent(props: ArticleContentProps) {
  const { articleUrl, className, fitImages = false } = props;
  // 拆出「正则真正吃到的输入」。原来直接依赖 [props, articleUrl]：props 是父组件
  // 每次渲染新建的对象 ⇒ 依赖永远不等 ⇒ 每帧都把整篇正文的正则扫描重跑一遍
  // （实测文章视图里父组件随阅读进度条等状态重渲染，这条就在热路径上）。
  const content = props.content;
  const blocks = props.blocks;
  const openImagePreview = useImagePreviewStore((s) => s.open);

  // Extract all images from content upfront
  const images = useMemo(() => {
    if (blocks) {
      const allImages: string[] = [];
      for (const block of blocks) {
        if (block.originalHtml) {
          for (const img of extractImagesFromHtml(block.originalHtml, articleUrl)) {
            if (!allImages.includes(img)) {
              allImages.push(img);
            }
          }
        }
        const blockImages = extractImagesFromHtml(block.html, articleUrl);
        for (const img of blockImages) {
          if (!allImages.includes(img)) {
            allImages.push(img);
          }
        }
      }
      return allImages;
    } else if (content) {
      return extractImagesFromHtml(content, articleUrl);
    }
    return [];
  }, [content, blocks, articleUrl]);

  const openPreview = useCallback(
    (src: string) => {
      const proxiedSrc = getProxiedImageUrl(src, articleUrl);
      const index = images.indexOf(proxiedSrc);
      if (index !== -1) {
        openImagePreview(images, index);
      } else {
        // Fallback: just open the single image
        openImagePreview([proxiedSrc], 0);
      }
    },
    [articleUrl, images, openImagePreview],
  );

  const contextValue = useMemo(
    () => ({
      images,
      openPreview,
    }),
    [images, openPreview],
  );

  return (
    <ImagePreviewContext.Provider value={contextValue}>
      <ArticleLinkContext.Provider value={articleUrl}>
        <div className={className}>
          {"blocks" in props && props.blocks ? (
            props.blocks.map((block) =>
              block.originalHtml ? (
                <div
                  key={block.key}
                  className="bilingual-pair"
                  data-bilingual-pair=""
                >
                  <div
                    className="bilingual-source"
                    data-bilingual-role="source"
                  >
                    <ArticleContentBlockRenderer
                      content={block.originalHtml}
                      articleUrl={articleUrl}
                      fitImages={fitImages}
                    />
                  </div>
                  <div
                    className="bilingual-target"
                    data-bilingual-role="target"
                  >
                    <ArticleContentBlockRenderer
                      content={block.html}
                      articleUrl={articleUrl}
                      fitImages={fitImages}
                    />
                  </div>
                </div>
              ) : (
                <ArticleContentBlockRenderer
                  key={block.key}
                  content={block.html}
                  articleUrl={articleUrl}
                  fitImages={fitImages}
                />
              ),
            )
          ) : "content" in props ? (
            <ArticleContentBlockRenderer
              content={props.content}
              articleUrl={articleUrl}
              fitImages={fitImages}
            />
          ) : null}
        </div>
      </ArticleLinkContext.Provider>
    </ImagePreviewContext.Provider>
  );
}
