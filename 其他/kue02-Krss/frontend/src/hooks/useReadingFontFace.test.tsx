import { cleanup, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { useReadingFontFace } from "@/hooks/useReadingFontFace";

vi.mock("@/hooks/useLocalFonts", () => ({
  useLocalFonts: () => [],
}));

function FaceConsumer({
  latin,
  cjk,
}: {
  latin?: string;
  cjk?: string;
}) {
  useReadingFontFace(latin, cjk);
  return null;
}

afterEach(() => {
  cleanup();
  document.getElementById("krss-reading-font-faces")?.remove();
});

describe("useReadingFontFace（列表展开正文的别名 face 注入）", () => {
  it("中英分别设置时注入别名 @font-face，多个卡片共用且卸载时清理", () => {
    const first = render(<FaceConsumer latin="serif" cjk="mono" />);
    const second = render(<FaceConsumer latin="serif" cjk="mono" />);
    const node = document.getElementById("krss-reading-font-faces");
    expect(node?.textContent).toContain("@font-face");
    expect(node?.textContent).toContain("__krss_cjk_preset_mono");
    expect(node?.textContent).toContain("unicode-range:");

    first.unmount();
    expect(document.getElementById("krss-reading-font-faces")?.textContent).toContain(
      "__krss_cjk_preset_mono",
    );
    second.unmount();
    expect(document.getElementById("krss-reading-font-faces")).toBeNull();
  });

  it("同一字体或中文跟随主题而无分体时不注入 face", () => {
    render(<FaceConsumer latin="serif" />);
    expect(document.getElementById("krss-reading-font-faces")).toBeNull();
  });
});
