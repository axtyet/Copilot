import { describe, it, expect, beforeEach, vi } from "vitest";
import { render, screen, fireEvent, act } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useLightboxStore } from "@/stores/lightbox-store";
import { useTranslationStore } from "@/stores/translation-store";
import { Lightbox } from "./Lightbox";
import type { Entry, Feed } from "@/types/api";

// Mock window.scrollTo (not implemented in jsdom)
vi.stubGlobal("scrollTo", vi.fn());

/** 用 MouseEvent 补齐 pointer 字段派发，驱动真实 useImageZoom 的触屏判定 */
function fireTouchPointer(
  element: Element,
  type: "pointerdown" | "pointerup",
  x: number,
  y: number,
  pointerId = 1,
) {
  const event = new MouseEvent(type, {
    bubbles: true,
    cancelable: true,
    clientX: x,
    clientY: y,
    button: 0,
  });
  Object.defineProperties(event, {
    pointerId: { value: pointerId },
    pointerType: { value: "touch" },
    isPrimary: { value: pointerId === 1 },
  });
  fireEvent(element, event);
}

// Mock react-i18next
vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
  }),
}));

// 避免真打 AI 设置接口；固定目标语言为 zh-CN
vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({
    data: { summaryLanguage: "zh-CN", autoTranslate: false },
  }),
}));

// Create a wrapper with QueryClientProvider
const createWrapper = () => {
  const queryClient = new QueryClient({
    defaultOptions: {
      queries: { retry: false },
      mutations: { retry: false },
    },
  });
  return ({ children }: { children: React.ReactNode }) => (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );
};

// Mock embla-carousel-react with controllable API
const mockScrollPrev = vi.fn();
const mockScrollNext = vi.fn();
const mockScrollTo = vi.fn();
const mockReInit = vi.fn();
const mockSelectedScrollSnap = vi.fn(() => 0);
const mockOn = vi.fn();
const mockOff = vi.fn();

let capturedEmblaOptions: {
  startIndex?: number;
  watchDrag?: (
    api?: unknown,
    event?: { touches?: { length: number } },
  ) => boolean;
} = {};

vi.mock("embla-carousel-react", () => ({
  default: (options: {
    startIndex?: number;
    watchDrag?: (
      api?: unknown,
      event?: { touches?: { length: number } },
    ) => boolean;
  }) => {
    capturedEmblaOptions = options;
    return [
      vi.fn(), // emblaRef
      {
        scrollPrev: mockScrollPrev,
        scrollNext: mockScrollNext,
        scrollTo: mockScrollTo,
        reInit: mockReInit,
        selectedScrollSnap: mockSelectedScrollSnap,
        on: mockOn,
        off: mockOff,
      },
    ];
  },
}));

// Mock framer-motion to avoid animation issues in tests
vi.mock("framer-motion", () => ({
  AnimatePresence: ({ children }: { children: React.ReactNode }) => children,
  motion: {
    div: ({
      children,
      className,
      onClick,
      onDoubleClick,
      onPointerDown,
      onPointerUp,
      onPointerCancel,
    }: {
      children: React.ReactNode;
      className?: string;
      onClick?: React.MouseEventHandler<HTMLDivElement>;
      onDoubleClick?: React.MouseEventHandler<HTMLDivElement>;
      onPointerDown?: React.PointerEventHandler<HTMLDivElement>;
      onPointerUp?: React.PointerEventHandler<HTMLDivElement>;
      onPointerCancel?: React.PointerEventHandler<HTMLDivElement>;
    }) => (
      <div
        className={className}
        onClick={onClick}
        onDoubleClick={onDoubleClick}
        onPointerDown={onPointerDown}
        onPointerUp={onPointerUp}
        onPointerCancel={onPointerCancel}
      >
        {children}
      </div>
    ),
  },
}));

