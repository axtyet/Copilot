#include "render/window_capture.h"

#include <d3d11_4.h>
#include <dwmapi.h>
#include <dxgi1_3.h>
#include <roapi.h>
#include <windows.foundation.h>
#include <windows.graphics.capture.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>

#include <algorithm>
#include <atomic>
#include <memory>

namespace atrium {

struct WindowCaptureSignal {
    HANDLE event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    std::atomic<bool> active{false};
    WindowCaptureSignal() = default;
    WindowCaptureSignal(const WindowCaptureSignal&) = delete;
    WindowCaptureSignal& operator=(const WindowCaptureSignal&) = delete;
    ~WindowCaptureSignal()
    {
        if (event)
            CloseHandle(event);
    }
};

namespace {

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HStringReference;
namespace wgc = ABI::Windows::Graphics::Capture;
namespace wgd = ABI::Windows::Graphics::DirectX;

bool SetHr(HRESULT hr, HRESULT* hrOut)
{
    if (hrOut)
        *hrOut = hr;
    return SUCCEEDED(hr);
}

void CloseClosable(IUnknown* unk)
{
    if (!unk)
        return;
    ComPtr<ABI::Windows::Foundation::IClosable> closable;
    if (SUCCEEDED(unk->QueryInterface(IID_PPV_ARGS(&closable))) && closable)
        (void)closable->Close();
}

struct CaptureCleanup {
    std::shared_ptr<WindowCaptureSignal> signal;
    ComPtr<wgc::IDirect3D11CaptureFramePool> pool;
    ComPtr<wgc::IGraphicsCaptureSession> session;
    EventRegistrationToken token{};
    bool hasToken = false;

    CaptureCleanup() = default;
    CaptureCleanup(const CaptureCleanup&) = delete;
    CaptureCleanup& operator=(const CaptureCleanup&) = delete;

