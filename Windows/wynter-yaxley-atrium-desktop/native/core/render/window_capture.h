// Single-frame Windows.Graphics.Capture fallback for window snapshots.
#pragma once

#include <windows.h>
#include <d3d11.h>
#include <windows.graphics.directx.direct3d11.h>
#include <wrl/client.h>

#include <cstdint>

namespace ABI::Windows::Graphics::Capture { // NOLINT(readability-identifier-naming): Windows SDK ABI namespace
struct IDirect3D11CaptureFrame;
}

namespace atrium {

// Keep the independent staging texture mapped only while building the pictures.
// The WGC frame and session can close before the CPU starts processing pixels.
class CapturedWindowFrame {
public:
    CapturedWindowFrame() = default;
    ~CapturedWindowFrame() { Reset(); }
    CapturedWindowFrame(const CapturedWindowFrame&) = delete;
    CapturedWindowFrame& operator=(const CapturedWindowFrame&) = delete;

    void Reset();
    HRESULT Map(ID3D11DeviceContext* context, ID3D11Texture2D* staging);
    // The snapshot worker owns one staging slot per device. Finish reading this
    // frame before passing the slot to a different frame.
    HRESULT CopyRegion(ID3D11DeviceContext* context, ID3D11Texture2D* source, const D3D11_BOX& region, Microsoft::WRL::ComPtr<ID3D11Texture2D>& slot);
    int Width() const { return width_; }
    int Height() const { return height_; }
    int Stride() const { return static_cast<int>(mapped_.RowPitch); }
    const uint8_t* Data() const { return static_cast<const uint8_t*>(mapped_.pData); }

private:
    Microsoft::WRL::ComPtr<ID3D11DeviceContext> context_;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> staging_;
    D3D11_MAPPED_SUBRESOURCE mapped_{};
    int width_ = 0, height_ = 0;
};

// Single-threaded Windows.Graphics.Capture helper for GPU-composited windows when PrintWindow
// fails or returns blank. Lazily initializes D3D11 on first Capture() call.
class WindowFrameCapturer {
public:
    WindowFrameCapturer() = default;
    ~WindowFrameCapturer();
    WindowFrameCapturer(const WindowFrameCapturer&) = delete;
    WindowFrameCapturer& operator=(const WindowFrameCapturer&) = delete;

    bool Capture(HWND window, HANDLE stopEvent, DWORD timeoutMs, CapturedWindowFrame& out, HRESULT* hrOut = nullptr);
    bool HasStaging() const { return staging_ != nullptr; }
    void ReleaseIdleStaging();

private:
    bool EnsureDevice(HRESULT* hrOut);
    void ResetDevice();
    bool CheckDeviceHr(HRESULT hr, HRESULT* hrOut);
    bool ReadFrame(ABI::Windows::Graphics::Capture::IDirect3D11CaptureFrame* frame, HWND window, CapturedWindowFrame& out, HRESULT* hrOut);

    Microsoft::WRL::ComPtr<ID3D11Device> d3dDevice_;
    Microsoft::WRL::ComPtr<ID3D11DeviceContext> d3dContext_;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> staging_;
    Microsoft::WRL::ComPtr<ABI::Windows::Graphics::DirectX::Direct3D11::IDirect3DDevice> wgdDevice_;
};

} // namespace atrium
