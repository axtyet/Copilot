import { useMemo } from "react";
import * as qrcodeModule from "qrcode-generator";

/**
 * 把字符串按 UTF-8 编码成字节数组（qrcode-generator 默认把非 ASCII 截断到低字节，
 * 这里显式给 UTF-8，避免含非 ASCII 字符的域名 / 路径生成出扫不出来的码）。
 */
function utf8Bytes(text: string): number[] {
  const bytes: number[] = [];
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i);
    if (code < 0x80) {
      bytes.push(code);
    } else if (code < 0x800) {
      bytes.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
    } else if (code < 0xd800 || code >= 0xe000) {
      bytes.push(
        0xe0 | (code >> 12),
        0x80 | ((code >> 6) & 0x3f),
        0x80 | (code & 0x3f),
      );
    } else {
      // 代理对（emoji 等）：解成码点再按 4 字节编码。
      const next = text.charCodeAt(i + 1);
      if (Number.isNaN(next)) break;
      const pair = 0x10000 + ((code & 0x3ff) << 10) + (next & 0x3ff);
      i += 1;
      bytes.push(
        0xf0 | (pair >> 18),
        0x80 | ((pair >> 12) & 0x3f),
        0x80 | ((pair >> 6) & 0x3f),
        0x80 | (pair & 0x3f),
      );
    }
  }
  return bytes;
}

type QrErrorLevel = "L" | "M" | "Q" | "H";

interface QrCodeInstance {
  addData(data: string, mode?: string): void;
  make(): void;
  stringToBytes: (text: string) => number[];
  createSvgTag(opts?: { cellSize?: number; margin?: number; scalable?: boolean }): string;
}

type QrFactory = (typeNumber: number, level: QrErrorLevel) => QrCodeInstance;

/**
 * qrcode-generator 以 `export =` 导出工厂；ESM 构建下工厂挂在默认绑定上，
 * 这里兼容两种解析形态，取出可调用工厂。
 */
function resolveFactory(): QrFactory {
  const ns = qrcodeModule as unknown as { default?: QrFactory };
  return ns.default ?? (qrcodeModule as unknown as QrFactory);
}

export interface QrCodeSvgProps {
  /** 只编码 http(s) URL；调用方负责过滤。 */
  url: string;
  cellSize?: number;
  margin?: number;
}

/**
 * 轻量二维码（qrcode-generator，MIT）：纯前端生成 SVG，不引大图库。
 * 生成内容只含本地算出的模块矩阵，无外部图片 / 链接注入面。
 */
export function QrCodeSvg({ url, cellSize = 4, margin = 2 }: QrCodeSvgProps) {
  const svg = useMemo(() => {
    const qr = resolveFactory()(0, "M");
    qr.stringToBytes = utf8Bytes;
    qr.addData(url, "Byte");
    qr.make();
    // scalable: true 时工厂只给 viewBox、不给 width/height，Chromium 会把无尺寸 SVG
    // 折叠成 16px；这里补一条内联样式，让它按容器宽度自适应、高度按 viewBox 等比。
    return qr
      .createSvgTag({ cellSize, margin, scalable: true })
      .replace(
        "<svg ",
        '<svg style="width:100%;height:auto;display:block" ',
      );
  }, [url, cellSize, margin]);

  return (
    <div
      data-testid="qr-code-svg"
      aria-label="QR Code"
      // 二维码标准要求浅色底：深浅主题下都用白底浅色 tile，保证扫码器可识别。
      className="inline-block w-40 rounded-lg bg-white p-2"
      dangerouslySetInnerHTML={{ __html: svg }}
    />
  );
}
