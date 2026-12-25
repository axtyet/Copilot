import { render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { TooltipProvider } from "@/components/ui/tooltip";
import { useQualityStore } from "@/stores/quality-store";
import type { EntryQualityItem } from "@/types/settings";
import { QualityBadges, qualityTone } from "./quality-badges";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, opts?: { score?: number }) =>
      opts && typeof opts.score === "number" ? `${key}:${opts.score}` : key,
  }),
}));

function label(partial: Partial<EntryQualityItem>): EntryQualityItem {
  return {
    title: "t",
    quality: 85,
    category: "教程",
    isAd: false,
    adProb: 0,
    isClickbait: false,
    clickbaitProb: 0,
    confidence: 0.9,
    model: "jev",
    providerName: "typesafe",
    ...partial,
  };
}

function renderBadges() {
  return render(
    <TooltipProvider>
      <QualityBadges entryId="e1" />
    </TooltipProvider>,
  );
}

describe("qualityTone 分档", () => {
  it("≥75 绿、40–74 黄、<40 红", () => {
    expect(qualityTone(75)).toBe("success");
    expect(qualityTone(74)).toBe("warning");
    expect(qualityTone(40)).toBe("warning");
    expect(qualityTone(39)).toBe("danger");
  });
});

describe("QualityBadges 渲染", () => {
  beforeEach(() => {
    useQualityStore.setState({ labels: {} });
  });

  it("未打分不显示任何东西", () => {
    const { container } = renderBadges();
    expect(container.querySelector("[data-entry-quality]")).toBeNull();
  });

  it("已打分显示质量分 + 分类", () => {
    useQualityStore.setState({ labels: { e1: label({ quality: 85, category: "教程" }) } });
    const { container } = renderBadges();
    expect(container.querySelector("[data-entry-quality]")).not.toBeNull();
    expect(screen.getByText("entry.quality_score:85")).toBeTruthy();
    expect(screen.getByText("教程")).toBeTruthy();
  });

  it("推广 / 标题党各显示警示 Chip", () => {
    useQualityStore.setState({
      labels: { e1: label({ isAd: true, isClickbait: true, category: "" }) },
    });
    const { container } = renderBadges();
    expect(container.querySelectorAll('[data-entry-quality] span').length).toBeGreaterThan(0);
    expect(screen.getAllByText("entry.quality_ad").length).toBeGreaterThan(0);
    expect(screen.getAllByText("entry.quality_clickbait").length).toBeGreaterThan(0);
  });
});
