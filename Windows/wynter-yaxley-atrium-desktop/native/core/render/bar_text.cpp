#include "bar_text.h"

#include "ui_font.h"

#include <algorithm>
#include <bit>
#include <cmath>
#include <utility>

namespace atrium {

namespace {
constexpr auto kMaskFormat = D2D1_PIXEL_FORMAT{DXGI_FORMAT_A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED};
}

bool BarText::Prepare(ID2D1DeviceContext* target, UINT width, UINT height)
{
    auto size = canvas_ ? canvas_->GetPixelSize() : D2D1::SizeU();
    if (width <= size.width && height <= size.height)
        return true;
    winrt::com_ptr<IWICImagingFactory> wic;
    winrt::com_ptr<ID2D1Factory> factory;
    target->GetFactory(factory.put());
    winrt::com_ptr<IWICBitmap> pixels;
    winrt::com_ptr<ID2D1RenderTarget> canvas;
    winrt::com_ptr<ID2D1SolidColorBrush> ink;
    const auto props = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE, kMaskFormat, 96, 96);
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(wic.put()))) ||
        FAILED(
            wic->CreateBitmap(std::max(width, size.width), std::max(height, size.height), GUID_WICPixelFormat8bppAlpha, WICBitmapCacheOnLoad, pixels.put())) ||
        FAILED(factory->CreateWicBitmapRenderTarget(pixels.get(), props, canvas.put())) ||
        FAILED(canvas->CreateSolidColorBrush(D2D1::ColorF(1, 1, 1, 1), ink.put())))
        return false;
    canvas->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    pixels_ = std::move(pixels);
    canvas_ = std::move(canvas);
    ink_ = std::move(ink);
    return true;
}

bool BarText::Rasterize(ID2D1DeviceContext* target, std::span<Entry> entries)
{
    // Pack all changed lines (including both clock shadows) into one software draw and one upload.
    float width = 0, height = 0;
    for (auto& e : entries) {
        // DirectWrite does not clip a centred, unwrapped line to its slot.
        DWRITE_OVERHANG_METRICS over{};
        if (FAILED(e.layout->GetOverhangMetrics(&over)))
            return false;
        e.offset = {std::floor(e.fx - over.left * e.sx) - 1, std::floor(e.fy - over.top * e.sy) - 1};
        const float w = std::ceil(e.fx + (e.width + over.right) * e.sx) - e.offset.x + 1;
        const float h = std::ceil(e.fy + (e.height + over.bottom) * e.sy) - e.offset.y + 1;
        if (w <= 0 || w > 1024 || h <= 0 || h > 256)
            return false;
        e.source = D2D1::RectF(0, height, w, height + h);
        width = std::max(width, w);
        height += h;
    }
    // Keep every texel centre exactly representable in normalised coordinates.
    // Otherwise WARP can blend a little of the adjacent texel even at 1:1.
    const UINT bitmapWidth = std::bit_ceil(UINT(width)), bitmapHeight = std::bit_ceil(UINT(height));
    if (!Prepare(target, bitmapWidth, bitmapHeight))
        return false;
    canvas_->BeginDraw();
    canvas_->Clear(D2D1::ColorF(0, 0, 0, 0));
    for (const auto& e : entries) {
        canvas_->SetTransform(D2D1::Matrix3x2F(e.sx, 0, 0, e.sy, e.fx - e.offset.x, e.source.top + e.fy - e.offset.y));
        // DirectWrite adjusts coverage for the ink colour, even on an alpha-only target.
        ink_->SetColor(e.ink);
        canvas_->DrawTextLayout({}, e.layout.get(), ink_.get());
    }
    if (FAILED(canvas_->EndDraw()))
        return false;
    WICRect rect{0, 0, int(bitmapWidth), int(bitmapHeight)};
    winrt::com_ptr<IWICBitmapLock> lock;
    UINT stride = 0, bytes = 0;
    BYTE* data = nullptr;
    const auto props = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_NONE, kMaskFormat);
    // Supply initial data. Updating an existing texture via CopyFromMemory can itself
    // allocate the large staging buffer we avoid by drawing the glyphs offscreen.
    winrt::com_ptr<ID2D1Bitmap1> mask;
    if (FAILED(pixels_->Lock(&rect, WICBitmapLockRead, lock.put())) || FAILED(lock->GetStride(&stride)) || FAILED(lock->GetDataPointer(&bytes, &data)) ||
        FAILED(target->CreateBitmap(D2D1::SizeU(bitmapWidth, bitmapHeight), data, stride, props, mask.put())))
        return false;
    for (auto& e : entries)
        e.mask = mask;
    return true;
}

