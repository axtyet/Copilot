// Rasterizes the taskbar clock and count badges into small, reusable coverage masks.
#pragma once

#include <d2d1_1.h>
#include <dwrite.h>
#include <wincodec.h>
#include <winrt/base.h>

#include <array>
#include <initializer_list>
#include <span>
#include <string>

namespace atrium {

// One BarPainter, one D2D device. The clock and count badges need only small grayscale
// masks, whereas the first DrawText on some GPUs commits a 64 MiB driver allocation.
class BarText {
public:
    struct Line {
        const std::wstring& text;
        IDWriteTextFormat* format;
        D2D1_RECT_F rect;
        D2D1_COLOR_F ink;
    };

    void Draw(ID2D1DeviceContext* target, IDWriteFactory* dw, const std::wstring& text, IDWriteTextFormat* format, D2D1_RECT_F rect,
              ID2D1SolidColorBrush* brush)
    {
        Draw(target, dw, brush, {{text, format, rect, brush->GetColor()}});
    }
    void Draw(ID2D1DeviceContext* target, IDWriteFactory* dw, ID2D1SolidColorBrush* brush, std::initializer_list<Line> lines);

private:
    struct Entry {
        std::wstring text;
        winrt::com_ptr<IDWriteTextFormat> format;
        winrt::com_ptr<IDWriteTextLayout> layout;
        float width = 0, height = 0;
        float sx = 0, sy = 0, fx = 0, fy = 0;
        D2D1_COLOR_F ink{};
        D2D1_POINT_2F offset{};
        D2D1_RECT_F source{};
        winrt::com_ptr<ID2D1Bitmap1> mask;
    };

    bool Prepare(ID2D1DeviceContext* target, UINT width, UINT height);
    bool Rasterize(ID2D1DeviceContext* target, std::span<Entry> entries);

    winrt::com_ptr<IWICBitmap> pixels_;
    winrt::com_ptr<ID2D1RenderTarget> canvas_;
    winrt::com_ptr<ID2D1SolidColorBrush> ink_;
    std::array<Entry, 16> entries_;
    size_t next_ = 0;
};

} // namespace atrium
