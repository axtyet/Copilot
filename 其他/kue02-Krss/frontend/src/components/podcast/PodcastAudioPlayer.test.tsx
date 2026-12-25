import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { PodcastAudioPlayer } from "./PodcastAudioPlayer";

describe("PodcastAudioPlayer", () => {
  it("倒退 / 播放 / 前进按钮按固定顺序出现在同一组", () => {
    const onTogglePlay = vi.fn();
    const onSkipBack = vi.fn();
    const onSkipForward = vi.fn();
    render(
      <PodcastAudioPlayer
        playing={false}
        currentTime={30}
        duration={120}
        playLabel="播放本期节目"
        progressLabel="音频进度"
        skipBackLabel="后退 15 秒"
        skipForwardLabel="前进 15 秒"
        onTogglePlay={onTogglePlay}
        onSkipBack={onSkipBack}
        onSkipForward={onSkipForward}
      />,
    );
    const back = screen.getByRole("button", { name: "后退 15 秒" });
    const play = screen.getByRole("button", { name: "播放本期节目" });
    const forward = screen.getByRole("button", { name: "前进 15 秒" });
    expect(back.compareDocumentPosition(play) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(play.compareDocumentPosition(forward) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();

    fireEvent.click(back);
    fireEvent.click(play);
    fireEvent.click(forward);
    expect(onSkipBack).toHaveBeenCalledTimes(1);
    expect(onTogglePlay).toHaveBeenCalledTimes(1);
    expect(onSkipForward).toHaveBeenCalledTimes(1);
  });

  it("seekDisabled 只锁波形和快进快退，播放按钮仍可点", () => {
    const onTogglePlay = vi.fn();
    render(
      <PodcastAudioPlayer
        playing={false}
        currentTime={0}
        duration={120}
        seekDisabled
        playLabel="播放本期节目"
        progressLabel="音频进度"
        skipBackLabel="后退 15 秒"
        skipForwardLabel="前进 15 秒"
        onTogglePlay={onTogglePlay}
      />,
    );
    const play = screen.getByRole("button", { name: "播放本期节目" });
    expect((play as HTMLButtonElement).disabled).toBe(false);
    expect(
      (screen.getByRole("button", { name: "后退 15 秒" }) as HTMLButtonElement).disabled,
    ).toBe(true);
    const slider = screen.getByRole("slider", { name: "音频进度" });
    expect((slider as HTMLInputElement).disabled).toBe(true);
    fireEvent.click(play);
    expect(onTogglePlay).toHaveBeenCalledTimes(1);
  });
});
