import { describe, it, expect } from "vitest";
import {
  extractImagesFromHtml,
  getEntryImageSourceVariants,
  getEntryImageSources,
  getEntryImages,
} from "./extract-images";

describe("extract-images", () => {
  describe("extractImagesFromHtml", () => {
    it("should extract image URLs from img tags", () => {
      const html =
        '<img src="https://example.com/image1.jpg"><img src="https://example.com/image2.jpg">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(2);
      expect(result).toContain("https://example.com/image1.jpg");
      expect(result).toContain("https://example.com/image2.jpg");
    });

    it("should extract from data-src attribute", () => {
      const html = '<img data-src="https://example.com/lazy.jpg">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
      expect(result[0]).toBe("https://example.com/lazy.jpg");
    });

    it("should extract from data-lazy-src attribute", () => {
      const html = '<img data-lazy-src="https://example.com/lazy.jpg">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
      expect(result[0]).toBe("https://example.com/lazy.jpg");
    });

    it("should filter out data URIs", () => {
      const html =
        '<img src="data:image/png;base64,abc123"><img src="https://example.com/real.jpg">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
      expect(result[0]).toBe("https://example.com/real.jpg");
    });

    it("should return unique URLs", () => {
      const html =
        '<img src="https://example.com/same.jpg"><img src="https://example.com/same.jpg">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
    });

    it("should return empty array for empty input", () => {
      expect(extractImagesFromHtml("")).toEqual([]);
    });

    it("should return empty array for HTML without images", () => {
      expect(extractImagesFromHtml("<p>No images here</p>")).toEqual([]);
    });

    it("should filter out unsafe URLs", () => {
      const html =
        '<img src="javascript:alert(1)"><img src="https://example.com/safe.jpg">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
      expect(result[0]).toBe("https://example.com/safe.jpg");
    });

    it("should handle nested img tags in complex HTML", () => {
      const html = `
        <article>
          <figure>
            <img src="https://example.com/figure.jpg" alt="Figure">
            <figcaption>Caption</figcaption>
          </figure>
          <p>Some text <img src="https://example.com/inline.jpg"> more text</p>
        </article>
      `;
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(2);
      expect(result).toContain("https://example.com/figure.jpg");
      expect(result).toContain("https://example.com/inline.jpg");
    });

    it("should prefer src over data-src when both exist", () => {
      const html =
        '<img src="https://example.com/real.jpg" data-src="https://example.com/lazy.jpg">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
      expect(result[0]).toBe("https://example.com/real.jpg");
    });

    it("should handle images with query parameters", () => {
      const html =
        '<img src="https://example.com/image.jpg?width=800&quality=90">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
      expect(result[0]).toBe(
        "https://example.com/image.jpg?width=800&quality=90",
      );
    });

    it("should handle images with special characters in URL", () => {
      const html =
        '<img src="https://example.com/path/to/image%20with%20spaces.jpg">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
    });

    it("should handle malformed HTML gracefully", () => {
      const html = '<img src="https://example.com/img.jpg"><p>unclosed tag';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
    });

    it("should ignore images without any src attribute", () => {
      const html =
        '<img alt="no source"><img src="https://example.com/valid.jpg">';
      const result = extractImagesFromHtml(html);
      expect(result).toHaveLength(1);
      expect(result[0]).toBe("https://example.com/valid.jpg");
    });
  });

  describe("getEntryImageSources", () => {
    it("缩略图排第一，正文图按出现顺序去重（不套代理）", () => {
      const html =
        '<img src="https://example.com/a.jpg"><img src="https://example.com/b.jpg"><img src="https://example.com/a.jpg">';
      expect(
        getEntryImageSources("https://example.com/thumb.jpg", html),
      ).toEqual([
        "https://example.com/thumb.jpg",
        "https://example.com/a.jpg",
        "https://example.com/b.jpg",
      ]);
    });

    it("与 getEntryImages 的顺序一一对应（展开成多格时下标对得上灯箱）", () => {
      const html = '<img src="https://example.com/b.jpg">';
      const sources = getEntryImageSources(
        "https://example.com/thumb.jpg",
        html,
      );
      const proxied = getEntryImages(
        "https://example.com/thumb.jpg",
        html,
        "https://example.com/post",
      );
      expect(proxied).toHaveLength(sources.length);
      expect(proxied[0]).toContain("/api/proxy/image/");
    });

    it("没有缩略图只返回正文图；没有图返回空数组", () => {
      expect(
        getEntryImageSources(undefined, '<img src="https://example.com/a.jpg">'),
      ).toEqual(["https://example.com/a.jpg"]);
      expect(getEntryImageSources(undefined, "<p>No images</p>")).toEqual([]);
    });

    it("协议相对 / 绝对地址的同一张图只算一张（与基线代理后去重一致）", () => {
      expect(
        getEntryImageSources(
          "//example.com/a.jpg",
          '<img src="https://example.com/a.jpg">',
          "https://example.com/post",
        ),
      ).toEqual(["//example.com/a.jpg"]);
    });

    it("相对路径与绝对地址指向同一张图时只算一张", () => {
      expect(
        getEntryImageSources(
          "/images/photo.jpg",
          '<img src="https://example.com/images/photo.jpg">',
          "https://example.com/post",
        ),
      ).toEqual(["/images/photo.jpg"]);
    });

    it("同一张图的缩放变体只算一张，并保留最先出现的地址（缩略图优先，行为不变）", () => {
      // 路径尺寸后缀：缩略图 -300x200 与正文原图视为同一张，保留排在前面的缩略图
      expect(
        getEntryImageSources(
          "https://example.com/photo-300x200.jpg",
          '<img src="https://example.com/photo.jpg">',
          "https://example.com/post",
        ),
      ).toEqual(["https://example.com/photo-300x200.jpg"]);
      // 缩放 query：?width= / ?name=small|large|orig 都算同一张
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?width=300&quality=80",
          '<img src="https://example.com/photo.jpg">',
          "https://example.com/post",
        ),
      ).toEqual(["https://example.com/photo.jpg?width=300&quality=80"]);
      expect(
        getEntryImageSources(
          "https://pbs.twimg.com/media/abc.jpg?name=small",
          '<img src="https://pbs.twimg.com/media/abc.jpg?name=orig">',
          "https://x.com/u/status/1",
        ),
      ).toEqual(["https://pbs.twimg.com/media/abc.jpg?name=small"]);
    });

    it("不同图片（带不同业务 query / 不同文件名）不会被误合并", () => {
      expect(
        getEntryImageSources(
          "https://example.com/view?id=1",
          '<img src="https://example.com/view?id=2">',
          "https://example.com/post",
        ),
      ).toEqual(["https://example.com/view?id=1", "https://example.com/view?id=2"]);
    });

    it("preferOriginal：同图有原图变体时灯箱/画廊取原图，张数与顺序不变", () => {
      // 路径尺寸后缀：缩略图 -300x200 + 正文原图 → 原图
      expect(
        getEntryImageSources(
          "https://example.com/photo-300x200.jpg",
          '<img src="https://example.com/photo.jpg">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg"]);
      // 缩放 query：width 参数去掉换原图
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?width=300&quality=80",
          '<img src="https://example.com/photo.jpg">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg"]);
      // Twitter 图床：?name=small 与 ?name=orig 视为同图，原图标记 vs 缩放变体
      expect(
        getEntryImageSources(
          "https://pbs.twimg.com/media/abc.jpg?format=jpg&name=small",
          '<img src="https://pbs.twimg.com/media/abc.jpg?format=jpg&name=orig">',
          "https://x.com/u/status/1",
          { preferOriginal: true },
        ),
      ).toEqual(["https://pbs.twimg.com/media/abc.jpg?format=jpg&name=orig"]);
    });

    it("preferOriginal：同组全是缩放变体时选质量更高的一档", () => {
      // WordPress 路径尺寸：-300x200（缩略图） vs -1024x683（正文另一档缩放）
      expect(
        getEntryImageSources(
          "https://example.com/photo-300x200.jpg",
          '<img src="https://example.com/photo-1024x683.jpg">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo-1024x683.jpg"]);
      // ?name=small vs ?name=large
      expect(
        getEntryImageSources(
          "https://pbs.twimg.com/media/abc.jpg?format=jpg&name=small",
          '<img src="https://pbs.twimg.com/media/abc.jpg?format=jpg&name=large">',
          "https://x.com/u/status/1",
          { preferOriginal: true },
        ),
      ).toEqual(["https://pbs.twimg.com/media/abc.jpg?format=jpg&name=large"]);
      // width=300 vs width=1200
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?width=300",
          '<img src="https://example.com/photo.jpg?width=1200">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?width=1200"]);
      // 显式 name=orig 优先级高于未缩放地址
      expect(
        getEntryImageSources(
          "https://pbs.twimg.com/media/abc.jpg?name=orig",
          '<img src="https://pbs.twimg.com/media/abc.jpg">',
          "https://x.com/u/status/1",
          { preferOriginal: true },
        ),
      ).toEqual(["https://pbs.twimg.com/media/abc.jpg?name=orig"]);
      // thumbnailFirst 仍保留最先出现的缩略图
      const variants = getEntryImageSourceVariants(
        "https://example.com/photo-300x200.jpg",
        '<img src="https://example.com/photo-1024x683.jpg">',
        "https://example.com/post",
      );
      expect(variants.thumbnailFirst).toEqual([
        "https://example.com/photo-300x200.jpg",
      ]);
      expect(variants.preferOriginal).toEqual([
        "https://example.com/photo-1024x683.jpg",
      ]);
    });

    it("preferOriginal：resize / fit / crop 宽高对与 size=WxH 也按较长边比质量", () => {
      // WordPress / Jetpack Photon：?resize=300,200（缩略图） vs ?resize=1024,683（正文另一档缩放）
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?resize=300%2C200",
          '<img src="https://example.com/photo.jpg?resize=1024%2C683">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?resize=1024%2C683"]);
      // fit / crop 同理
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?fit=300%2C200",
          '<img src="https://example.com/photo.jpg?fit=1024%2C683">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?fit=1024%2C683"]);
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?crop=300%2C200",
          '<img src="https://example.com/photo.jpg?crop=1024%2C683">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?crop=1024%2C683"]);
      // size=WxH 取较长边：800x1200 的长边 1200 > 900x600 的长边 900
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?size=900x600",
          '<img src="https://example.com/photo.jpg?size=800x1200">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?size=800x1200"]);
      // 非尺寸取值（fit=cover / crop=entropy）不参与质量分：同分仍保留第一张
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?fit=cover",
          '<img src="https://example.com/photo.jpg?crop=entropy">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?fit=cover"]);
      // 比例 / 百分比不是像素：crop=16:9 不参与质量分，同分仍保留第一张
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?crop=16:9",
          '<img src="https://example.com/photo.jpg?fit=cover">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?crop=16:9"]);
      // size=50% 不当像素读（不会因为「50」压过同组里没标尺寸的变体）
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?size=50%25",
          '<img src="https://example.com/photo.jpg?size=800">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?size=800"]);
      // Photon 四段写法 crop=宽,高,x,y：第一对才是尺寸
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?crop=100,50,300,200",
          '<img src="https://example.com/photo.jpg?crop=300,200">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?crop=300,200"]);
      // 纯数字与带 px 的单值照读
      expect(
        getEntryImageSources(
          "https://example.com/photo.jpg?resize=300",
          '<img src="https://example.com/photo.jpg?resize=1024px">',
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo.jpg?resize=1024px"]);
    });
    it("preferOriginal：没有原图变体时保留第一张；与原图混合时只替换同图位置", () => {
      expect(
        getEntryImageSources(
          "https://example.com/photo-300x200.jpg",
          undefined,
          "https://example.com/post",
          { preferOriginal: true },
        ),
      ).toEqual(["https://example.com/photo-300x200.jpg"]);
      const variants = getEntryImageSourceVariants(
        "https://example.com/photo-300x200.jpg",
        '<img src="https://example.com/other.jpg"><img src="https://example.com/photo.jpg">',
        "https://example.com/post",
      );
      expect(variants.thumbnailFirst).toEqual([
        "https://example.com/photo-300x200.jpg",
        "https://example.com/other.jpg",
      ]);
      expect(variants.preferOriginal).toEqual([
        "https://example.com/photo.jpg",
        "https://example.com/other.jpg",
      ]);
    });
  });

  describe("getEntryImages", () => {
    it("should return thumbnail first when provided", () => {
      const result = getEntryImages(
        "https://example.com/thumb.jpg",
        undefined,
        undefined,
      );
      expect(result).toHaveLength(1);
      expect(result[0]).toContain("/api/proxy/image/");
    });

    it("should extract images from content", () => {
      const html = '<img src="https://example.com/content.jpg">';
      const result = getEntryImages(
        undefined,
        html,
        "https://example.com/article",
      );
      expect(result).toHaveLength(1);
    });

    it("should combine thumbnail and content images", () => {
      const html = '<img src="https://example.com/content.jpg">';
      const result = getEntryImages(
        "https://example.com/thumb.jpg",
        html,
        "https://example.com/article",
      );
      expect(result.length).toBeGreaterThanOrEqual(1);
    });

    it("should avoid duplicate images", () => {
      const html = '<img src="https://example.com/thumb.jpg">';
      const result = getEntryImages(
        "https://example.com/thumb.jpg",
        html,
        "https://example.com/article",
      );
      expect(result).toHaveLength(1);
    });

    it("代理后等价的协议相对 / 绝对地址只留一条", () => {
      const result = getEntryImages(
        "//example.com/thumb.jpg",
        '<img src="https://example.com/thumb.jpg">',
        "https://example.com/article",
      );
      expect(result).toHaveLength(1);
      expect(result[0]).toContain("/api/proxy/image/");
    });

    it("缩略图与正文同图的尺寸变体只留一条（单图条目不被误判多图）", () => {
      const result = getEntryImages(
        "https://example.com/photo-300x200.jpg",
        '<img src="https://example.com/photo.jpg">',
        "https://example.com/article",
      );
      expect(result).toHaveLength(1);
    });

    it("同图变体合并后仍保留 thumbnailUrl 在第 0 位（文章行/悬停列表行为不变）", () => {
      const result = getEntryImageSources(
        "https://example.com/photo-300x200.jpg",
        '<img src="https://example.com/photo.jpg">',
        "https://example.com/article",
      );
      expect(result[0]).toBe("https://example.com/photo-300x200.jpg");
    });

    it("should return empty array when no images", () => {
      const result = getEntryImages(undefined, "<p>No images</p>", undefined);
      expect(result).toEqual([]);
    });
  });
});
