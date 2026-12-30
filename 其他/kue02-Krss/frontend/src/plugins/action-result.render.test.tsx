import { describe, it, expect, vi, afterEach } from "vitest";
import { cleanup, render, screen, waitFor, fireEvent } from "@testing-library/react";
import { ActionResultView } from "./action-result";

const { copyToClipboardMock } = vi.hoisted(() => ({
  copyToClipboardMock: vi.fn(),
}));

vi.mock("react-i18next", () => {
  const t = (key: string) => key;
  return { useTranslation: () => ({ t }) };
});
vi.mock("@/stores/toast-store", () => ({
  showToast: vi.fn(),
  copyToClipboard: copyToClipboardMock,
}));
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

describe("dialog 结果的复制按钮", () => {
  it("带 copy 时渲染复制按钮，点击把 copy 值交给剪贴板", () => {
    copyToClipboardMock.mockClear();
    render(
      <ActionResultView
        plugin="share-links"
        response={{
          kind: "dialog",
          title: "只读链接",
          body: "可复制给外部阅读器",
          copy: "https://e.x/share/abc",
        }}
      />,
    );

    const button = screen.getByText("actions.copy");
    expect(button).toBeTruthy();
    fireEvent.click(button);

    expect(copyToClipboardMock).toHaveBeenCalledWith(
      "https://e.x/share/abc",
      "actions.copy",
      "actions.copy_failed",
    );
  });

  it("不带 copy 时不渲染复制按钮", () => {
    render(
      <ActionResultView
        plugin="share-links"
        response={{ kind: "dialog", title: "提示", body: "正文" }}
      />,
    );
    expect(screen.queryByText("actions.copy")).toBeNull();
  });
});