void BarText::Draw(ID2D1DeviceContext* target, IDWriteFactory* dw, ID2D1SolidColorBrush* brush, std::initializer_list<Line> lines)
{
    D2D1_MATRIX_3X2_F m;
    target->GetTransform(&m);
    auto direct = [&] {
        for (const auto& line : lines) {
            brush->SetColor(line.ink);
            DrawUiText(target, dw, line.text, line.format, line.rect, brush);
        }
    };
    struct Placement {
        const Entry* entry;
        D2D1_POINT_2F origin;
        D2D1_COLOR_F ink;
    };
    constexpr size_t kClockLines = 4;
    if (lines.size() > kClockLines || m._12 != 0 || m._21 != 0 || m._11 <= 0 || m._22 <= 0) {
        direct();
        return;
    }
    std::array<Placement, kClockLines> placements{};
    std::array<Entry, kClockLines> missing;
    size_t count = 0, misses = 0;
    for (const auto& line : lines) {
        if (!line.format || line.text.empty())
            continue;
        // At 96 DPI integer motion and opacity changes reuse the same mask.
        // Fractional motion and zoom require a new raster, never a stretched bitmap.
        const auto& r = line.rect;
        const float x = r.left * m._11 + m._31, y = r.top * m._22 + m._32;
        const float fx = x - std::floor(x), fy = y - std::floor(y);
        const float width = r.right - r.left, height = r.bottom - r.top;
        const auto ink = line.ink;
        const Entry* hit = nullptr;
        winrt::com_ptr<IDWriteTextLayout> layout;
        for (const auto& e : entries_) {
            if (e.format.get() != line.format || e.width != width || e.height != height || e.text != line.text)
                continue;
            if (e.sx == m._11 && e.sy == m._22 && e.fx == fx && e.fy == fy && e.ink.r == ink.r && e.ink.g == ink.g && e.ink.b == ink.b) {
                hit = &e;
                break;
            }
            if (!layout)
                layout = e.layout;
        }
        if (!hit) {
            auto& e = missing[misses++];
            e.sx = m._11;
            e.sy = m._22;
            e.fx = fx;
            e.fy = fy;
            e.width = width;
            e.height = height;
            e.ink = ink;
            e.ink.a = 1;
            e.layout = std::move(layout);
            if (!e.layout && FAILED(UiTextLayout(dw, line.text, line.format, width, height, e.layout.put()))) {
                direct();
                return;
            }
            e.text = line.text;
            e.format.copy_from(line.format);
            hit = &e;
        }
        placements[count++] = {hit, {std::floor(x), std::floor(y)}, ink};
    }
    auto pending = std::span(missing).first(misses);
    if (misses && !Rasterize(target, pending)) {
        direct();
        return;
    }
    const auto aa = target->GetAntialiasMode();
    target->SetTransform(D2D1::Matrix3x2F::Identity());
    target->SetAntialiasMode(D2D1_ANTIALIAS_MODE_ALIASED);
    for (const auto& p : std::span(placements).first(count)) {
        const auto& e = *p.entry;
        const float left = p.origin.x + e.offset.x, top = p.origin.y + e.offset.y;
        const auto dst = D2D1::RectF(left, top, left + e.source.right, top + e.source.bottom - e.source.top);
        brush->SetColor(p.ink);
        target->FillOpacityMask(e.mask.get(), brush, &dst, &e.source);
    }
    target->SetAntialiasMode(aa);
    target->SetTransform(m);
    // Evict only after all placements have used the previous entries.
    for (auto& entry : pending) {
        entries_[next_] = std::move(entry);
        next_ = (next_ + 1) % entries_.size();
    }
}

} // namespace atrium
