import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

// In development the UI talks to a running `linker daemon run` through this
// proxy (LINKER_API = host:port, LINKER_TOKEN = token from daemon.json).
// In the app, the same /v1 paths are served in-process by the Wails shell.
const api = process.env.LINKER_API ?? "127.0.0.1:9097";
const token = process.env.LINKER_TOKEN ?? "";

export default defineConfig({
  plugins: [react()],
  base: "./",
  build: { outDir: "../internal/webui/dist", emptyOutDir: true },
  server: {
    port: 5173,
    proxy: {
      "/v1": {
        target: `http://${api}`,
        changeOrigin: true,
        headers: { Authorization: `Bearer ${token}` },
      },
    },
  },
});