const mockVideoEntry: Entry = {
  id: "1",
  feedId: "100",
  title: "Video Entry",
  url: "https://example.com/video",
  content: "<p>Video content</p>",
  thumbnailUrl: "https://example.com/video_thumb_123.jpg", // Contains 'video_thumb'
  author: "Test Author",
  publishedAt: "2024-01-15T10:00:00Z",
  read: false,
  starred: false,
  muted: false,
  createdAt: "2024-01-15T10:00:00Z",
  updatedAt: "2024-01-15T10:00:00Z",
};

const mockImageEntry: Entry = {
  id: "2",
  feedId: "100",
  title: "Image Entry",
  url: "https://example.com/image",
  content: "<p>Image content</p>",
  thumbnailUrl: "https://example.com/image.jpg", // Regular image
  author: "Test Author",
  publishedAt: "2024-01-15T10:00:00Z",
  read: false,
  starred: false,
  muted: false,
  createdAt: "2024-01-15T10:00:00Z",
  updatedAt: "2024-01-15T10:00:00Z",
};

const mockFeed: Feed = {
  id: "100",
  title: "Test Feed",
  url: "https://example.com/feed.xml",
  siteUrl: "https://example.com",
  type: "picture",
  createdAt: "2024-01-01T00:00:00Z",
  updatedAt: "2024-01-15T10:00:00Z",
};

// Multiple images for carousel tests
const mockMultipleImages = [
  "https://example.com/image1.jpg",
  "https://example.com/image2.jpg",
  "https://example.com/image3.jpg",
];

