/**
 * 文本朗读 Hook（56 批 · 文本朗读）。
 *
 * 管理「一串朗读片段」的播放状态：当前段、播放/暂停、进度、倍速、语音。
 * 逐段串行朗读：一段读完自动读下一段，全部读完回到 idle。
 *
 * 关键约束：所有回调里用 ref 读取最新值，避免闭包读到旧的 segments / rate。
 * 分段是懒构建的——调用方在点「朗读」时才用 `reloadSegments` 灌入片段，
 * 因此外层传入的 `segments` 仅作初始值（同步通过 reloadSegments 更新）。
 */
import { useCallback, useEffect, useMemo, useRef, useState } from "react";

import type { SpeechSegment } from "@/lib/speech/segment";
import {
  createBrowserSpeechEngine,
  isSpeechSupported,
  type SpeechEngine,
} from "@/lib/speech/browser-speech-engine";
import { createCloudSpeechEngine } from "@/lib/speech/cloud-speech-engine";

export type TtsStatus = "idle" | "playing" | "paused";

export interface UseTextToSpeechOptions {
  segments: SpeechSegment[];
  rate: number;
  voiceURI?: string;
  /** PART 3：朗读引擎，browser = 浏览器 Web Speech；cloud = 后端 /api/tts。 */
  engine?: "browser" | "cloud";
  /** 云端 TTS 指定服务商 id（空 = 跟随当前使用中的 AI 服务商）。 */
  cloudProvider?: string;
  /** 云端音色（空 = 用后端设置里的默认音色）。 */
  cloudVoice?: string;
  /** 云端模型（空 = 用后端设置里的默认模型）。 */
  cloudModel?: string;
  /** 引擎报错（如移动端自动播放策略/无可用音色）时回调，供上层提示。 */
  onError?: (message: string) => void;
}

export interface UseTextToSpeechResult {
  supported: boolean;
  status: TtsStatus;
  index: number;
  total: number;
  progress: number;
  rate: number;
  play: (fromIndex?: number) => void;
  pause: () => void;
  resume: () => void;
  stop: () => void;
  next: () => void;
  prev: () => void;
  setRate: (rate: number) => void;
  reloadSegments: (segs: SpeechSegment[]) => void;
}

