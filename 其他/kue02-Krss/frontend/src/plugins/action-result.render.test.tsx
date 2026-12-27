import { describe, it, expect, vi, afterEach } from "vitest";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { ActionResultView } from "./action-result";

vi.mock("react-i18next", () => {
  const t = (key: string) => key;
  return { useTranslation: () => ({ t }) };
});
vi.mock("@/stores/toast-store", () => ({ showToast: vi.fn() }));
vi.mock("./api", () => ({
  invokePluginAction: vi.fn(async () => ({
    payload: { status: "risk_control", redirect: "javascript:alert(1)" },
  })),
  savePluginCredential: vi.fn(),
}));

afterEach(cleanup);

describe("PreviewResult 渲染（§4.2）", () => {
  it("第二列在没有 before/after/value 时回退到 detail，且不丢", () => {
    render(
      <ActionResultView
        plugin="rsshub"
        response={{
          kind: "preview",
          title: "预览",
          rows: [
            {
              label: "订阅",
              detail: "https://rsshub.example.com/a → https://rsshub2.example.com/a",
            },
          ],
        }}
      />,
    );
    expect(
      screen.getByText("https://rsshub.example.com/a → https://rsshub2.example.com/a"),
    ).toBeTruthy();
  });
});

describe("qr 结果的 URL 白名单（K0 收口）", () => {
  it("二维码图片不是宿主相对路径 / data:image 时不渲染 <img>", () => {
    const { container } = render(
      <ActionResultView
        plugin="rsshub"
        response={{
          kind: "qr",
          image: "javascript:alert(1)",
          poll: { actionId: "", intervalMs: 1000 },
        }}
      />,
    );
    expect(container.querySelector("img")).toBeNull();
  });

  it("轮询回来的 redirect 是脚本协议时不渲染链接", async () => {
    render(
      <ActionResultView
        plugin="rsshub"
        response={{
          kind: "qr",
          image: "data:image/png;base64,AAAA",
          poll: { actionId: "login.poll", intervalMs: 1000 },
        }}
      />,
    );
    await waitFor(
      () => expect(screen.getByText("plugins.schema_qr_risk_control")).toBeTruthy(),
      { timeout: 4000 },
    );
    expect(screen.queryByRole("link")).toBeNull();
  });
});