    ~CaptureCleanup()
    {
        if (signal)
            signal->active.store(false, std::memory_order_release);
        if (pool && hasToken)
            (void)pool->remove_FrameArrived(token);
        CloseClosable(session.Get());
        CloseClosable(pool.Get());
    }
};

void ConfigureSession(wgc::IGraphicsCaptureSession* session)
{
    ComPtr<wgc::IGraphicsCaptureSession2> s2;
    if (SUCCEEDED(session->QueryInterface(IID_PPV_ARGS(&s2))) && s2)
        (void)s2->put_IsCursorCaptureEnabled(FALSE);
    ComPtr<wgc::IGraphicsCaptureSession3> s3;
    if (SUCCEEDED(session->QueryInterface(IID_PPV_ARGS(&s3))) && s3)
        (void)s3->put_IsBorderRequired(FALSE);
}

bool ComputeWindowCrop(HWND window, int maxW, int maxH, int& x, int& y, int& w, int& h)
{
    if (maxW <= 0 || maxH <= 0)
        return false;
    RECT win{}, frame{};
    if (!GetWindowRect(window, &win) || win.right <= win.left || win.bottom <= win.top ||
        FAILED(DwmGetWindowAttribute(window, DWMWA_EXTENDED_FRAME_BOUNDS, &frame, sizeof(frame))) || frame.right <= frame.left || frame.bottom <= frame.top) {
        x = 0;
        y = 0;
        w = maxW;
        h = maxH;
        return true;
    }
    const int left = std::clamp<int>(frame.left - win.left, 0, maxW);
    const int top = std::clamp<int>(frame.top - win.top, 0, maxH);
    const int right = std::clamp<int>(frame.right - win.left, 0, maxW);
    const int bottom = std::clamp<int>(frame.bottom - win.top, 0, maxH);
    if (right <= left || bottom <= top)
        return false;
    x = left;
    y = top;
    w = right - left;
    h = bottom - top;
    return true;
}

} // namespace

void CapturedWindowFrame::Reset()
{
    if (staging_)
        context_->Unmap(staging_.Get(), 0);
    staging_.Reset();
    context_.Reset();
    mapped_ = {};
    width_ = height_ = 0;
}

HRESULT CapturedWindowFrame::Map(ID3D11DeviceContext* context, ID3D11Texture2D* staging)
{
    Reset();
    D3D11_TEXTURE2D_DESC desc{};
    staging->GetDesc(&desc);
    D3D11_MAPPED_SUBRESOURCE mapped{};
    const HRESULT hr = context->Map(staging, 0, D3D11_MAP_READ, 0, &mapped);
    if (FAILED(hr))
        return hr;
    if (mapped.RowPitch < desc.Width * 4 || mapped.RowPitch > INT_MAX) {
        context->Unmap(staging, 0);
        return E_UNEXPECTED;
    }
    context_ = context;
    staging_ = staging;
    mapped_ = mapped;
    width_ = static_cast<int>(desc.Width);
    height_ = static_cast<int>(desc.Height);
    return S_OK;
}

HRESULT CapturedWindowFrame::CopyRegion(ID3D11DeviceContext* context, ID3D11Texture2D* source, const D3D11_BOX& region, ComPtr<ID3D11Texture2D>& slot)
{
    Reset();
    D3D11_TEXTURE2D_DESC src{};
    source->GetDesc(&src);
    const UINT width = region.right - region.left, height = region.bottom - region.top;
    if (slot) {
        D3D11_TEXTURE2D_DESC cached{};
        slot->GetDesc(&cached);
        // Keep small crop changes in the same allocation, but never retain
        // more than 25% spare pixels when switching to a smaller window.
        const uint64_t needed = uint64_t(width) * height;
        if (cached.Width < width || cached.Height < height || cached.Format != src.Format || uint64_t(cached.Width) * cached.Height > needed + needed / 4)
            slot.Reset();
    }
    if (!slot) {
        const D3D11_TEXTURE2D_DESC desc{width, height, 1, 1, src.Format, {1, 0}, D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ, 0};
        ComPtr<ID3D11Device> device;
        context->GetDevice(&device);
        const HRESULT hr = device->CreateTexture2D(&desc, nullptr, &slot);
        if (FAILED(hr))
            return hr;
    }
    context->CopySubresourceRegion(slot.Get(), 0, 0, 0, 0, source, 0, &region);
    const HRESULT hr = Map(context, slot.Get());
    if (SUCCEEDED(hr)) {
        // Only the copied rectangle contains pixels from this frame. Keep the
        // mapped row pitch, which may include padding and unused columns.
        width_ = static_cast<int>(width);
        height_ = static_cast<int>(height);
    }
    return hr;
}

WindowFrameCapturer::~WindowFrameCapturer() { ResetDevice(); }

void WindowFrameCapturer::ReleaseIdleStaging()
{
    if (!staging_)
        return;
    staging_.Reset();
    // Submit deferred releases before trimming this worker's private device.
    // Keep the device ready for the next fallback.
    d3dContext_->Flush();
    ComPtr<IDXGIDevice3> dxgi;
    if (SUCCEEDED(d3dDevice_.As(&dxgi)))
        dxgi->Trim();
}

void WindowFrameCapturer::ResetDevice()
{
    staging_.Reset();
    wgdDevice_.Reset();
    d3dContext_.Reset();
    d3dDevice_.Reset();
}

bool WindowFrameCapturer::CheckDeviceHr(HRESULT hr, HRESULT* hrOut)
{
    if (hrOut)
        *hrOut = hr;
    if (SUCCEEDED(hr))
        return true;
    const bool deviceLost = hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET || hr == DXGI_ERROR_DEVICE_HUNG ||
                            (d3dDevice_ && FAILED(d3dDevice_->GetDeviceRemovedReason()));
    if (deviceLost)
        ResetDevice();
    return false;
}

bool WindowFrameCapturer::EnsureDevice(HRESULT* hrOut)
{
    if (d3dDevice_ && d3dContext_ && wgdDevice_)
        return true;
    ResetDevice();
    HRESULT hr = E_FAIL;
    for (const D3D_DRIVER_TYPE driver : {D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP}) {
        hr = D3D11CreateDevice(nullptr, driver, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION, &d3dDevice_, nullptr, &d3dContext_);
        if (SUCCEEDED(hr))
            break;
    }
    if (!CheckDeviceHr(hr, hrOut))
        return false;
    ComPtr<ID3D11Multithread> multithread;
    if (SUCCEEDED(d3dDevice_.As(&multithread)) && multithread)
        multithread->SetMultithreadProtected(TRUE);
    ComPtr<IDXGIDevice> dxgi;
    if (!CheckDeviceHr(d3dDevice_.As(&dxgi), hrOut)) {
        ResetDevice();
        return false;
    }
    ComPtr<IInspectable> insp;
    if (!CheckDeviceHr(CreateDirect3D11DeviceFromDXGIDevice(dxgi.Get(), &insp), hrOut) || !CheckDeviceHr(insp.As(&wgdDevice_), hrOut)) {
        ResetDevice();
        return false;
    }
    return true;
}

bool WindowFrameCapturer::ReadFrame(wgc::IDirect3D11CaptureFrame* frame, HWND window, CapturedWindowFrame& out, HRESULT* hrOut)
{
    struct FrameCloser {
        IUnknown* unk;
        explicit FrameCloser(IUnknown* u) : unk(u) {}
        FrameCloser(const FrameCloser&) = delete;
        FrameCloser& operator=(const FrameCloser&) = delete;
        ~FrameCloser() { CloseClosable(unk); }
    } closer(frame);

    ComPtr<wgd::Direct3D11::IDirect3DSurface> surface;
    if (!CheckDeviceHr(frame->get_Surface(&surface), hrOut) || !surface)
        return false;
    ABI::Windows::Graphics::SizeInt32 contentSize{};
    if (!CheckDeviceHr(frame->get_ContentSize(&contentSize), hrOut))
        return false;
    ComPtr<::Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess> access;
    if (!CheckDeviceHr(surface.As(&access), hrOut) || !access)
        return false;
    ComPtr<ID3D11Texture2D> srcTex;
    if (!CheckDeviceHr(access->GetInterface(IID_PPV_ARGS(&srcTex)), hrOut) || !srcTex)
        return false;

    D3D11_TEXTURE2D_DESC srcDesc{};
    srcTex->GetDesc(&srcDesc);
    const int maxW = std::min<int>(contentSize.Width, static_cast<int>(srcDesc.Width));
    const int maxH = std::min<int>(contentSize.Height, static_cast<int>(srcDesc.Height));
    int cropX = 0, cropY = 0, cropW = 0, cropH = 0;
    if (!ComputeWindowCrop(window, maxW, maxH, cropX, cropY, cropW, cropH))
        return SetHr(E_FAIL, hrOut);

    const D3D11_BOX box{UINT(cropX), UINT(cropY), 0, UINT(cropX + cropW), UINT(cropY + cropH), 1};
    return CheckDeviceHr(out.CopyRegion(d3dContext_.Get(), srcTex.Get(), box, staging_), hrOut);
}

bool WindowFrameCapturer::Capture(HWND window, HANDLE stopEvent, DWORD timeoutMs, CapturedWindowFrame& out, HRESULT* hrOut)
{
    out.Reset();
    if (hrOut)
        *hrOut = S_OK;
    if (!IsWindow(window) || IsIconic(window) || !IsWindowVisible(window))
        return SetHr(E_INVALIDARG, hrOut);
    if (!EnsureDevice(hrOut))
        return false;

    ComPtr<IGraphicsCaptureItemInterop> interop;
    HRESULT hr = RoGetActivationFactory(HStringReference(RuntimeClass_Windows_Graphics_Capture_GraphicsCaptureItem).Get(), IID_PPV_ARGS(&interop));
    if (!CheckDeviceHr(hr, hrOut))
        return false;
    ComPtr<wgc::IGraphicsCaptureItem> item;
    if (!CheckDeviceHr(interop->CreateForWindow(window, IID_PPV_ARGS(&item)), hrOut) || !item)
        return false;

    ABI::Windows::Graphics::SizeInt32 size{};
    if (!CheckDeviceHr(item->get_Size(&size), hrOut))
        return false;
    if (size.Width <= 0 || size.Height <= 0 || size.Width > 16384 || size.Height > 16384)
        return SetHr(E_INVALIDARG, hrOut);

    ComPtr<wgc::IDirect3D11CaptureFramePoolStatics2> poolStatics;
    hr = RoGetActivationFactory(HStringReference(RuntimeClass_Windows_Graphics_Capture_Direct3D11CaptureFramePool).Get(), IID_PPV_ARGS(&poolStatics));
    if (!CheckDeviceHr(hr, hrOut))
        return false;

    CaptureCleanup cleanup;
    hr = poolStatics->CreateFreeThreaded(wgdDevice_.Get(), wgd::DirectXPixelFormat_B8G8R8A8UIntNormalized, 1, size, &cleanup.pool);
    if (!CheckDeviceHr(hr, hrOut) || !cleanup.pool)
        return false;

    auto signal = std::make_shared<WindowCaptureSignal>();
    if (!signal->event)
        return SetHr(HRESULT_FROM_WIN32(GetLastError()), hrOut);
    signal->active.store(true, std::memory_order_release);
    cleanup.signal = signal;

    // CreateFreeThreaded delivers FrameArrived on its own thread and requires an agile handler.
    using FrameHandler = ABI::Windows::Foundation::ITypedEventHandler<wgc::Direct3D11CaptureFramePool*, IInspectable*>;
    using AgileHandler = Microsoft::WRL::Implements<Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>, FrameHandler, Microsoft::WRL::FtmBase>;
    auto handler = Callback<AgileHandler>([sig = signal](wgc::IDirect3D11CaptureFramePool*, IInspectable*) -> HRESULT {
        if (sig->active.load(std::memory_order_acquire) && sig->event)
            SetEvent(sig->event);
        return S_OK;
    });
    if (!handler)
        return SetHr(E_OUTOFMEMORY, hrOut);
    if (!CheckDeviceHr(cleanup.pool->add_FrameArrived(handler.Get(), &cleanup.token), hrOut))
        return false;
    cleanup.hasToken = true;

    if (!CheckDeviceHr(cleanup.pool->CreateCaptureSession(item.Get(), &cleanup.session), hrOut) || !cleanup.session)
        return false;
    ConfigureSession(cleanup.session.Get());
    if (!CheckDeviceHr(cleanup.session->StartCapture(), hrOut))
        return false;

    HANDLE handles[2] = {signal->event, stopEvent};
    const DWORD wait = WaitForMultipleObjects(stopEvent ? 2 : 1, handles, FALSE, timeoutMs);
    if (wait != WAIT_OBJECT_0 || (stopEvent && WaitForSingleObject(stopEvent, 0) == WAIT_OBJECT_0))
        return SetHr(wait == WAIT_TIMEOUT ? HRESULT_FROM_WIN32(ERROR_TIMEOUT) : E_ABORT, hrOut);

    ComPtr<wgc::IDirect3D11CaptureFrame> frame;
    hr = cleanup.pool->TryGetNextFrame(&frame);
    if (!CheckDeviceHr(hr, hrOut))
        return false;
    if (!frame)
        return SetHr(E_FAIL, hrOut);
    return ReadFrame(frame.Get(), window, out, hrOut);
}

} // namespace atrium
