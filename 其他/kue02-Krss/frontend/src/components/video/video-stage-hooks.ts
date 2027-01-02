import { createContext, useContext } from "react";

export interface VideoStageSlotApi {
  key: string;
  setActive: (active: boolean) => void;
  /** 宿主槽位节点：容器被小窗接管后仍留在原位置，供「滚回原位自动归位」观察可见性 */
  getHostSlot: () => HTMLElement | null;
}

/** 是否处于全局视频舞台内（真实应用里始终为 true；孤立单测渲染时为 false，退回内联渲染） */
export const VideoStageContext = createContext(false);

export const VideoStageSlotContext = createContext<VideoStageSlotApi | null>(
  null,
);

/** 是否处于全局视频舞台内（真实应用里始终为 true；孤立单测渲染时为 false，退回内联渲染） */
export function useVideoStageAvailable(): boolean {
  return useContext(VideoStageContext);
}

/** 舞台槽位内的播放器用于上报「当前是会话归属实例」（供小窗认领） */
export function useVideoStageSlotApi(): VideoStageSlotApi | null {
  return useContext(VideoStageSlotContext);
}
