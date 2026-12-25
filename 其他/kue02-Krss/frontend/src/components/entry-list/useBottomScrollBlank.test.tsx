import { useRef } from "react";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { useBottomScrollBlank } from "./useBottomScrollBlank";

function Harness({ hasNextPage = false }: { hasNextPage?: boolean }) {
  const scrollRef = useRef<HTMLDivElement>(null);
  const blank = useBottomScrollBlank({ scrollRef, hasNextPage });
  return (
    <div ref={scrollRef} data-testid="scroller">
      <div>content</div>
      {blank > 0 && (
        <div data-testid="spacer" style={{ height: blank }}>
          blank
        </div>
      )}
    </div>
  );
}

describe("useBottomScrollBlank", () => {
  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
  });

  it("内容自然超出一屏且无下一页时，加约 40% 视口留白", async () => {
    const clientHeight = vi
      .spyOn(HTMLElement.prototype, "clientHeight", "get")
      .mockReturnValue(500);
    const scrollHeight = vi
      .spyOn(HTMLElement.prototype, "scrollHeight", "get")
      .mockReturnValue(2000);
    render(<Harness />);
    await waitFor(() => {
      expect(screen.getByTestId("spacer").style.height).toBe("200px");
    });
    expect(clientHeight).toHaveBeenCalled();
    expect(scrollHeight).toHaveBeenCalled();
  });

  it("还有下一页时不加留白", async () => {
    vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(500);
    vi.spyOn(HTMLElement.prototype, "scrollHeight", "get").mockReturnValue(2000);
    render(<Harness hasNextPage />);
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(screen.queryByTestId("spacer")).toBeNull();
  });

  it("短内容不制造多余滚动留白", async () => {
    vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(500);
    vi.spyOn(HTMLElement.prototype, "scrollHeight", "get").mockReturnValue(400);
    render(<Harness />);
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(screen.queryByTestId("spacer")).toBeNull();
  });
});
