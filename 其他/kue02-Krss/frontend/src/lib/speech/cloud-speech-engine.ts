/**
 * 云端朗读引擎（PART 3 · 云端 TTS）。
 *
 * 复用后端既有接口 `POST /api/tts`：请求 `{ text, voice?, model?, speed?, format? }`，
 * 返回音频字节（兼容服务为 audio/mpeg 等，OpenAI Realtime 路径为 audio/wav）；浏览器按嗅探播放。
 * 与浏览器 Web Speech 引擎实现同一 `SpeechEngine` 接口，
 * 上层 Hook 无需关心具体是本地合成还是云端合成。
 */
import { apiUrl } from "@/lib/server-url";
import { LS_KEYS, readLocalValue } from "@/lib/settings-storage";
import type {
  SpeechEngine,
  SpeechHandlers,
} from "./browser-speech-engine";

export interface CloudSpeechConfig {
  /** 指定 TTS 服务商 id（空 = 跟随当前使用中的 AI 服务商）。 */
  provider?: string;
  voice?: string;
  model?: string;
  speed?: number;
  format?: "mp3" | "opus" | "aac" | "flac";
}

/**
 * 把朗读文本与配置拼成 `/api/tts` 的请求体：
 * - `format` 缺省为 `"mp3"`；
 * - `voice` / `model` / `speed` 只在**有值**时带上（空串等同于没设，交给后端「跟随 AI」）。
 */
export function buildTtsRequestBody(
  text: string,
  cfg: CloudSpeechConfig,
): Record<string, unknown> {
  const body: Record<string, unknown> = {
    text,
    format: cfg.format ?? "mp3",
  };
  if (cfg.provider !== undefined && cfg.provider !== "") {
    body.provider = cfg.provider;
  }
  if (cfg.voice !== undefined && cfg.voice !== "") {
    body.voice = cfg.voice;
  }
  if (cfg.model !== undefined && cfg.model !== "") {
    body.model = cfg.model;
  }
  if (cfg.speed !== undefined) {
    body.speed = cfg.speed;
  }
  return body;
}

/**
 * 创建云端朗读引擎。所有与浏览器相关的对象（`fetch` / `Audio` / `URL`）都做了
 * SSR 守卫与可注入（`deps`）以便单测。
 */
export function createCloudSpeechEngine(
  cfg: CloudSpeechConfig,
  deps?: {
    fetchImpl?: typeof fetch;
    createAudio?: () => HTMLAudioElement;
  },
): SpeechEngine {
  let controller: AbortController | null = null;
  let audio: HTMLAudioElement | null = null;
  let objectUrl: string | null = null;
  let lastHandlers: SpeechHandlers | null = null;
  // 请求尚未返回时用户已按「暂停」的意图：音频就绪后不要自动播放。
  let pauseRequested = false;

  const revokeObjectUrl = (): void => {
    if (
      objectUrl !== null &&
      typeof URL !== "undefined" &&
      typeof URL.revokeObjectURL === "function"
    ) {
      URL.revokeObjectURL(objectUrl);
    }
    objectUrl = null;
  };

  const clearAudio = (): void => {
    if (audio) {
      audio.onplay = null;
      audio.onended = null;
      audio.ontimeupdate = null;
      audio.onerror = null;
    }
    audio = null;
  };

  return {
    speak(text, options, handlers) {
      // 中止上一句并清理播放器，避免叠放：先暂停正在播放的 <audio>，
      // 再摘事件/置空（clearAudio 只摘事件不停止播放）。
      controller?.abort();
      audio?.pause();
      clearAudio();
      revokeObjectUrl();
      pauseRequested = false;
      lastHandlers = handlers;

      if (typeof window === "undefined" || typeof URL === "undefined") {
        handlers.onError("cloud speech unavailable");
        return;
      }

      const rate = options.rate;
      const fetchImpl: typeof fetch = deps?.fetchImpl ?? fetch;
      const ctrl = new AbortController();
      controller = ctrl;

      // 与全仓其它请求一致：走 apiUrl() 拼 API_BASE_URL（App 打包时非空），
      // 并带上 Bearer token；否则 App 内会打到自身 origin 且缺鉴权而 401。
      const token = readLocalValue(LS_KEYS.authToken);
      const headers: Record<string, string> = {
        "Content-Type": "application/json",
      };
      if (token) {
        headers.Authorization = `Bearer ${token}`;
      }

      fetchImpl(apiUrl("/api/tts"), {
        method: "POST",
        headers,
        body: JSON.stringify(
          buildTtsRequestBody(text, { ...cfg, speed: cfg.speed ?? rate }),
        ),
        signal: ctrl.signal,
      })
        .then((res) => {
          if (!res.ok) {
            handlers.onError(`tts request failed: ${res.status}`);
            return;
          }
          return res.blob().then((blob) => {
            if (ctrl.signal.aborted) return;
            objectUrl = URL.createObjectURL(blob);
            const el = deps?.createAudio?.() ?? new Audio();
            audio = el;
            el.src = objectUrl;
            el.playbackRate = rate;
            el.onplay = () => handlers.onStart();
            el.onended = () => {
              clearAudio();
              revokeObjectUrl();
              handlers.onEnd();
            };
            el.ontimeupdate = () => {
              const duration = el.duration;
              const ratio =
                typeof duration === "number" &&
                duration > 0 &&
                Number.isFinite(duration)
                  ? el.currentTime / duration
                  : 0;
              handlers.onBoundary(ratio * text.length, 0);
            };
            el.onerror = () => {
              clearAudio();
              revokeObjectUrl();
              handlers.onError("audio playback error");
            };
            if (pauseRequested) {
              // 用户在请求返回前已按暂停：保留已加载音频，等 resume() 再播。
              return;
            }
            el.play().catch(() => {
              clearAudio();
              revokeObjectUrl();
              handlers.onError("audio play failed");
            });
          });
        })
        .catch((err: unknown) => {
          if (ctrl.signal.aborted) return;
          handlers.onError(
            err instanceof Error ? err.message : "tts request failed",
          );
        });
    },
    pause() {
      pauseRequested = true;
      audio?.pause();
    },
    resume() {
      pauseRequested = false;
      audio?.play().catch(() => lastHandlers?.onError("audio play failed"));
    },
    stop() {
      controller?.abort();
      controller = null;
      pauseRequested = false;
      audio?.pause();
      clearAudio();
      revokeObjectUrl();
    },
  };
}
