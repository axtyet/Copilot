/**
 * 整页显示效果层：把 `screenEffect` 设置渲染成若干覆盖整个视口的固定层。
 *
 * 叠加顺序对齐 Papiro：去色（灰度）→ 纸纹 → 染色乘算 → 压暗。
 *
 * 实现要点：
 *   - `createPortal(..., document.body)`：层挂在 `<body>` 下平级渲染，**不套带 z-index
 *     的公共容器**——否则 `mix-blend-mode` / `backdrop-filter` 只能跟容器内的内容混合，
 *     无法与整页内容混合；
 *   - 各层 `position: fixed; inset: 0; pointer-events: none; aria-hidden: true`，
 *     不挡任何交互；
 *   - z-index 取 `HOST_LAYER_SLOTS`：灰度 100020 → 纸纹 100021 →（浮层槽 100022）→ 染色 100030 → 压暗 100031，
 *     盖过 HeroUI Modal（100000）/ Toast（100010）/ 其它弹层（100003）；纸纹与染色之间留出的
 *     通用浮层槽让插件模态框能保持本色（见 `@/lib/layer-slots`）；
 *   - 无任何可见效果时返回 null，不渲染节点。
 */
import { useMemo } from "react";
import { createPortal } from "react-dom";
import type { CSSProperties, ReactNode } from "react";
import { useUISettingKey } from "@/hooks/useUISettings";
import { HOST_LAYER_SLOTS } from "@/lib/layer-slots";
import { getGrainDataURL } from "./grain";
import {
  isScreenEffectVisible,
  screenEffectDimOpacity,
  screenEffectGrainOpacity,
  screenEffectTintColor,
} from "./model";

/** 层名（测试 / 验收按 `data-screen-effect-layer` 断言）。 */
type LayerName = "grayscale" | "grain" | "tint" | "dim";

const LAYER_BASE: CSSProperties = {
  position: "fixed",
  inset: 0,
  pointerEvents: "none",
};

function EffectLayer({
  name,
  zIndex,
  style,
}: {
  name: LayerName;
  zIndex: number;
  style: CSSProperties;
}) {
  return (
    <div
      data-screen-effect-layer={name}
      aria-hidden="true"
      style={{ ...LAYER_BASE, zIndex, ...style }}
    />
  );
}

export function ScreenEffectLayer(): ReactNode {
  const state = useUISettingKey("screenEffect");
  const grainURL = useMemo(() => getGrainDataURL(), []);

  if (!isScreenEffectVisible(state)) return null;

  const layers: ReactNode[] = [];

  // 1. 灰度层：整页去色（backdrop-filter，跟随其后的所有页面内容）。
  if (state.grayscale) {
    layers.push(
      <EffectLayer
        key="grayscale"
        name="grayscale"
        zIndex={HOST_LAYER_SLOTS.screenGrayscale}
        style={{
          backdropFilter: "grayscale(1)",
          WebkitBackdropFilter: "grayscale(1)",
        }}
      />,
    );
  }

  // 2. 纸纹层：噪点纹理平铺，透明度 = 颗粒 × 0.22。
  const grainOpacity = screenEffectGrainOpacity(state);
  if (grainOpacity > 0 && grainURL) {
    layers.push(
      <EffectLayer
        key="grain"
        name="grain"
        zIndex={HOST_LAYER_SLOTS.screenGrain}
        style={{
          backgroundImage: `url(${grainURL})`,
          backgroundRepeat: "repeat",
          backgroundSize: "128px 128px",
          opacity: grainOpacity,
        }}
      />,
    );
  }

  // 3. 染色层：向白混合后的基色，multiply 与页面内容相乘。
  const tintColor = screenEffectTintColor(state);
  if (tintColor !== "#ffffff") {
    layers.push(
      <EffectLayer
        key="tint"
        name="tint"
        zIndex={HOST_LAYER_SLOTS.screenTint}
        style={{
          backgroundColor: tintColor,
          mixBlendMode: "multiply",
        }}
      />,
    );
  }

  // 4. 压暗层：纯黑半透明，透明度 = 压暗值（上限 0.85，绝不纯黑）。
  const dimOpacity = screenEffectDimOpacity(state);
  if (dimOpacity > 0) {
    layers.push(
      <EffectLayer
        key="dim"
        name="dim"
        zIndex={HOST_LAYER_SLOTS.screenDim}
        style={{
          backgroundColor: "#000",
          opacity: dimOpacity,
        }}
      />,
    );
  }

  if (layers.length === 0) return null;
  return createPortal(<>{layers}</>, document.body);
}
