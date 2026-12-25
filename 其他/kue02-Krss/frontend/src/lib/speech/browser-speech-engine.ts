/**
 * 朗读引擎（56 批 · 文本朗读）。
 *
 * 只包一层浏览器 Web Speech API（`window.speechSynthesis`），把「读一段」
 * 收敛成与具体实现无关的接口，方便后续替换成远程 TTS 而不动上层 Hook。
 */

export interface SpeechSpeakOptions {
  rate: number;
  voiceURI?: string;
}

export interface SpeechHandlers {
  onStart: () => void;
  /** 朗读到片段内的某字符位置（用于估算进度）。 */
  onBoundary: (charIndex: number, charLength: number) => void;
  onEnd: () => void;
  onError: (message: string) => void;
}

export interface SpeechEngine {
  speak(text: string, options: SpeechSpeakOptions, handlers: SpeechHandlers): void;
  pause(): void;
  resume(): void;
  stop(): void;
}

/** 当前可用的系统语音列表（部分浏览器需要等 `voiceschanged` 后才齐全）。 */
export function listVoices(): SpeechSynthesisVoice[] {
  if (typeof window === "undefined" || !("speechSynthesis" in window)) return [];
  return window.speechSynthesis.getVoices();
}

/** 浏览器是否支持 Web Speech 朗读。 */
export function isSpeechSupported(): boolean {
  return (
    typeof window !== "undefined" &&
    "speechSynthesis" in window &&
    typeof window.SpeechSynthesisUtterance !== "undefined"
  );
}

/** 页面/系统默认语言：移动端不设 `utterance.lang` 时部分浏览器会静默不发声。 */
function defaultLang(): string {
  const docLang =
    typeof document !== "undefined" ? document.documentElement.lang.trim() : "";
  if (docLang) return docLang;
  if (typeof navigator !== "undefined" && navigator.language) return navigator.language;
  return "zh-CN";
}

/** 优先用用户选的音色；找不到（常见于手机端没有桌面那套音色）就按界面语言挑一个。 */
function resolveVoice(
  synth: SpeechSynthesis,
  voiceURI: string | undefined,
): SpeechSynthesisVoice | undefined {
  const voices = synth.getVoices();
  if (voiceURI) {
    const picked = voices.find((v) => v.voiceURI === voiceURI);
    if (picked) return picked;
  }
  const lang = defaultLang().toLowerCase();
  const base = lang.split("-")[0] ?? lang;
  return (
    voices.find((v) => v.lang.toLowerCase() === lang) ??
    voices.find((v) => v.lang.toLowerCase().startsWith(base))
  );
}

export function createBrowserSpeechEngine(): SpeechEngine {
  const synth =
    typeof window !== "undefined" && "speechSynthesis" in window
      ? window.speechSynthesis
      : undefined;
  // 持有当前 utterance 引用：iOS Safari 里局部变量被回收会导致朗读中断/无声。
  let current: SpeechSynthesisUtterance | null = null;
  // 保留引用即可（防止 iOS 回收），显式读一次让静态检查知道它有用。
  void current;

  return {
    speak(text, options, handlers) {
      if (!synth) {
        handlers.onError("speechSynthesis unavailable");
        return;
      }
      const run = () => {
        // iOS 上先 resume 再 speak，避免上一次 pause/cancel 后一直处于暂停态。
        try {
          synth.resume();
        } catch {
          /* 部分浏览器没有 resume，忽略 */
        }
        const utterance = new SpeechSynthesisUtterance(text);
        utterance.rate = options.rate;
        utterance.lang = defaultLang();
        const voice = resolveVoice(synth, options.voiceURI);
        if (voice) {
          utterance.voice = voice;
          utterance.lang = voice.lang;
        }
        current = utterance;
        utterance.onstart = () => handlers.onStart();
        utterance.onboundary = (event) => {
          const charIndex = event.charIndex ?? 0;
          const charLength = (event as SpeechSynthesisEvent).charLength ?? 0;
          handlers.onBoundary(charIndex, charLength);
        };
        utterance.onend = () => {
          current = null;
          handlers.onEnd();
        };
        utterance.onerror = (event) => {
          // `canceled` / `interrupted` 是主动 stop 触发的，不算错误。
          const error = (event as SpeechSynthesisErrorEvent).error;
          if (error === "canceled" || error === "interrupted") return;
          current = null;
          handlers.onError(error ?? "speech error");
        };
        try {
          synth.speak(utterance);
        } catch (error) {
          handlers.onError(error instanceof Error ? error.message : "speak failed");
        }
      };

      // 只有真的在播/排队时才 cancel 并延后一句：iOS 同一 tick 里 cancel+speak 会丢声音，
      // 而空闲时立刻 speak 必须保留在用户点击的手势栈里（否则被自动播放策略拦下）。
      if (synth.speaking || synth.pending) {
        synth.cancel();
        current = null;
        window.setTimeout(run, 90);
      } else {
        run();
      }
    },
    pause() {
      synth?.pause();
    },
    resume() {
      synth?.resume();
    },
    stop() {
      current = null;
      synth?.cancel();
    },
  };
}