describe("Lightbox", () => {
  beforeEach(() => {
    // Reset all mocks
    mockScrollPrev.mockClear();
    mockScrollNext.mockClear();
    mockScrollTo.mockClear();
    mockReInit.mockClear();
    mockSelectedScrollSnap.mockClear();
    mockOn.mockClear();
    mockOff.mockClear();
    capturedEmblaOptions = {};
    useLightboxStore.getState().reset();
  });

  /**
   * BUG regression test: Video play button click area was too large
   *
   * Problem: The video play overlay link used `absolute inset-0` which made
   * the entire lightbox area clickable, instead of just the play button.
   *
   * Root cause: `inset-0` equals `top:0; right:0; bottom:0; left:0;`, which
   * expanded the link to cover the entire parent container (full screen).
   *
   * Fix: Remove `inset-0` so the link naturally wraps only the Play icon.
   * Also added `stopPropagation()` to prevent closing lightbox on click.
   */
  describe("BUG: video play button click area too large", () => {
    // Helper to find the video play button link (contains Play icon with size-20)
    const findVideoPlayLink = () => {
      const links = screen.queryAllByRole("link");
      return links.find((link) => {
        // The video play link has the Play icon with size-20 class
        const svg = link.querySelector("svg");
        return svg?.classList.contains("size-20");
      });
    };

    it("should NOT have inset-0 class on video play link (was covering entire lightbox)", () => {
      // Open lightbox with video entry
      useLightboxStore
        .getState()
        .open(mockVideoEntry, mockFeed, [mockVideoEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Find the play button link (has Play icon with size-20)
      const playLink = findVideoPlayLink();
      expect(playLink).toBeDefined();

      // Verify the link does NOT have inset-0 class (the bug)
      expect(playLink!.className).not.toContain("inset-0");

      // Verify it still has absolute positioning for centering
      expect(playLink!.className).toContain("absolute");
    });

    it("should only show play button for video thumbnails", () => {
      // Open lightbox with regular image entry
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // For regular images, the play button should NOT appear
      const playLink = findVideoPlayLink();
      expect(playLink).toBeUndefined();
    });

    it("should have correct link attributes on video play button", () => {
      useLightboxStore
        .getState()
        .open(mockVideoEntry, mockFeed, [mockVideoEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      const playLink = findVideoPlayLink();
      expect(playLink).toBeDefined();

      // Link should be properly configured
      expect(playLink!.getAttribute("href")).toBe(mockVideoEntry.url);
      expect(playLink!.getAttribute("target")).toBe("_blank");
      expect(playLink!.getAttribute("rel")).toBe("noopener noreferrer");
    });
  });

  describe("lightbox visibility", () => {
    it("should not render content when closed", () => {
      render(<Lightbox />, { wrapper: createWrapper() });

      // Lightbox should not be visible when closed (no h-dvh container)
      expect(screen.queryByText("Test Feed")).toBeNull();
    });

    it("should render content when open", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Should show feed title and entry title
      expect(screen.getByText("Test Feed")).toBeDefined();
      expect(screen.getByText("Image Entry")).toBeDefined();
    });
  });

  /**
   * BUG regression test: Background page scrollable on mobile touch
   *
   * Problem: When lightbox is open, the background page could still be scrolled
   * on mobile devices using touch gestures.
   *
   * Fix: Non-iOS PWA uses position: fixed to lock scroll. iOS PWA uses
   * touchmove prevention to avoid viewport shrink/white bar issues.
   */
  describe("BUG: background page scrollable on mobile touch", () => {
    const setIOSPWA = () => {
      const originalNavigator = navigator;
      const originalMatchMedia = window.matchMedia;

      vi.stubGlobal("navigator", {
        userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)",
        platform: "iPhone",
        maxTouchPoints: 5,
        standalone: true,
      });

      window.matchMedia = vi.fn().mockImplementation((query: string) => ({
        matches: query === "(display-mode: standalone)",
        media: query,
        onchange: null,
        addListener: vi.fn(),
        removeListener: vi.fn(),
        addEventListener: vi.fn(),
        removeEventListener: vi.fn(),
        dispatchEvent: vi.fn(),
      }));

      return () => {
        vi.stubGlobal("navigator", originalNavigator);
        window.matchMedia = originalMatchMedia;
      };
    };

    beforeEach(() => {
      // Reset body styles before each test
      document.body.style.position = "";
      document.body.style.top = "";
      document.body.style.left = "";
      document.body.style.right = "";
      document.body.style.overflow = "";
      document.documentElement.style.overflow = "";
    });

    it("should use position:fixed to lock body scroll on non-iOS PWA", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Body should have position: fixed (iOS Safari requirement)
      expect(document.body.style.position).toBe("fixed");
      // Body should have overflow: hidden
      expect(document.body.style.overflow).toBe("hidden");
      // Body should have left and right set to prevent width change
      expect(document.body.style.left).toBe("0px");
      expect(document.body.style.right).toBe("0px");
    });

    it("should prevent touchmove on iOS PWA without position:fixed", () => {
      const restoreEnv = setIOSPWA();
      const addListenerSpy = vi.spyOn(document, "addEventListener");
      const removeListenerSpy = vi.spyOn(document, "removeEventListener");

      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      const { unmount } = render(<Lightbox />, { wrapper: createWrapper() });

      expect(document.body.style.position).toBe("");
      expect(document.body.style.overflow).toBe("hidden");
      expect(document.documentElement.style.overflow).toBe("hidden");

      const addCall = addListenerSpy.mock.calls.find(
        ([eventName]) => eventName === "touchmove",
      );
      expect(addCall).toBeDefined();
      expect(addCall?.[2]).toEqual({ passive: false });

      act(() => {
        useLightboxStore.getState().close();
        useLightboxStore.getState().reset();
      });

      unmount();

      const handler = addCall?.[1] as EventListener;
      const removeCall = removeListenerSpy.mock.calls.find(
        ([eventName, listener]) =>
          eventName === "touchmove" && listener === handler,
      );
      expect(removeCall).toBeDefined();

      addListenerSpy.mockRestore();
      removeListenerSpy.mockRestore();
      restoreEnv();
    });

    it("should set body top based on scroll position", () => {
      // Simulate a scroll position (jsdom doesn't support scrollY well, but we test the logic)
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Body top should be set (even if 0 in jsdom)
      expect(document.body.style.top).toMatch(/^-?\d+px$/);
    });

    it("should clear body styles when lightbox closes", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      const { unmount } = render(<Lightbox />, { wrapper: createWrapper() });

      // Verify styles are applied when open
      expect(document.body.style.position).toBe("fixed");

      // Close the lightbox (wrap in act() to handle state updates)
      act(() => {
        useLightboxStore.getState().close();
        useLightboxStore.getState().reset();
      });

      // Re-render to trigger effect cleanup
      unmount();

      // Body styles should be cleared
      expect(document.body.style.position).toBe("");
      expect(document.body.style.overflow).toBe("");
    });
  });

  /**
   * Multi-image carousel navigation tests
   *
   * Tests for arrow button navigation with smooth animations.
   * The key fix was memoizing Embla options to prevent reInit
   * which would skip animations.
   */
  describe("multi-image carousel navigation", () => {
    it("should show navigation arrows when multiple images", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Should have prev and next buttons
      const buttons = screen.getAllByRole("button");
      // Find arrow buttons (they have size-10 class and arrow SVG paths)
      const arrowButtons = buttons.filter((btn) => {
        const svg = btn.querySelector("svg.size-6");
        return svg !== null && btn.className.includes("absolute");
      });
      expect(arrowButtons.length).toBe(2);
    });

    it("should NOT show navigation arrows for single image", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Find arrow buttons (absolute positioned with size-6 svg)
      const buttons = screen.getAllByRole("button");
      const arrowButtons = buttons.filter((btn) => {
        const svg = btn.querySelector("svg.size-6");
        return (
          svg !== null &&
          btn.className.includes("absolute") &&
          btn.className.includes("left-4")
        );
      });
      expect(arrowButtons.length).toBe(0);
    });

    it("should call emblaApi.scrollNext when clicking next arrow", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Find the next button (right arrow)
      const buttons = screen.getAllByRole("button");
      const nextButton = buttons.find(
        (btn) =>
          btn.className.includes("right-4") &&
          btn.className.includes("absolute"),
      );
      expect(nextButton).toBeDefined();

      fireEvent.click(nextButton!);
      expect(mockScrollNext).toHaveBeenCalled();
    });

    it("should call emblaApi.scrollPrev when clicking prev arrow", () => {
      // Start at index 1 so prev button is visible
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages, 1);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Find the prev button (left arrow)
      const buttons = screen.getAllByRole("button");
      const prevButton = buttons.find(
        (btn) =>
          btn.className.includes("left-4") &&
          btn.className.includes("absolute"),
      );
      expect(prevButton).toBeDefined();

      fireEvent.click(prevButton!);
      expect(mockScrollPrev).toHaveBeenCalled();
    });

    it("should display image counter for multiple images", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Should show "1 / 3" counter
      expect(screen.getByText("1 / 3")).toBeDefined();
    });

    it("should NOT display image counter for single image", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Should NOT show counter
      expect(screen.queryByText(/\d+ \/ \d+/)).toBeNull();
    });
  });

  /**
   * Keyboard navigation tests
   */
  describe("keyboard navigation", () => {
    it("should close lightbox on Escape key", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Lightbox should be open
      expect(screen.getByText("Test Feed")).toBeDefined();

      // Press Escape
      fireEvent.keyDown(document, { key: "Escape" });

      // Store should be closed (but content may still render due to AnimatePresence mock)
      expect(useLightboxStore.getState().isOpen).toBe(false);
    });

    it("should call scrollNext on ArrowRight key", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);

      render(<Lightbox />, { wrapper: createWrapper() });

      fireEvent.keyDown(document, { key: "ArrowRight" });

      expect(mockScrollNext).toHaveBeenCalled();
    });

    it("should call scrollPrev on ArrowLeft key", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);

      render(<Lightbox />, { wrapper: createWrapper() });

      fireEvent.keyDown(document, { key: "ArrowLeft" });

      expect(mockScrollPrev).toHaveBeenCalled();
    });
  });

  /**
   * Star button tests
   */
  describe("star button", () => {
    it("should render star button", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Find star button by its SVG path (star shape)
      const buttons = screen.getAllByRole("button");
      const starButton = buttons.find((btn) => {
        const svg = btn.querySelector("svg.size-5");
        const path = svg?.querySelector("path");
        return path?.getAttribute("d")?.includes("M12 2l3.09");
      });
      expect(starButton).toBeDefined();
    });

    it("should show filled star when entry is starred", () => {
      const starredEntry = { ...mockImageEntry, starred: true };
      useLightboxStore
        .getState()
        .open(starredEntry, mockFeed, [starredEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Find star button
      const buttons = screen.getAllByRole("button");
      const starButton = buttons.find((btn) => {
        const svg = btn.querySelector("svg.size-5");
        const path = svg?.querySelector("path");
        return path?.getAttribute("d")?.includes("M12 2l3.09");
      });

      // Should have amber color class when starred
      expect(starButton?.className).toContain("amber");
    });
  });

  /**
   * External link button tests
   */
  describe("external link button", () => {
    it("should render external link button when entry has URL", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

      render(<Lightbox />, { wrapper: createWrapper() });

      // Find the external link (not the video play link)
      const links = screen.getAllByRole("link");
      const externalLink = links.find((link) => {
        const svg = link.querySelector("svg.size-5");
        // External link has a different path than the play button
        return svg !== null && !svg.classList.contains("size-20");
      });

      expect(externalLink).toBeDefined();
      expect(externalLink?.getAttribute("href")).toBe(mockImageEntry.url);
      expect(externalLink?.getAttribute("target")).toBe("_blank");
    });
  });

  /**
   * BUG regression test: Embla options causing reInit and skipping animations
   *
   * Problem: When currentIndex changed, the Embla options object changed
   * (due to startIndex: currentIndex), causing Embla to reInit and skip animations.
   *
   * Fix: Use useMemo to stabilize options and initialIndexRef to capture
   * the starting index only when lightbox opens.
   */
  describe("BUG: Embla reInit skipping animations", () => {
    it("should register event listener on emblaApi", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);

      render(<Lightbox />, { wrapper: createWrapper() });

      // emblaApi.on should be called to register select event
      expect(mockOn).toHaveBeenCalledWith("select", expect.any(Function));
    });

    it("should clean up event listener on unmount", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);

      const { unmount } = render(<Lightbox />, { wrapper: createWrapper() });

      unmount();

      // emblaApi.off should be called to clean up
      expect(mockOff).toHaveBeenCalledWith("select", expect.any(Function));
    });
  });

  describe("单图点击、拖动与双指手势", () => {
    const openSingle = () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);
    };

    it("单图单击图片延时 320ms 关闭", async () => {
      openSingle();
      const { container } = render(<Lightbox />, { wrapper: createWrapper() });

      const img = container.querySelector("img");
      expect(img).not.toBeNull();

      fireEvent.click(img!);
      expect(useLightboxStore.getState().isOpen).toBe(true);

      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 420));
      });
      expect(useLightboxStore.getState().isOpen).toBe(false);
    });

    it("单图双击图片触发缩放且不关闭", async () => {
      openSingle();
      const { container } = render(<Lightbox />, { wrapper: createWrapper() });

      const img = container.querySelector("img");
      expect(img).not.toBeNull();

      fireEvent.click(img!);
      fireEvent.click(img!);

      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 420));
      });
      expect(useLightboxStore.getState().isOpen).toBe(true);
      expect(img!.style.transform).toContain("scale(2)");
    });

    it("单图拖动超过阈值后松手不关闭", async () => {
      openSingle();
      const { container } = render(<Lightbox />, { wrapper: createWrapper() });

      const img = container.querySelector("img");
      expect(img).not.toBeNull();
      const stage = img!.parentElement!;

      fireEvent.pointerDown(stage, { clientX: 100, clientY: 100 });
      fireEvent.pointerUp(stage, { clientX: 160, clientY: 100 });
      fireEvent.click(img!, { clientX: 160, clientY: 100 });

      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 420));
      });
      expect(useLightboxStore.getState().isOpen).toBe(true);
    });

    it("双指按下时 watchDrag 返回 false", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);
      render(<Lightbox />, { wrapper: createWrapper() });

      expect(
        capturedEmblaOptions.watchDrag!(undefined, {
          touches: { length: 2 },
        }),
      ).toBe(false);
      expect(
        capturedEmblaOptions.watchDrag!(undefined, {
          touches: { length: 1 },
        }),
      ).toBe(true);
    });

    it("第二指落下后即使 touches 报 1，watchDrag 也返回 false", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);
      const { container } = render(<Lightbox />, {
        wrapper: createWrapper(),
      });
      const img = container.querySelector("img")!;

      expect(
        capturedEmblaOptions.watchDrag!(undefined, { touches: { length: 1 } }),
      ).toBe(true);

      // 第一指先落、第二指后落（touches 仍可能报 1），实时多指标记应兜底
      fireTouchPointer(img, "pointerdown", 100, 100, 1);
      fireTouchPointer(img, "pointerdown", 200, 100, 2);
      expect(
        capturedEmblaOptions.watchDrag!(undefined, { touches: { length: 1 } }),
      ).toBe(false);
    });

    it("触屏双击放大后立刻点空白能关闭（不被 suppress 误吞）", () => {
      openSingle();
      const { container } = render(<Lightbox />, { wrapper: createWrapper() });
      const img = container.querySelector("img")!;
      const stage = img.parentElement!;

      // 第一次点按（记录上一次点按）
      fireTouchPointer(img, "pointerdown", 120, 120);
      fireTouchPointer(stage, "pointerup", 120, 120);
      fireEvent.click(img, { clientX: 120, clientY: 120 });
      // 第二次点按 → 双击放大，进入 500ms suppress 窗口
      fireTouchPointer(img, "pointerdown", 120, 120);
      fireTouchPointer(stage, "pointerup", 120, 120);
      expect(img.style.transform).toContain("scale(2)");

      // 立刻点空白（stage，落点非 img）：应继续走空白关闭，立即关闭
      fireTouchPointer(stage, "pointerdown", 300, 300);
      fireEvent.click(stage, { clientX: 300, clientY: 300 });
      expect(useLightboxStore.getState().isOpen).toBe(false);
    });

    it("触屏双击放大后点图片本身不关闭、也不二次切换", () => {
      openSingle();
      const { container } = render(<Lightbox />, { wrapper: createWrapper() });
      const img = container.querySelector("img")!;
      const stage = img.parentElement!;

      fireTouchPointer(img, "pointerdown", 120, 120);
      fireTouchPointer(stage, "pointerup", 120, 120);
      fireEvent.click(img, { clientX: 120, clientY: 120 });
      fireTouchPointer(img, "pointerdown", 120, 120);
      fireTouchPointer(stage, "pointerup", 120, 120);
      expect(img.style.transform).toContain("scale(2)");

      // 立刻点图片本身：落点仍在 img，suppress 窗口内被吞，不关闭、不二次切换（仍 scale(2)）
      fireTouchPointer(img, "pointerdown", 120, 120);
      fireEvent.click(img, { clientX: 120, clientY: 120 });
      expect(useLightboxStore.getState().isOpen).toBe(true);
      expect(img.style.transform).toContain("scale(2)");
    });
  });

  describe("多图点击图片与计数区域", () => {
    it("多图 1x 单击图片不会立即关闭（走 320ms 延时窗口）", async () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);
      const { container } = render(<Lightbox />, { wrapper: createWrapper() });

      const img = container.querySelector("img");
      expect(img).not.toBeNull();

      fireEvent.click(img!);
      expect(useLightboxStore.getState().isOpen).toBe(true);

      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 420));
      });
      expect(useLightboxStore.getState().isOpen).toBe(false);
    });

    it("点击页码计数区域不会关闭预览", () => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages);
      render(<Lightbox />, { wrapper: createWrapper() });

      fireEvent.click(screen.getByText("1 / 3"));
      expect(useLightboxStore.getState().isOpen).toBe(true);
    });
  });
});

