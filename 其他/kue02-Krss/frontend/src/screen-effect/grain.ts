/**
 * 纸纹噪点：复刻 Papiro `RGBAImage.Noise.grain`。
 *
 * 256×256，xorshift64（种子 `0x9E3779B97F4A7C15`）：
 *   state ^= state << 13；state ^= state >> 7；state ^= state << 17（64 位无符号）。
 * 每像素：alpha = `(state >> 24) & 0xff`，白色 = `((state >> 40) & 1) === 1`，
 * 像素为 `rgba(255,255,255,alpha/255)` 或 `rgba(0,0,0,alpha/255)`。
 *
 * 纯 PRNG / 像素表不碰 canvas，便于单测；canvas dataURL 在没有 document / 2d 上下文
 * 的环境（SSR、jsdom 无 canvas）安全返回 null，不让测试或首屏崩。
 */

const GRAIN_SIZE = 256;
const GRAIN_SEED = 0x9e3779b97f4a7c15n;
const MASK64 = 0xffff_ffff_ffff_ffffn;

/** 一个噪点像素：白 / 黑 + 0..255 的不透明度。 */
export interface GrainPixel {
  white: boolean;
  alpha: number;
}

/** xorshift64 状态（每次生成噪点都从固定种子重启，保证确定性）。 */
function makeGenerator(): () => bigint {
  let state = GRAIN_SEED;
  return () => {
    state = (state ^ (state << 13n)) & MASK64;
    state = (state ^ (state >> 7n)) & MASK64;
    state = (state ^ (state << 17n)) & MASK64;
    return state;
  };
}

/** 生成全部 256×256 噪点像素（行优先，顺序固定）。 */
export function grainPixels(): GrainPixel[] {
  const next = makeGenerator();
  const total = GRAIN_SIZE * GRAIN_SIZE;
  const pixels: GrainPixel[] = new Array(total);
  for (let i = 0; i < total; i += 1) {
    const state = next();
    const alpha = Number((state >> 24n) & 0xffn);
    const white = ((state >> 40n) & 1n) === 1n;
    pixels[i] = { white, alpha };
  }
  return pixels;
}

let cachedDataURL: string | null | undefined;

/**
 * 噪点纹理 dataURL（`url(<dataURL>)` 直接给 CSS `backgroundImage`）。
 * 结果缓存；无 canvas 能力时返回 null（调用方据此跳过纸纹层）。
 */
export function getGrainDataURL(): string | null {
  if (cachedDataURL !== undefined) return cachedDataURL;
  if (typeof document === "undefined") {
    cachedDataURL = null;
    return null;
  }
  try {
    const canvas = document.createElement("canvas");
    canvas.width = GRAIN_SIZE;
    canvas.height = GRAIN_SIZE;
    const ctx = canvas.getContext("2d");
    if (!ctx) {
      cachedDataURL = null;
      return null;
    }
    const image = ctx.createImageData(GRAIN_SIZE, GRAIN_SIZE);
    const pixels = grainPixels();
    for (let i = 0; i < pixels.length; i += 1) {
      const pixel = pixels[i];
      if (!pixel) continue;
      const offset = i * 4;
      const channel = pixel.white ? 255 : 0;
      image.data[offset] = channel;
      image.data[offset + 1] = channel;
      image.data[offset + 2] = channel;
      image.data[offset + 3] = pixel.alpha;
    }
    ctx.putImageData(image, 0, 0);
    cachedDataURL = canvas.toDataURL("image/png");
  } catch {
    cachedDataURL = null;
  }
  return cachedDataURL;
}