export function useTextToSpeech({
  segments,
  rate,
  voiceURI,
  engine,
  cloudProvider,
  cloudVoice,
  cloudModel,
  onError,
}: UseTextToSpeechOptions): UseTextToSpeechResult {
  const supported = useMemo(
    () => (engine === "cloud" ? true : isSpeechSupported()),
    [engine],
  );

  const [status, setStatus] = useState<TtsStatus>("idle");
  const [index, setIndex] = useState(0);
  const [internalSegments, setInternalSegments] = useState<SpeechSegment[]>(segments);
  const [progress, setProgress] = useState(0);

  const statusRef = useRef<TtsStatus>("idle");
  const indexRef = useRef(0);
  const segmentsRef = useRef<SpeechSegment[]>(segments);
  const rateRef = useRef<number>(rate);
  const voiceRef = useRef<string | undefined>(voiceURI);
  const engineRef = useRef<SpeechEngine | null>(null);
  const engineKeyRef = useRef<string | null>(null);
  const desiredKindRef = useRef<"browser" | "cloud">(engine ?? "browser");
  const cloudProviderRef = useRef<string | undefined>(cloudProvider);
  const cloudVoiceRef = useRef<string | undefined>(cloudVoice);
  const cloudModelRef = useRef<string | undefined>(cloudModel);
  const onErrorRef = useRef<((message: string) => void) | undefined>(onError);
  const speakAtRef = useRef<(i: number) => void>(() => {});

  // 外部 rate/voice 变化时同步进 ref（朗读中改倍速走 setRate 立即生效）。
  rateRef.current = rate;
  voiceRef.current = voiceURI;
  // 引擎选择 / 云端配置变化时同步进 ref：下一次 speakAt 据 key 判定是否重建引擎。
  desiredKindRef.current = engine ?? "browser";
  cloudProviderRef.current = cloudProvider;
  cloudVoiceRef.current = cloudVoice;
  cloudModelRef.current = cloudModel;
  onErrorRef.current = onError;

  const applyStatus = useCallback((next: TtsStatus) => {
    statusRef.current = next;
    setStatus(next);
  }, []);

  const speakAt = useCallback(
    (targetIndex: number) => {
      const segs = segmentsRef.current;
      if (targetIndex < 0 || targetIndex >= segs.length) {
        applyStatus("idle");
        setProgress(0);
        return;
      }
      const seg = segs[targetIndex];
      if (!seg) {
        applyStatus("idle");
        return;
      }
      indexRef.current = targetIndex;
      setIndex(targetIndex);
      setProgress(0);

      const kind = desiredKindRef.current;
      const key = `${kind}:${cloudProviderRef.current ?? ""}:${cloudVoiceRef.current ?? ""}:${cloudModelRef.current ?? ""}`;
      if (!engineRef.current || engineKeyRef.current !== key) {
        engineRef.current?.stop();
        engineRef.current =
          kind === "cloud"
            ? createCloudSpeechEngine({
                provider: cloudProviderRef.current,
                voice: cloudVoiceRef.current,
                model: cloudModelRef.current,
              })
            : createBrowserSpeechEngine();
        engineKeyRef.current = key;
      }
      const engine = engineRef.current;
      applyStatus("playing");

      const textLength = seg.text.length || 1;
      engine.speak(
        seg.text,
        { rate: rateRef.current, voiceURI: voiceRef.current },
        {
          onStart: () => applyStatus("playing"),
          onBoundary: (charIndex) => {
            const next = Math.max(0, Math.min(1, charIndex / textLength));
            setProgress(next);
          },
          onEnd: () => {
            const nextIndex = indexRef.current + 1;
            if (nextIndex < segmentsRef.current.length) {
              speakAtRef.current(nextIndex);
            } else {
              applyStatus("idle");
              setProgress(0);
            }
          },
          onError: (message) => {
            applyStatus("idle");
            setProgress(0);
            onErrorRef.current?.(message);
          },
        },
      );
    },
    [applyStatus],
  );

  speakAtRef.current = speakAt;

  const play = useCallback(
    (fromIndex?: number) => {
      const start = fromIndex ?? indexRef.current;
      speakAtRef.current(start);
    },
    [],
  );

  const pause = useCallback(() => {
    engineRef.current?.pause();
    if (statusRef.current === "playing") applyStatus("paused");
  }, [applyStatus]);

  const resume = useCallback(() => {
    engineRef.current?.resume();
    if (statusRef.current === "paused") applyStatus("playing");
  }, [applyStatus]);

  const stop = useCallback(() => {
    engineRef.current?.stop();
    indexRef.current = 0;
    setIndex(0);
    setProgress(0);
    applyStatus("idle");
  }, [applyStatus]);

  const next = useCallback(() => {
    const target = Math.min(indexRef.current + 1, segmentsRef.current.length - 1);
    if (target < 0) return;
    speakAtRef.current(target);
  }, []);

  const prev = useCallback(() => {
    const target = Math.max(indexRef.current - 1, 0);
    speakAtRef.current(target);
  }, []);

  const setRate = useCallback(
    (nextRate: number) => {
      rateRef.current = nextRate;
      // 朗读中改倍速：重读当前段以立即生效（浏览器不支持运行时改 utterance.rate）。
      if (statusRef.current === "playing") {
        speakAtRef.current(indexRef.current);
      }
    },
    [],
  );

  const reloadSegments = useCallback(
    (segs: SpeechSegment[]) => {
      engineRef.current?.stop();
      segmentsRef.current = segs;
      setInternalSegments(segs);
      indexRef.current = 0;
      setIndex(0);
      setProgress(0);
      applyStatus("idle");
    },
    [applyStatus],
  );

  // 外部 segments 变更（非 reloadSegments 路径）时同步。
  const prevSegmentsProp = useRef<SpeechSegment[]>(segments);
  useEffect(() => {
    if (prevSegmentsProp.current === segments) return;
    prevSegmentsProp.current = segments;
    engineRef.current?.stop();
    segmentsRef.current = segments;
    setInternalSegments(segments);
    indexRef.current = 0;
    setIndex(0);
    setProgress(0);
    applyStatus("idle");
  }, [segments, applyStatus]);

  // 卸载时停止朗读，避免离开正文后仍在后台发声。
  useEffect(() => {
    return () => {
      engineRef.current?.stop();
      engineRef.current = null;
    };
  }, []);

  return {
    supported,
    status,
    index,
    total: internalSegments.length,
    progress,
    rate: rateRef.current,
    play,
    pause,
    resume,
    stop,
    next,
    prev,
    setRate,
    reloadSegments,
  };
}
