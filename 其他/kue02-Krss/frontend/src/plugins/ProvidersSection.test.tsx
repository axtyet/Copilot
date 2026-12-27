import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { ProvidersSection } from "./ProvidersSection";
import type { PluginProvider } from "./types";

const mocks = vi.hoisted(() => ({
  fetchProviders: vi.fn(),
  selectProvider: vi.fn(),
  showToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));
vi.mock("@/stores/toast-store", () => ({ showToast: mocks.showToast }));
vi.mock("./api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./api")>()),
  fetchProviders: mocks.fetchProviders,
  selectProvider: mocks.selectProvider,
}));

function provider(over: Partial<PluginProvider>): PluginProvider {
  return {
    kind: "llm",
    pluginId: "p1",
    id: "openai",
    label: "OpenAI",
    order: 0,
    selected: false,
    ...over,
  };
}

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("ProvidersSection", () => {
  it("无可用 Provider 时展示空态提示", async () => {
    mocks.fetchProviders.mockResolvedValue([]);
    render(<ProvidersSection />);
    await waitFor(() => expect(mocks.fetchProviders).toHaveBeenCalled());
    await waitFor(() =>
      expect(document.querySelector('[data-slot="providers-empty"]')).toBeTruthy(),
    );
    expect(document.querySelector('[data-slot="providers"]')).toBeNull();
  });

  it("按 kind 分组列出可用 Provider", async () => {
    mocks.fetchProviders.mockResolvedValue([
      provider({ id: "openai", label: "OpenAI", selected: true }),
      provider({ id: "claude", label: "Claude", selected: false }),
      provider({ kind: "embedding", pluginId: "p2", id: "bge", label: "BGE" }),
    ]);
    render(<ProvidersSection />);
    await waitFor(() => expect(mocks.fetchProviders).toHaveBeenCalled());

    await waitFor(() => expect(screen.getByText("llm")).toBeTruthy());
    expect(screen.getByText("embedding")).toBeTruthy();
    expect(document.querySelector('[data-slot="providers-empty"]')).toBeNull();
  });
});
