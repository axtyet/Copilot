import type { Status } from "./api";

// The first-run guide's state, remembered in this window: "active" while
// it runs (or after Settings reopens it), "done" or "skipped" afterwards.
// Nothing stored means it was never shown.
export type GuideState = "active" | "done" | "skipped";

const KEY = "linker.onboarding";
// Set while the guide itself started Linker for speed tests and nobody has
// turned it on yet: leaving the guide then stops it again.
const STARTED = "linker.onboarding.started";

function read(key: string): string | null {
  try {
    return localStorage.getItem(key);
  } catch {
    return null;
  }
}

function write(key: string, value: string | null) {
  try {
    if (value === null) localStorage.removeItem(key);
    else localStorage.setItem(key, value);
  } catch {
    // storage unavailable: the guide simply follows the daemon's state
  }
}

export function guideState(): GuideState | null {
  const v = read(KEY);
  return v === "active" || v === "done" || v === "skipped" ? v : null;
}

export function setGuideState(v: GuideState) {
  write(KEY, v);
}

// showGuide: reopened or still running, or never seen by someone with no
// lines yet. Existing users (lines in the daemon) never see it unasked,
// even on a new computer or after the window's storage was cleared.
export function showGuide(status: Status): boolean {
  const v = guideState();
  if (v === "active") return true;
  return v === null && status.nodes === 0;
}

export const guideStartedCore = () => read(STARTED) === "1";
export const markGuideStartedCore = (on: boolean) => write(STARTED, on ? "1" : null);
