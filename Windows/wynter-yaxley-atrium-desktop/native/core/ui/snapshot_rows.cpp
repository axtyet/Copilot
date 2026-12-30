#include "ui/snapshot_rows.h"

#include <algorithm>
#include <cstring>

namespace atrium {

namespace {
constexpr size_t kSpan = 64 * 4; // 64 BGRA pixels

void StoreSpans(const IconImage& image, const std::vector<uint32_t>& offsets, uint8_t* dst)
{
    const size_t pitch = size_t(image.width) * 4;
    size_t next = 0, index = 0;
    for (int y = 0; y < image.height; ++y) {
        const uint8_t* row = image.Data() + y * pitch;
        for (size_t x = 0; x < pitch; x += kSpan) {
            if (offsets[index++] != next)
                continue; // A reused span already points to an earlier payload.
            const size_t n = std::min(kSpan, pitch - x);
            std::memcpy(dst + next, row + x, n);
            next += n;
        }
    }
}
} // namespace

std::shared_ptr<const SnapshotRows> SnapshotRows::Pack(const IconImage& image)
{
    if (image.Empty() || image.width <= 0 || image.height <= 0 || image.ByteSize() > UINT32_MAX)
        return {};
    const size_t pitch = size_t(image.width) * 4, count = (pitch + kSpan - 1) / kSpan;
    auto out = std::make_shared<SnapshotRows>();
    out->width_ = image.width;
    out->height_ = image.height;
    out->offsets_.resize(count * image.height);
    // Count before allocating the payload. A photograph can have no matches.
    size_t bytes = 0, index = 0;
    for (int y = 0; y < image.height; ++y) {
        const uint8_t* row = image.Data() + y * pitch;
        for (size_t x = 0; x < pitch; x += kSpan, ++index) {
            const size_t n = std::min(kSpan, pitch - x);
            if (y && std::memcmp(row + x, row + x - pitch, n) == 0) {
                out->offsets_[index] = out->offsets_[index - count];
            } else {
                out->offsets_[index] = uint32_t(bytes);
                bytes += n;
            }
        }
        if (bytes + out->offsets_.size() * sizeof(uint32_t) > out->ImageBytes() * 3 / 4)
            return {};
    }
    out->pixels_ = std::make_unique_for_overwrite<uint8_t[]>(bytes);
    StoreSpans(image, out->offsets_, out->pixels_.get());
    return out;
}

void SnapshotRows::CopyTo(uint8_t* dst, size_t pitch) const
{
    const size_t row = size_t(width_) * 4;
    size_t i = 0;
    for (int y = 0; y < height_; ++y, dst += pitch) {
        size_t x = 0;
        for (; x + kSpan <= row; x += kSpan)
            std::memcpy(dst + x, pixels_.get() + offsets_[i++], kSpan);
        if (x < row)
            std::memcpy(dst + x, pixels_.get() + offsets_[i++], row - x);
    }
}

IconImage SnapshotRows::Expand() const
{
    std::vector<uint8_t> pixels(ImageBytes());
    CopyTo(pixels.data(), size_t(width_) * 4);
    return {width_, height_, std::move(pixels)};
}

winrt::com_ptr<ID2D1Bitmap> SnapshotRows::Upload(ID3D11Device* device, ID2D1DeviceContext* canvas) const
{
    if (!device)
        return {}; // offscreen canvases may have only a D2D context
    // Expand straight into the WARP texture on a cache miss. No intermediate
    // full-screen allocation or extra copy on the first frame of the flight.
    const D3D11_TEXTURE2D_DESC desc{
        UINT(width_), UINT(height_), 1, 1, DXGI_FORMAT_B8G8R8A8_UNORM, {1, 0}, D3D11_USAGE_DYNAMIC, D3D11_BIND_SHADER_RESOURCE, D3D11_CPU_ACCESS_WRITE, 0};
    winrt::com_ptr<ID3D11Texture2D> texture;
    if (FAILED(device->CreateTexture2D(&desc, nullptr, texture.put())))
        return {};
    winrt::com_ptr<ID3D11DeviceContext> context;
    device->GetImmediateContext(context.put());
    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (FAILED(context->Map(texture.get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped)))
        return {};
    CopyTo(static_cast<uint8_t*>(mapped.pData), mapped.RowPitch);
    context->Unmap(texture.get(), 0);
    const auto surface = texture.try_as<IDXGISurface>();
    const auto props = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_NONE, D2D1::PixelFormat(desc.Format, D2D1_ALPHA_MODE_PREMULTIPLIED));
    winrt::com_ptr<ID2D1Bitmap1> bitmap;
    if (!surface || FAILED(canvas->CreateBitmapFromDxgiSurface(surface.get(), &props, bitmap.put())))
        return {};
    return bitmap;
}

} // namespace atrium
