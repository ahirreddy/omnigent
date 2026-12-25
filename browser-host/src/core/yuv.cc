#include "core/yuv.h"

#include <algorithm>

namespace rb {

namespace {

// BT.709 limited range, coefficients scaled by 256.
constexpr int kYr = 47, kYg = 157, kYb = 16;
constexpr int kUr = -26, kUg = -87, kUb = 113;
constexpr int kVr = 112, kVg = -102, kVb = -10;

inline uint8_t Clamp(int value) { return static_cast<uint8_t>(std::clamp(value, 0, 255)); }
inline uint8_t Luma(const uint8_t* p) {
  return static_cast<uint8_t>(((kYr * p[2] + kYg * p[1] + kYb * p[0] + 128) >> 8) + 16);
}
inline void WriteBlock2x2(const uint8_t* p00, const uint8_t* p01, const uint8_t* p10,
                          const uint8_t* p11, uint8_t* y0, uint8_t* y1, uint8_t* u, uint8_t* v) {
  y0[0] = Luma(p00);
  y0[1] = Luma(p01);
  y1[0] = Luma(p10);
  y1[1] = Luma(p11);
  const int r = p00[2] + p01[2] + p10[2] + p11[2];
  const int g = p00[1] + p01[1] + p10[1] + p11[1];
  const int b = p00[0] + p01[0] + p10[0] + p11[0];
  *u = static_cast<uint8_t>(((kUr * r + kUg * g + kUb * b + 512) >> 10) + 128);
  *v = static_cast<uint8_t>(((kVr * r + kVg * g + kVb * b + 512) >> 10) + 128);
}

}  // namespace

void I420Frame::Resize(int width, int height) {
  width_ = (width + 1) & ~1;
  height_ = (height + 1) & ~1;
  const size_t luma = static_cast<size_t>(width_) * height_;
  data_.assign(luma + luma / 2, 0);
  std::fill(data_.begin() + static_cast<std::ptrdiff_t>(luma), data_.end(), 128);
}

void ConvertBgraToI420(const uint8_t* bgra, int stride, int width, int height, PixelRect rect,
                       I420Frame* frame) {
  rect = rect.AlignedToEven({0, 0, frame->width(), frame->height()});
  if (rect.empty() || width <= 0 || height <= 0) return;
  const int fw = frame->width(), cw = fw / 2;
  uint8_t *yp = frame->y(), *up = frame->u(), *vp = frame->v();
  for (int row = rect.y; row < rect.bottom(); row += 2) {
    const uint8_t* line0 = bgra + static_cast<size_t>(std::min(row, height - 1)) * stride;
    const uint8_t* line1 = bgra + static_cast<size_t>(std::min(row + 1, height - 1)) * stride;
    uint8_t* y0 = yp + static_cast<size_t>(row) * fw;
    uint8_t* y1 = y0 + fw;
    uint8_t* u = up + static_cast<size_t>(row / 2) * cw;
    uint8_t* v = vp + static_cast<size_t>(row / 2) * cw;
    const int fast_end = std::min(rect.right(), width & ~1);
    int col = rect.x;
    for (; col < fast_end; col += 2) {
      WriteBlock2x2(line0 + col * 4, line0 + (col + 1) * 4, line1 + col * 4, line1 + (col + 1) * 4,
                    y0 + col, y1 + col, u + col / 2, v + col / 2);
    }
    for (; col < rect.right(); col += 2) {
      const int c0 = std::min(col, width - 1), c1 = std::min(col + 1, width - 1);
      WriteBlock2x2(line0 + c0 * 4, line0 + c1 * 4, line1 + c0 * 4, line1 + c1 * 4, y0 + col,
                    y1 + col, u + col / 2, v + col / 2);
    }
  }
}

void I420PixelToRgb(const I420Frame& frame, int x, int y, uint8_t rgb[3]) {
  const int luma = frame.y()[static_cast<size_t>(y) * frame.width() + x] - 16;
  const size_t ci = static_cast<size_t>(y / 2) * (frame.width() / 2) + x / 2;
  const int cb = frame.u()[ci] - 128, cr = frame.v()[ci] - 128;
  rgb[0] = Clamp((298 * luma + 459 * cr + 128) >> 8);
  rgb[1] = Clamp((298 * luma - 55 * cb - 136 * cr + 128) >> 8);
  rgb[2] = Clamp((298 * luma + 541 * cb + 128) >> 8);
}

}  // namespace rb
