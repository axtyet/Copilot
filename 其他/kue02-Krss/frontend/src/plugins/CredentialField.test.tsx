import { describe, it, expect, vi, afterEach } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { CredentialField } from "./CredentialField";

afterEach(cleanup);

describe("CredentialField（凭证输入框）", () => {
  it("默认渲染单行密码框，不出现 textarea", () => {
    const { container } = render(
      <CredentialField label="Cookie" value="secret" onChange={() => {}} />,
    );
    const input = container.querySelector('input[type="password"]') as HTMLInputElement | null;
    expect(input).toBeTruthy();
    expect(input?.value).toBe("secret");
    expect(container.querySelector("textarea")).toBeNull();
  });

  it("multiline 渲染 textarea，rows 生效且值原样展示", () => {
    const { container } = render(
      <CredentialField label="Cookie" value={"a=1\nb=2"} onChange={() => {}} multiline rows={5} />,
    );
    const textarea = container.querySelector("textarea") as HTMLTextAreaElement | null;
    expect(textarea).toBeTruthy();
    expect(textarea?.rows).toBe(5);
    expect(textarea?.value).toBe("a=1\nb=2");
    expect(container.querySelector('input[type="password"]')).toBeNull();
  });

  it("输入触发 onChange（单行）", () => {
    const onChange = vi.fn();
    render(<CredentialField label="密钥" value="" onChange={onChange} />);
    fireEvent.change(screen.getByLabelText("密钥"), { target: { value: "v" } });
    expect(onChange).toHaveBeenCalledWith("v");
  });

  it("输入触发 onChange（多行）", () => {
    const onChange = vi.fn();
    render(<CredentialField label="Cookie" value="" onChange={onChange} multiline />);
    fireEvent.change(screen.getByLabelText("Cookie"), { target: { value: "x=1" } });
    expect(onChange).toHaveBeenCalledWith("x=1");
  });

  it("invalid 时 aria-invalid 与 destructive 边框", () => {
    const { container } = render(
      <CredentialField label="Cookie" value="" onChange={() => {}} invalid />,
    );
    const el = container.querySelector("input") as HTMLInputElement;
    expect(el.getAttribute("aria-invalid")).toBe("true");
    expect(el.className).toContain("border-destructive");
  });
});
