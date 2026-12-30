/**
 * 把仓库根 assets/ 里文档站要用的品牌图复制进来，避免在站点里再存一份二进制。
 *
 * 目标是 src/assets/brand/（已在 .gitignore 里，由 `pnpm run sync` 生成），页面和配置从这里引用。
 * 首页用的两张界面图是从封面长图 hero.zh.png / hero.en.png 里按区域裁出来的（英文首页用英文封面），封面重拍后重新同步即得。
 */

import { copyFileSync, mkdirSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import sharp from 'sharp'

const root = (path) => fileURLToPath(new URL(path, import.meta.url))
const OUT = root('../src/assets/brand')
mkdirSync(OUT, { recursive: true })

const FILES = ['icon.webp', 'icon-full.webp', 'wordmark.png']
for (const name of FILES) copyFileSync(root(`../../assets/${name}`), `${OUT}/${name}`)

/**
 * 封面长图里两块界面的区域。用「比例」而不是固定像素——封面重拍后高度会变，
 * 固定像素会越界（sharp: extract_area: bad extract area）。比例按当前 2080×1200 的
 * 版面量出，再按实际尺寸还原成像素并夹在边界内。
 */
const CROPS = {
  zh: {
    'shot-design': { x0: 0.031, y0: 0.117, x1: 0.969, y1: 0.332 },
    'shot-run': { x0: 0.031, y0: 0.652, x1: 0.969, y1: 0.935 },
  },
  en: {
    'shot-design': { x0: 0.031, y0: 0.117, x1: 0.969, y1: 0.332 },
    'shot-run': { x0: 0.031, y0: 0.705, x1: 0.969, y1: 0.972 },
  },
}

const clampRegion = (region, width, height) => {
  const left = Math.min(Math.max(Math.round(region.x0 * width), 0), width - 1)
  const top = Math.min(Math.max(Math.round(region.y0 * height), 0), height - 1)
  const right = Math.min(Math.max(Math.round(region.x1 * width), left + 1), width)
  const bottom = Math.min(Math.max(Math.round(region.y1 * height), top + 1), height)
  return { left, top, width: right - left, height: bottom - top }
}

let count = 0
for (const [lang, regions] of Object.entries(CROPS)) {
  const source = root(`../../assets/hero.${lang}.png`)
  const { width, height } = await sharp(source).metadata()
  for (const [name, region] of Object.entries(regions)) {
    const file = lang === 'zh' ? `${name}.webp` : `${name}.${lang}.webp`
    await sharp(source)
      .extract(clampRegion(region, width, height))
      .webp({ quality: 90 })
      .toFile(`${OUT}/${file}`)
    count += 1
  }
}
console.log(`sync-assets: ${FILES.length} 个文件，${count} 张裁图`)
