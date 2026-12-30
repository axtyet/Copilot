// Stage Manager keeps several full-size pictures for restore animations. Reuse
// equal spans in adjacent rows, including alpha, without changing the sampling grid.
#pragma once

#include "icon_image.h"

#include <d2d1_1.h>
#include <d3d11.h>
#include <winrt/base.h>

namespace atrium {

class SnapshotRows {
public:
    // Returns null for detailed pictures where the original bitmap is preferable.
    static std::shared_ptr<const SnapshotRows> Pack(const IconImage& image);
    IconImage Expand() const;
    winrt::com_ptr<ID2D1Bitmap> Upload(ID3D11Device* device, ID2D1DeviceContext* canvas) const;
    size_t ImageBytes() const { return size_t(width_) * height_ * 4; }

private:
    void CopyTo(uint8_t* dst, size_t pitch) const;
    int width_ = 0, height_ = 0;
    std::vector<uint32_t> offsets_;
    std::unique_ptr<uint8_t[]> pixels_;
};

} // namespace atrium