describe("Lightbox 标题译文", () => {
  beforeEach(() => {
    useLightboxStore.getState().reset();
    useTranslationStore.setState({ data: {}, statuses: {} });
  });

  it("有译文时标题显示译文", () => {
    useTranslationStore.setState({
      data: {
        "2": { "zh-CN": { title: "译文标题", summary: null, content: null } },
      },
    });
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

    render(<Lightbox />, { wrapper: createWrapper() });

    expect(screen.getByText("译文标题")).toBeDefined();
    expect(screen.queryByText("Image Entry")).toBeNull();
  });

  it("无译文时回退原文标题", () => {
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

    render(<Lightbox />, { wrapper: createWrapper() });

    expect(screen.getByText("Image Entry")).toBeDefined();
  });
});

describe("Lightbox 底部玻璃控制条", () => {
  beforeEach(() => {
    useLightboxStore.getState().reset();
  });

  it("只留标题、来源时间与计数，不再堆正文摘要", () => {
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, mockMultipleImages);

    render(<Lightbox />, { wrapper: createWrapper() });

    expect(screen.getByText("Image Entry")).toBeDefined();
    expect(screen.getByText("Test Feed")).toBeDefined();
    expect(screen.getByText("1 / 3")).toBeDefined();
    // 正文留给正文页：灯箱里不再出现 content 去标签后的摘要
    expect(screen.queryByText(/Image content/)).toBeNull();
    // 玻璃条要有描边与饱和度，否则直接糊在黑底上
    const bar = screen.getByTestId("lightbox-thumb-strip").parentElement;
    expect(bar?.className).toContain("border-white/15");
    expect(bar?.className).toContain("backdrop-saturate-150");
  });

  it("单图条目不显示条目内计数；画廊里有多条时只显示画廊位置", () => {
    const other: Entry = {
      ...mockImageEntry,
      id: "3",
      title: "Other Entry",
      thumbnailUrl: "https://example.com/other.jpg",
    };
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!], 0, [
        {
          entry: mockImageEntry,
          feed: mockFeed,
          images: [mockImageEntry.thumbnailUrl!],
        },
        { entry: other, feed: mockFeed, images: [other.thumbnailUrl!] },
      ]);

    render(<Lightbox />, { wrapper: createWrapper() });

    expect(screen.queryByTestId("lightbox-thumb-strip")).toBeNull();
    expect(screen.getByTestId("gallery-counter").textContent).toBe("1 / 2");
    expect(screen.queryByText("1 / 1")).toBeNull();
  });

  it("没有标题时控制条只留来源、时间与计数", () => {
    useLightboxStore
      .getState()
      .open({ ...mockImageEntry, title: "" }, mockFeed, mockMultipleImages);

    render(<Lightbox />, { wrapper: createWrapper() });

    expect(screen.queryByText("Image Entry")).toBeNull();
    expect(screen.getByText("Test Feed")).toBeDefined();
    expect(screen.getByText("1 / 3")).toBeDefined();
  });

  it("点控制条任意位置（含缩略图条）都不会关闭预览", () => {
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, mockMultipleImages);

    render(<Lightbox />, { wrapper: createWrapper() });

    fireEvent.click(screen.getByText("Test Feed"));
    expect(useLightboxStore.getState().isOpen).toBe(true);

    fireEvent.click(screen.getByTestId("lightbox-thumb-strip"));
    expect(useLightboxStore.getState().isOpen).toBe(true);
  });
});

