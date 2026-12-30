import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import { VitePWA } from "vite-plugin-pwa";
import path from "path";
import { readFileSync } from "node:fs";
import { THEME_COLORS } from "./src/styles/theme-colors";

// 后端地址：并行开工时（另一条线占着 :8090）用 KRSS_DEV_BACKEND 指向自己的后端，例如
//   KRSS_DEV_BACKEND=http://localhost:8082 bun run dev
const backendOrigin = process.env.KRSS_DEV_BACKEND ?? "http://localhost:8090";

// 版本号只从 package.json 读一处，注入到前端（关于页显示）
const pkg = JSON.parse(
  readFileSync(path.resolve(__dirname, "package.json"), "utf-8"),
) as { version: string };
const appVersion = pkg.version;

// https://vite.dev/config/
export default defineConfig({
  define: {
    __APP_VERSION__: JSON.stringify(appVersion),
  },
  optimizeDeps: {
    // DASH 播放器只被 article-video 的 React.lazy 动态引入，Vite 的依赖扫描到运行时才发现，
    // 首次打开视频会触发一次「Outdated Optimize Dep」并让动态 import 失败。提前预构建避免。
    include: ["@videojs/react/media/dash-video"],
  },
  plugins: [
    react(),
    tailwindcss(),
    VitePWA({
      registerType: "prompt",
      injectRegister: false,
      includeAssets: [
        "logo.svg",
        "logo-compact.svg",
        "favicon.ico",
        "apple-touch-icon-180x180.png",
      ],
      manifest: {
        name: "Krss - RSS Reader",
        short_name: "Krss",
        description: "A modern RSS reader",
        // 与运行时 theme-color 同一来源（实测 --background）。manifest 只能写死一个值，
        // 取默认亮色底；暗色由页面运行时的 meta theme-color 覆盖。
        theme_color: THEME_COLORS.light,
        background_color: THEME_COLORS.light,
        display: "standalone",
        start_url: "/",
        scope: "/",
        icons: [
          {
            src: "pwa-64x64.png",
            sizes: "64x64",
            type: "image/png",
          },
          {
            src: "pwa-192x192.png",
            sizes: "192x192",
            type: "image/png",
          },
          {
            src: "pwa-512x512.png",
            sizes: "512x512",
            type: "image/png",
          },
          {
            src: "maskable-icon-512x512.png",
            sizes: "512x512",
            type: "image/png",
            purpose: "maskable",
          },
        ],
      },
      workbox: {
        // 注意：入口 `index.html` 不进 precache。旧配置把它打进 precache（CacheFirst），
        // 旧 SW 会用缓存的 index.html + 旧 hashed js 长期挡住新版本；入口 HTML 改由下面的
        // 导航 NetworkFirst 规则处理（在线先取网络、离线回退缓存壳）。
        globPatterns: [
          "manifest.webmanifest",
          "assets/*.js",
          "assets/*.css",
          "*.png",
          "*.svg",
        ],
        // 主入口 chunk 合并 Miniflux/插件等宿主能力后已超过 workbox 默认 2 MiB 上限
        // （构建会在 closeBundle 阶段直接失败）；提高到 3 MiB 让构建与离线 precache
        // 保持可用。后续若继续增长应做 chunk 拆分，而不是无限抬高该阈值。
        maximumFileSizeToCacheInBytes: 3 * 1024 * 1024,
        // 不再设 navigateFallback：它会把 index.html 强制拉回 precache；离线 SPA 壳由
        // 导航 NetworkFirst 缓存兜底（在线访问过的壳会进 krss-html-shell）。
        // 显式置空覆盖 vite-plugin-pwa 的默认值 `index.html`（不写会被默认值回填）。
        navigateFallback: null,
        cleanupOutdatedCaches: true,
        // Workaround for Chrome 143+ ServiceWorkerAutoPreload regression (chromium #466790291)
        // Opt out of auto-preload by routing all requests through fetch-event
        importScripts: ["sw-preload-fix.js"],
        runtimeCaching: [
          {
            // 文档导航（HTML 入口）NetworkFirst：在线刷新 / 重开先取最新 index.html，
            // 离线才回退缓存壳；规则排在最前，优先于静态资源与图片缓存。
            urlPattern: ({ request, url, sameOrigin }) =>
              sameOrigin &&
              request.mode === "navigate" &&
              !/^\/(api|account\/unhuman|zhihu-verify-proxy)(\/|$)/.test(url.pathname),
            handler: "NetworkFirst",
            options: {
              cacheName: "krss-html-shell",
              networkTimeoutSeconds: 3,
              expiration: {
                maxEntries: 10,
                maxAgeSeconds: 60 * 60 * 24 * 7,
              },
              cacheableResponse: {
                statuses: [200],
              },
            },
          },
          {
            // 离线阅读（issue #25）：只读列表 / 元数据 / 详情接口 NetworkFirst 兜底。
            // 白名单之外的接口（设置、认证、MCP、插件、凭证、备份、导出、AI、写入等）
            // 一律不缓存 —— 带凭据 / 会变状态的响应不落离线缓存。
            // 容量由前端缓存管理器按配额清理，这里不设 Workbox expiration。
            urlPattern: ({ request, url, sameOrigin }) => {
              if (!sameOrigin || request.method !== "GET") return false;
              const p = url.pathname;
              if (
                p === "/api/entries" ||
                p === "/api/entries/count" ||
                p === "/api/entries/search" ||
                p === "/api/feeds" ||
                p === "/api/folders" ||
                p === "/api/filters" ||
                p === "/api/unread-counts" ||
                p === "/api/filters/view-counts"
              ) {
                return true;
              }
              // 单条详情：/api/entries/<数字 id>
              return /^\/api\/entries\/\d+$/.test(p);
            },
            handler: "NetworkFirst",
            options: {
              cacheName: "krss-offline-api-v1",
              networkTimeoutSeconds: 4,
              cacheableResponse: {
                statuses: [200],
              },
            },
          },
          {
            urlPattern: /^https:\/\/fonts\.googleapis\.com\/.*/i,
            handler: "CacheFirst",
            options: {
              cacheName: "google-fonts-cache",
              expiration: {
                maxEntries: 10,
                maxAgeSeconds: 60 * 60 * 24 * 365,
              },
              cacheableResponse: {
                statuses: [0, 200],
              },
            },
          },
          {
            urlPattern: /^https:\/\/fonts\.gstatic\.com\/.*/i,
            handler: "CacheFirst",
            options: {
              cacheName: "gstatic-fonts-cache",
              expiration: {
                maxEntries: 10,
                maxAgeSeconds: 60 * 60 * 24 * 365,
              },
              cacheableResponse: {
                statuses: [0, 200],
              },
            },
          },
          {
            urlPattern: /\/icons\/[^/]+$/,
            handler: "CacheFirst",
            options: {
              cacheName: "feed-icons-cache",
              expiration: {
                maxEntries: 500,
                maxAgeSeconds: 60 * 60 * 24 * 30,
              },
              cacheableResponse: {
                statuses: [0, 200],
              },
            },
          },
          {
            urlPattern: /\/fonts\/[^/]+$/,
            handler: "CacheFirst",
            options: {
              cacheName: "reading-fonts-cache",
              expiration: {
                maxEntries: 100,
                maxAgeSeconds: 60 * 60 * 24 * 365,
              },
              cacheableResponse: {
                statuses: [0, 200],
              },
            },
          },
          {
            urlPattern: /\/api\/proxy\/image\/.+/,
            handler: "CacheFirst",
            options: {
              cacheName: "proxied-images-cache",
              expiration: {
                maxEntries: 1000,
                maxAgeSeconds: 60 * 60 * 24 * 7,
              },
              cacheableResponse: {
                statuses: [0, 200],
              },
            },
          },
        ],
      },
      devOptions: {
        enabled: false,
      },
    }),
  ],
  server: {
    // 局域网 dev 访问：0.0.0.0 监听 + 放行任意 Host（仅开发服务器，生产走构建产物不受影响）
    host: "0.0.0.0",
    allowedHosts: true,
    // sandbox iframe 的内嵌登录验证页是不透明源（Origin: null），页面内接口请求会先发 OPTIONS；
    // Vite 自带 CORS 中间件会抢答这个预检且不返回带凭证的 Allow-Origin，必须交给后端代理处理。
    cors: false,
    proxy: {
      "/api": backendOrigin,
      // 知乎安全验证同源内嵌代理：iframe 走 /account/unhuman，页面内接口走 /zhihu-verify-proxy
      "/account/unhuman": backendOrigin,
      "/zhihu-verify-proxy": backendOrigin,
      // MCP 出向端点在**后端**同源（生产就是同一个 origin）；dev 下不代理的话，
      // 界面里那份「客户端配置示例」给出的 http://localhost:5174/mcp 是个打不通的地址。
      "/mcp": backendOrigin,
      // 订阅图标由后端提供；不代理的话 dev 下会落到 SPA 兜底（返回 HTML），
      // <img> 加载失败就退回默认图标（表现为「明明有图标却不显示」）
      "/icons": backendOrigin,
      // 自托管字体由后端 /fonts 提供；不代理会落到 SPA 兜底（返回 HTML），@font-face 加载失败
      "/fonts": backendOrigin,
    },
  },
  // 生产构建的本地预览：`bun run build && vite preview`。
  // 不配 preview.proxy 的话 /api、/icons、/mcp 都不会转发，页面直接 404/SPA 兜底——
  // 端到端测速（A/B）必须同 origin 才量得准，所以这里照 server.proxy 补一份。
  // 只影响本地 `vite preview`，构建产物本身不受影响。
  preview: {
    port: 5188,
    proxy: {
      "/api": backendOrigin,
      "/account/unhuman": backendOrigin,
      "/zhihu-verify-proxy": backendOrigin,
      "/mcp": backendOrigin,
      "/icons": backendOrigin,
      // 自托管字体由后端 /fonts 提供；不代理会落到 SPA 兜底（返回 HTML），@font-face 加载失败
      "/fonts": backendOrigin,
    },
  },
  resolve: {
    alias: {
      "@": path.resolve(__dirname, "./src"),
    },
  },
  build: {
    rollupOptions: {
      output: {
        entryFileNames: "assets/app-[hash].js",
        manualChunks(id: string) {
          // @videojs（播放器重依赖）只被 article-video 的 React.lazy 动态引入，
          // 交给默认分块即落到那个异步 chunk；这里必须提前放行，否则下面
          // 的 "/react/" 规则会把 `@videojs/react` 误并进首屏 react-vendor。
          if (id.includes("@videojs/")) return;
          if (id.includes("node_modules")) {
            if (id.includes("/react/") || id.includes("/react-dom/"))
              return "react-vendor";
            if (
              id.includes("@tanstack/react-query") ||
              id.includes("@tanstack/react-virtual")
            )
              return "query-vendor";
            if (id.includes("@radix-ui/")) return "radix-vendor";
            if (id.includes("/motion/") || id.includes("/framer-motion/"))
              return "motion-vendor";
            if (id.includes("/i18next/") || id.includes("/react-i18next/"))
              return "i18n-vendor";
            if (
              id.includes("/clsx/") ||
              id.includes("/tailwind-merge/") ||
              id.includes("/zustand/") ||
              id.includes("/wouter/")
            )
              return "utils-vendor";
            if (
              id.includes("/unified/") ||
              id.includes("/rehype-parse/") ||
              id.includes("/rehype-sanitize/") ||
              id.includes("/rehype-stringify/") ||
              id.includes("/hast-util-to-jsx-runtime/")
            )
              return "html-parser-vendor";
            if (id.includes("@virtuoso.dev/masonry")) return "masonry-vendor";
            if (id.includes("/embla-carousel")) return "carousel-vendor";
          }
        },
      },
    },
  },
});