describe("Lightbox 底部缩略图画廊", () => {
  beforeEach(() => {
    mockScrollTo.mockClear();
    useLightboxStore.getState().reset();
  });

  it("多图条目底部显示全部图片缩略图，当前张高亮，点击任意一张直达", () => {
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, mockMultipleImages, 1);

    render(<Lightbox />, { wrapper: createWrapper() });

    const strip = screen.getByTestId("lightbox-thumb-strip");
    expect(strip.querySelectorAll("button")).toHaveLength(3);
    expect(
      screen.getByTestId("lightbox-thumb-1").getAttribute("aria-current"),
    ).toBe("true");
    expect(
      screen.getByTestId("lightbox-thumb-0").getAttribute("aria-current"),
    ).toBeNull();

    fireEvent.click(screen.getByTestId("lightbox-thumb-2"));

    expect(useLightboxStore.getState().currentIndex).toBe(2);
    expect(mockScrollTo).toHaveBeenCalledWith(2);
    expect(
      screen.getByTestId("lightbox-thumb-2").getAttribute("aria-current"),
    ).toBe("true");
  });

  it("单图条目不显示底部缩略图条", () => {
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, [mockImageEntry.thumbnailUrl!]);

    render(<Lightbox />, { wrapper: createWrapper() });

    expect(screen.queryByTestId("lightbox-thumb-strip")).toBeNull();
  });

  it("以 startIndex 打开时，Embla 初始化就落在点击的那张（关闭叠加点第 2 格）", () => {
    capturedEmblaOptions = {};
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, mockMultipleImages, 1);

    render(<Lightbox />, { wrapper: createWrapper() });

    expect(capturedEmblaOptions.startIndex).toBe(1);
  });

  it("组件常驻（先关闭后点开）时，打开瞬间也按新的 currentIndex 初始化 Embla", () => {
    capturedEmblaOptions = {};
    useLightboxStore.getState().reset();

    render(<Lightbox />, { wrapper: createWrapper() });

    act(() => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages, 2);
    });

    expect(capturedEmblaOptions.startIndex).toBe(2);
  });

  it("跨条目切换（本条末张→下一条第 1 张）时显式按新 startIndex 重建 Embla", () => {
    const entryB = {
      ...mockImageEntry,
      id: "entry-b",
      title: "Image Entry B",
    };
    const imagesB = [
      "https://example.com/b1.jpg",
      "https://example.com/b2.jpg",
    ];
    useLightboxStore.getState().open(
      mockImageEntry,
      mockFeed,
      mockMultipleImages,
      2,
      [
        { entry: mockImageEntry, feed: mockFeed, images: mockMultipleImages },
        { entry: entryB, feed: mockFeed, images: imagesB },
      ],
    );

    render(<Lightbox />, { wrapper: createWrapper() });
    mockReInit.mockClear();

    act(() => {
      useLightboxStore.getState().next();
    });

    expect(useLightboxStore.getState().images).toEqual(imagesB);
    expect(mockReInit).toHaveBeenCalledWith({ startIndex: 0 });
    expect(screen.getByTestId("lightbox-thumb-strip").querySelectorAll("button")).toHaveLength(2);
  });

  it("关闭后立刻重开同一条目并点第 2 张：Embla 实例还在时也按新 startIndex 重建", () => {
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, mockMultipleImages, 2);

    render(<Lightbox />, { wrapper: createWrapper() });
    mockReInit.mockClear();

    act(() => {
      useLightboxStore.getState().close();
    });
    act(() => {
      useLightboxStore
        .getState()
        .open(mockImageEntry, mockFeed, mockMultipleImages, 1);
    });

    expect(mockReInit).toHaveBeenCalledWith({ startIndex: 1 });
  });
});

describe("Lightbox 顶部安全区", () => {
  beforeEach(() => {
    useLightboxStore.getState().reset();
  });

  it("图片舞台上方留出按钮位，图片再高也不压右上角按钮、不顶到视口顶", () => {
    useLightboxStore
      .getState()
      .open(mockImageEntry, mockFeed, mockMultipleImages);

    const { container } = render(<Lightbox />, { wrapper: createWrapper() });

    const spacer = container.querySelector(
      "div[aria-hidden].shrink-0",
    ) as HTMLElement | null;
    expect(spacer).not.toBeNull();
    expect(spacer?.className).toContain(
      "h-[calc(4rem+env(safe-area-inset-top,0px))]",
    );
    // 占位紧挨在舞台前面（同一个纵向 flex 容器里）
    expect(spacer?.nextElementSibling).toBe(
      container.querySelector(".safe-area-x"),
    );
  });
});
