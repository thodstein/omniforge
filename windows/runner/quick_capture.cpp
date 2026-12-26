#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#ifndef WINVER
#define WINVER 0x0A00
#endif

#include "quick_capture.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cstring>
#include <functional>
#include <limits>
#include <string>
#include <utility>
#include <vector>

#include "utils.h"

#ifndef MOD_NOREPEAT
#define MOD_NOREPEAT 0x4000
#endif

#ifndef WM_CLIPBOARDUPDATE
#define WM_CLIPBOARDUPDATE 0x031D
#endif

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr UINT kScreenHotkeyId = 1;
constexpr UINT kClipboardHotkeyId = 2;
constexpr UINT kAllowedModifiers =
    MOD_ALT | MOD_CONTROL | MOD_SHIFT | MOD_WIN | MOD_NOREPEAT;
constexpr int64_t kVkF12 = 0x7B;
constexpr wchar_t kOverlayClassName[] = L"OmniForgeQuickCaptureOverlay";
constexpr UINT kMsgCancelCapture = WM_APP + 0x51;
constexpr int kMinSelectionSize = 4;
constexpr int kFrameThickness = 2;
constexpr int kDimPercent = 35;
constexpr int kMaxCaptureDimension = 32768;
constexpr int64_t kMaxImagePixels = 67108864; // 8192 x 8192
constexpr uint8_t kFrameBlue = 0xFF;
constexpr uint8_t kFrameGreen = 0xAE;
constexpr uint8_t kFrameRed = 0x00;
constexpr int kClipboardOpenAttempts = 15;
constexpr DWORD kClipboardRetryDelayMs = 10;

EncodableValue MakeString(const char *value) {
  return EncodableValue(std::string(value));
}

EncodableValue MakeInt(int64_t value) {
  if (value >= std::numeric_limits<int32_t>::min() &&
      value <= std::numeric_limits<int32_t>::max()) {
    return EncodableValue(static_cast<int32_t>(value));
  }
  return EncodableValue(value);
}

const EncodableValue *FindValue(const EncodableMap &map, const char *key) {
  const auto it = map.find(EncodableValue(std::string(key)));
  if (it == map.end()) {
    return nullptr;
  }
  return &it->second;
}

bool TryGetInt(const EncodableValue &value, int64_t *out) {
  if (const auto *value32 = std::get_if<int32_t>(&value)) {
    *out = static_cast<int64_t>(*value32);
    return true;
  }
  if (const auto *value64 = std::get_if<int64_t>(&value)) {
    *out = *value64;
    return true;
  }
  return false;
}

std::string Utf8FromWideBounded(const wchar_t *text, size_t max_chars) {
  if (text == nullptr || max_chars == 0) {
    return std::string();
  }
  const size_t length = wcsnlen(text, max_chars);
  if (length == 0 ||
      length > static_cast<size_t>(std::numeric_limits<int>::max())) {
    return std::string();
  }
  const int source_length = static_cast<int>(length);
  UINT flags = WC_ERR_INVALID_CHARS;
  int target_length = WideCharToMultiByte(CP_UTF8, flags, text, source_length,
                                          nullptr, 0, nullptr, nullptr);
  if (target_length <= 0) {
    flags = 0;
    target_length = WideCharToMultiByte(CP_UTF8, flags, text, source_length,
                                        nullptr, 0, nullptr, nullptr);
    if (target_length <= 0) {
      return std::string();
    }
  }
  std::string result(static_cast<size_t>(target_length), '\0');
  const int converted =
      WideCharToMultiByte(CP_UTF8, flags, text, source_length, result.data(),
                          target_length, nullptr, nullptr);
  if (converted <= 0) {
    return std::string();
  }
  result.resize(static_cast<size_t>(converted));
  return result;
}

std::string FormatWin32Error(DWORD error) {
  if (error == 0) {
    return "неизвестная ошибка";
  }
  wchar_t *buffer = nullptr;
  const DWORD length = FormatMessageW(
      FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
          FORMAT_MESSAGE_IGNORE_INSERTS,
      nullptr, error, MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT),
      reinterpret_cast<wchar_t *>(&buffer), 0, nullptr);
  std::string message;
  if (length > 0 && buffer != nullptr) {
    message = Utf8FromUtf16(buffer);
    while (!message.empty() &&
           (message.back() == '\r' || message.back() == '\n' ||
            message.back() == ' ' || message.back() == '\t' ||
            message.back() == '.')) {
      message.pop_back();
    }
  }
  if (buffer != nullptr) {
    LocalFree(buffer);
  }
  if (message.empty()) {
    return "код ошибки " + std::to_string(error);
  }
  return message + " (код " + std::to_string(error) + ")";
}

struct ScopedReleaseDC {
  explicit ScopedReleaseDC(HDC dc) : dc(dc) {}
  ~ScopedReleaseDC() {
    if (dc != nullptr) {
      ReleaseDC(nullptr, dc);
    }
  }
  HDC dc;
};

struct ScopedDC {
  explicit ScopedDC(HDC dc) : dc(dc) {}
  ~ScopedDC() {
    if (dc != nullptr) {
      DeleteDC(dc);
    }
  }
  HDC dc;
};

struct ScopedGdiObject {
  explicit ScopedGdiObject(HGDIOBJ object) : object(object) {}
  ~ScopedGdiObject() {
    if (object != nullptr) {
      DeleteObject(object);
    }
  }
  HGDIOBJ object;
};

struct ScopedSelectObject {
  ScopedSelectObject(HDC dc, HGDIOBJ previous) : dc(dc), previous(previous) {}
  ~ScopedSelectObject() {
    if (dc != nullptr && previous != nullptr) {
      SelectObject(dc, previous);
    }
  }
  HDC dc;
  HGDIOBJ previous;
};

struct ScopedClipboard {
  bool opened = false;
  ~ScopedClipboard() {
    if (opened) {
      CloseClipboard();
    }
  }
};

struct ScopedGlobalLock {
  ScopedGlobalLock(HGLOBAL handle, void *pointer)
      : handle(handle), pointer(pointer) {}
  ~ScopedGlobalLock() {
    if (pointer != nullptr) {
      GlobalUnlock(handle);
    }
  }
  HGLOBAL handle;
  void *pointer;
};

struct ScopeExit {
  explicit ScopeExit(std::function<void()> fn) : fn(std::move(fn)) {}
  ~ScopeExit() {
    if (fn) {
      fn();
    }
  }
  std::function<void()> fn;
};

uint16_t ReadLe16(const uint8_t *data) {
  return static_cast<uint16_t>(static_cast<uint32_t>(data[0]) |
                               (static_cast<uint32_t>(data[1]) << 8));
}

uint32_t ReadLe32(const uint8_t *data) {
  return static_cast<uint32_t>(data[0]) |
         (static_cast<uint32_t>(data[1]) << 8) |
         (static_cast<uint32_t>(data[2]) << 16) |
         (static_cast<uint32_t>(data[3]) << 24);
}

void WriteLe16(uint8_t *data, uint16_t value) {
  data[0] = static_cast<uint8_t>(value & 0xFFu);
  data[1] = static_cast<uint8_t>((value >> 8) & 0xFFu);
}

void WriteLe32(uint8_t *data, uint32_t value) {
  data[0] = static_cast<uint8_t>(value & 0xFFu);
  data[1] = static_cast<uint8_t>((value >> 8) & 0xFFu);
  data[2] = static_cast<uint8_t>((value >> 16) & 0xFFu);
  data[3] = static_cast<uint8_t>((value >> 24) & 0xFFu);
}

void WriteBmp24Header(uint8_t *header, int width, int height,
                      uint32_t pixel_bytes, uint32_t file_size) {
  header[0] = 'B';
  header[1] = 'M';
  WriteLe32(header + 2, file_size);
  WriteLe16(header + 6, 0);
  WriteLe16(header + 8, 0);
  WriteLe32(header + 10, 54);
  WriteLe32(header + 14, 40);
  WriteLe32(header + 18, static_cast<uint32_t>(width));
  WriteLe32(header + 22, static_cast<uint32_t>(height));
  WriteLe16(header + 26, 1);
  WriteLe16(header + 28, 24);
  WriteLe32(header + 30, BI_RGB);
  WriteLe32(header + 34, pixel_bytes);
  WriteLe32(header + 38, 0);
  WriteLe32(header + 42, 0);
  WriteLe32(header + 46, 0);
  WriteLe32(header + 50, 0);
}

// Кодирует область 32-битного BGRA-снимка (top-down) в 24-битный BMP-файл:
// bottom-up строки BGR, каждая строка выровнена до 4 байт, 'BM' в начале.
bool EncodeBgraToBmp24(const uint8_t *pixels, int full_width, int full_height,
                       const RECT &rect, std::vector<uint8_t> *out) {
  if (pixels == nullptr || out == nullptr) {
    return false;
  }
  const int width = static_cast<int>(rect.right - rect.left);
  const int height = static_cast<int>(rect.bottom - rect.top);
  if (width <= 0 || height <= 0 || rect.left < 0 || rect.top < 0 ||
      rect.right > full_width || rect.bottom > full_height) {
    return false;
  }
  const int64_t row_stride = ((static_cast<int64_t>(width) * 3 + 3) / 4) * 4;
  const int64_t pixel_bytes = row_stride * static_cast<int64_t>(height);
  const int64_t file_size = 54 + pixel_bytes;
  if (file_size > static_cast<int64_t>(std::numeric_limits<uint32_t>::max()) ||
      file_size > static_cast<int64_t>(std::numeric_limits<size_t>::max())) {
    return false;
  }
  out->assign(static_cast<size_t>(file_size), 0);
  WriteBmp24Header(out->data(), width, height,
                   static_cast<uint32_t>(pixel_bytes),
                   static_cast<uint32_t>(file_size));
  uint8_t *destination = out->data() + 54;
  for (int row = 0; row < height; ++row) {
    const int source_y = static_cast<int>(rect.top) + (height - 1 - row);
    const size_t source_offset =
        (static_cast<size_t>(source_y) * static_cast<size_t>(full_width) +
         static_cast<size_t>(rect.left)) *
        4;
    const uint8_t *source_row = pixels + source_offset;
    uint8_t *destination_row =
        destination +
        static_cast<size_t>(row) * static_cast<size_t>(row_stride);
    for (int x = 0; x < width; ++x) {
      destination_row[x * 3 + 0] = source_row[x * 4 + 0];
      destination_row[x * 3 + 1] = source_row[x * 4 + 1];
      destination_row[x * 3 + 2] = source_row[x * 4 + 2];
    }
  }
  return true;
}

uint8_t ExtractMaskedChannel(uint32_t pixel, uint32_t mask) {
  if (mask == 0) {
    return 0;
  }
  unsigned shift = 0;
  while (shift < 32 && ((mask >> shift) & 1u) == 0u) {
    ++shift;
  }
  const uint32_t shifted_mask = mask >> shift;
  unsigned bits = 0;
  while (bits < 32 && (shifted_mask >> bits) != 0u) {
    ++bits;
  }
  if (bits == 0) {
    return 0;
  }
  const uint32_t value = (pixel & mask) >> shift;
  if (bits >= 8) {
    const uint32_t result = bits > 8 ? (value >> (bits - 8)) : value;
    return static_cast<uint8_t>(result & 0xFFu);
  }
  const uint32_t max_value = (1u << bits) - 1u;
  return static_cast<uint8_t>((value * 255u + max_value / 2u) / max_value);
}

enum class DibStatus { kOk, kUnsupported, kInvalid };

struct DecodedDib {
  int width = 0;
  int height = 0;
  std::vector<uint8_t> bmp;
};

// Преобразует CF_DIB/CF_DIBV5 (24/32/16/8-бит, BI_RGB/BI_BITFIELDS,
// bottom-up/top-down) в 24-битный BMP-файл. Альфа-канал отбрасывается.
DibStatus DecodeDibToBmp24(const uint8_t *data, size_t size,
                           DecodedDib *decoded, std::string *error_code,
                           std::string *error_message) {
  const auto fail_invalid = [&](const std::string &message) {
    *error_code = "CLIPBOARD_ERROR";
    *error_message =
        "Не удалось прочитать изображение из буфера обмена: " + message;
    return DibStatus::kInvalid;
  };
  const auto fail_unsupported = [&](const std::string &message) {
    *error_code = "UNSUPPORTED_CLIPBOARD_IMAGE";
    *error_message =
        "Формат изображения в буфере обмена не поддерживается: " + message;
    return DibStatus::kUnsupported;
  };
  if (data == nullptr || decoded == nullptr || size < 4) {
    return fail_invalid("данные слишком короткие.");
  }
  const uint32_t header_size = ReadLe32(data);
  if (header_size == 12) {
    return fail_unsupported("устаревший заголовок BITMAPCOREHEADER.");
  }
  if (header_size < 40) {
    return fail_unsupported("неизвестный размер заголовка DIB (" +
                            std::to_string(header_size) + ").");
  }
  if (static_cast<size_t>(header_size) > size || size < 40) {
    return fail_invalid("заголовок DIB обрезан.");
  }
  const int32_t raw_width = static_cast<int32_t>(ReadLe32(data + 4));
  const int32_t raw_height = static_cast<int32_t>(ReadLe32(data + 8));
  const uint16_t planes = ReadLe16(data + 12);
  const uint16_t bit_count = ReadLe16(data + 14);
  const uint32_t compression = ReadLe32(data + 16);
  const uint32_t clr_used = ReadLe32(data + 32);
  if (planes != 1) {
    return fail_invalid("число плоскостей изображения не равно 1.");
  }
  const bool top_down = raw_height < 0;
  const int64_t width64 = static_cast<int64_t>(raw_width);
  const int64_t height64 = top_down ? -static_cast<int64_t>(raw_height)
                                    : static_cast<int64_t>(raw_height);
  if (width64 <= 0 || height64 <= 0 || width64 > kMaxCaptureDimension ||
      height64 > kMaxCaptureDimension || width64 * height64 > kMaxImagePixels) {
    return fail_invalid("некорректные или слишком большие размеры (" +
                        std::to_string(raw_width) + "x" +
                        std::to_string(raw_height) + ").");
  }

  uint32_t red_mask = 0;
  uint32_t green_mask = 0;
  uint32_t blue_mask = 0;
  size_t palette_offset = 0;
  size_t palette_count = 0;
  size_t pixel_offset = static_cast<size_t>(header_size);
  if (compression == BI_RGB) {
    if (bit_count == 24 || bit_count == 32) {
      // Пиксели BGR/BGRA без палитры сразу после заголовка.
    } else if (bit_count == 16) {
      red_mask = 0x7C00u;
      green_mask = 0x03E0u;
      blue_mask = 0x001Fu;
    } else if (bit_count == 8) {
      palette_offset = static_cast<size_t>(header_size);
      palette_count = clr_used == 0 ? 256u : static_cast<size_t>(clr_used);
      if (palette_count == 0 || palette_count > 256 || palette_offset > size ||
          palette_count * 4 > size - palette_offset) {
        return fail_invalid("палитра изображения обрезана.");
      }
      pixel_offset = palette_offset + palette_count * 4;
    } else {
      return fail_unsupported("глубина цвета " + std::to_string(bit_count) +
                              " бит с BI_RGB не поддерживается.");
    }
  } else if (compression == BI_BITFIELDS) {
    if (bit_count != 16 && bit_count != 32) {
      return fail_unsupported(
          "BI_BITFIELDS поддерживается только для 16/32 бит (получено " +
          std::to_string(bit_count) + ").");
    }
    if (header_size >= 52) {
      if (static_cast<size_t>(header_size) < 52 || size < 52) {
        return fail_invalid("заголовок с цветовыми масками обрезан.");
      }
      red_mask = ReadLe32(data + 40);
      green_mask = ReadLe32(data + 44);
      blue_mask = ReadLe32(data + 48);
      pixel_offset = static_cast<size_t>(header_size);
    } else if (header_size == 40) {
      if (size < 40 + 12) {
        return fail_invalid("цветовые маски BI_BITFIELDS обрезаны.");
      }
      red_mask = ReadLe32(data + 40);
      green_mask = ReadLe32(data + 44);
      blue_mask = ReadLe32(data + 48);
      pixel_offset = 52;
    } else {
      return fail_unsupported("неподдерживаемый размер заголовка с "
                              "BI_BITFIELDS (" +
                              std::to_string(header_size) + ").");
    }
    if (red_mask == 0 || green_mask == 0 || blue_mask == 0) {
      return fail_unsupported("не заданы цветовые маски RGB.");
    }
    if ((red_mask & green_mask) != 0 || (red_mask & blue_mask) != 0 ||
        (green_mask & blue_mask) != 0) {
      return fail_unsupported("цветовые маски RGB пересекаются.");
    }
  } else {
    return fail_unsupported("сжатие DIB " + std::to_string(compression) +
                            " (RLE/JPEG/PNG и другие сжатые форматы не "
                            "поддерживаются).");
  }

  const int64_t row_stride =
      ((width64 * static_cast<int64_t>(bit_count) + 31) / 32) * 4;
  if (row_stride <= 0 || pixel_offset > size) {
    return fail_invalid("некорректная разметка строк изображения.");
  }
  const int64_t required =
      static_cast<int64_t>(pixel_offset) + row_stride * height64;
  if (required < 0 || static_cast<uint64_t>(required) > size) {
    return fail_invalid("данные изображения обрезаны.");
  }

  const int width = static_cast<int>(width64);
  const int height = static_cast<int>(height64);
  const size_t output_row_stride =
      ((static_cast<size_t>(width) * 3 + 3) / 4) * 4;
  const int64_t output_pixels_64 =
      static_cast<int64_t>(output_row_stride) * height64;
  const int64_t output_file_size_64 = 54 + output_pixels_64;
  if (output_file_size_64 >
          static_cast<int64_t>(std::numeric_limits<uint32_t>::max()) ||
      output_file_size_64 >
          static_cast<int64_t>(std::numeric_limits<size_t>::max())) {
    return fail_invalid("итоговое изображение слишком большое.");
  }
  decoded->width = width;
  decoded->height = height;
  decoded->bmp.assign(static_cast<size_t>(output_file_size_64), 0);
  WriteBmp24Header(decoded->bmp.data(), width, height,
                   static_cast<uint32_t>(output_pixels_64),
                   static_cast<uint32_t>(output_file_size_64));

  const uint8_t *source_pixels = data + pixel_offset;
  const uint8_t *palette =
      palette_offset <= size ? data + palette_offset : nullptr;
  uint8_t *destination = decoded->bmp.data() + 54;
  for (int row = 0; row < height; ++row) {
    const int source_row_index = top_down ? (height - 1 - row) : row;
    const uint8_t *source_row =
        source_pixels +
        static_cast<size_t>(source_row_index) * static_cast<size_t>(row_stride);
    uint8_t *destination_row =
        destination + static_cast<size_t>(row) * output_row_stride;
    if (bit_count == 32 && compression == BI_RGB) {
      for (int x = 0; x < width; ++x) {
        destination_row[x * 3 + 0] = source_row[x * 4 + 0];
        destination_row[x * 3 + 1] = source_row[x * 4 + 1];
        destination_row[x * 3 + 2] = source_row[x * 4 + 2];
      }
    } else if (bit_count == 24) {
      for (int x = 0; x < width; ++x) {
        destination_row[x * 3 + 0] = source_row[x * 3 + 0];
        destination_row[x * 3 + 1] = source_row[x * 3 + 1];
        destination_row[x * 3 + 2] = source_row[x * 3 + 2];
      }
    } else if (bit_count == 32) {
      for (int x = 0; x < width; ++x) {
        const uint32_t pixel = ReadLe32(source_row + x * 4);
        destination_row[x * 3 + 0] = ExtractMaskedChannel(pixel, blue_mask);
        destination_row[x * 3 + 1] = ExtractMaskedChannel(pixel, green_mask);
        destination_row[x * 3 + 2] = ExtractMaskedChannel(pixel, red_mask);
      }
    } else if (bit_count == 16) {
      for (int x = 0; x < width; ++x) {
        const uint32_t pixel = ReadLe16(source_row + x * 2);
        destination_row[x * 3 + 0] = ExtractMaskedChannel(pixel, blue_mask);
        destination_row[x * 3 + 1] = ExtractMaskedChannel(pixel, green_mask);
        destination_row[x * 3 + 2] = ExtractMaskedChannel(pixel, red_mask);
      }
    } else if (bit_count == 8) {
      if (palette == nullptr) {
        return fail_invalid("палитра изображения отсутствует.");
      }
      for (int x = 0; x < width; ++x) {
        const size_t index = source_row[x];
        const size_t color_index = index < palette_count ? index : 0;
        const uint8_t *entry = palette + color_index * 4;
        destination_row[x * 3 + 0] = entry[0];
        destination_row[x * 3 + 1] = entry[1];
        destination_row[x * 3 + 2] = entry[2];
      }
    }
  }
  return DibStatus::kOk;
}

struct CaptureSession {
  const uint8_t *pixels = nullptr;
  int width = 0;
  int height = 0;
  HWND hwnd = nullptr;
  bool dragging = false;
  bool mouse_captured = false;
  bool has_selection = false;
  bool done = false;
  bool cancelled = false;
  int start_x = 0;
  int start_y = 0;
  int current_x = 0;
  int current_y = 0;
};

int ClampCoord(int value, int limit) {
  if (value < 0) {
    return 0;
  }
  if (value >= limit) {
    return limit - 1;
  }
  return value;
}

RECT SelectionRect(const CaptureSession &session) {
  RECT rect{};
  rect.left = std::min(session.start_x, session.current_x);
  rect.top = std::min(session.start_y, session.current_y);
  rect.right = std::max(session.start_x, session.current_x) + 1;
  rect.bottom = std::max(session.start_y, session.current_y) + 1;
  return rect;
}

RECT ExpandRect(RECT rect, int margin) {
  rect.left -= margin;
  rect.top -= margin;
  rect.right += margin;
  rect.bottom += margin;
  return rect;
}

void ReleaseMouseCapture(CaptureSession *session) {
  if (!session->mouse_captured) {
    return;
  }
  if (session->hwnd != nullptr && GetCapture() == session->hwnd) {
    ReleaseCapture();
  }
  session->mouse_captured = false;
}

void CancelCaptureSession(CaptureSession *session) {
  session->dragging = false;
  ReleaseMouseCapture(session);
  if (!session->done) {
    session->cancelled = true;
    session->done = true;
  }
}

uint8_t DimChannel(uint8_t value, int factor) {
  return static_cast<uint8_t>((static_cast<int>(value) * factor + 127) / 255);
}

// Рисует снимок экрана с затемнением и выделенной областью (оригинал + рамка).
void PaintOverlay(const CaptureSession &session, HDC target_dc,
                  const RECT &paint_rect) {
  const int left = std::clamp<int>(paint_rect.left, 0, session.width);
  const int top = std::clamp<int>(paint_rect.top, 0, session.height);
  const int right = std::clamp<int>(paint_rect.right, 0, session.width);
  const int bottom = std::clamp<int>(paint_rect.bottom, 0, session.height);
  const int clip_width = right - left;
  const int clip_height = bottom - top;
  if (clip_width <= 0 || clip_height <= 0) {
    return;
  }
  std::vector<uint8_t> buffer(static_cast<size_t>(clip_width) *
                              static_cast<size_t>(clip_height) * 4);
  const int dim_factor = 255 - (255 * kDimPercent) / 100;
  const bool selection_active =
      session.has_selection && session.dragging && !session.cancelled;
  RECT selection{};
  if (selection_active) {
    selection = SelectionRect(session);
    selection.left = std::clamp<int>(selection.left, 0, session.width);
    selection.top = std::clamp<int>(selection.top, 0, session.height);
    selection.right = std::clamp<int>(selection.right, 0, session.width);
    selection.bottom = std::clamp<int>(selection.bottom, 0, session.height);
  }
  const bool has_valid_selection = selection_active &&
                                   selection.right > selection.left &&
                                   selection.bottom > selection.top;
  for (int row = 0; row < clip_height; ++row) {
    const int y = top + row;
    const uint8_t *source_row =
        session.pixels +
        (static_cast<size_t>(y) * static_cast<size_t>(session.width) +
         static_cast<size_t>(left)) *
            4;
    uint8_t *destination_row =
        buffer.data() +
        static_cast<size_t>(row) * static_cast<size_t>(clip_width) * 4;
    if (!has_valid_selection) {
      for (int column = 0; column < clip_width; ++column) {
        const int source_index = column * 4;
        const int destination_index = column * 4;
        destination_row[destination_index + 0] =
            DimChannel(source_row[source_index + 0], dim_factor);
        destination_row[destination_index + 1] =
            DimChannel(source_row[source_index + 1], dim_factor);
        destination_row[destination_index + 2] =
            DimChannel(source_row[source_index + 2], dim_factor);
        destination_row[destination_index + 3] = 255;
      }
      continue;
    }
    for (int column = 0; column < clip_width; ++column) {
      const int x = left + column;
      const int source_index = column * 4;
      const int destination_index = column * 4;
      const bool inside = x >= selection.left && x < selection.right &&
                          y >= selection.top && y < selection.bottom;
      if (!inside) {
        destination_row[destination_index + 0] =
            DimChannel(source_row[source_index + 0], dim_factor);
        destination_row[destination_index + 1] =
            DimChannel(source_row[source_index + 1], dim_factor);
        destination_row[destination_index + 2] =
            DimChannel(source_row[source_index + 2], dim_factor);
        destination_row[destination_index + 3] = 255;
        continue;
      }
      const bool border = (x - selection.left) < kFrameThickness ||
                          (selection.right - 1 - x) < kFrameThickness ||
                          (y - selection.top) < kFrameThickness ||
                          (selection.bottom - 1 - y) < kFrameThickness;
      if (border) {
        destination_row[destination_index + 0] = kFrameBlue;
        destination_row[destination_index + 1] = kFrameGreen;
        destination_row[destination_index + 2] = kFrameRed;
        destination_row[destination_index + 3] = 255;
      } else {
        destination_row[destination_index + 0] = source_row[source_index + 0];
        destination_row[destination_index + 1] = source_row[source_index + 1];
        destination_row[destination_index + 2] = source_row[source_index + 2];
        destination_row[destination_index + 3] = 255;
      }
    }
  }
  BITMAPINFO bitmap_info{};
  bitmap_info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bitmap_info.bmiHeader.biWidth = clip_width;
  bitmap_info.bmiHeader.biHeight = -clip_height;
  bitmap_info.bmiHeader.biPlanes = 1;
  bitmap_info.bmiHeader.biBitCount = 32;
  bitmap_info.bmiHeader.biCompression = BI_RGB;
  StretchDIBits(target_dc, left, top, clip_width, clip_height, 0, 0, clip_width,
                clip_height, buffer.data(), &bitmap_info, DIB_RGB_COLORS,
                SRCCOPY);
}

LRESULT CALLBACK OverlayWndProc(HWND hwnd, UINT message, WPARAM wparam,
                                LPARAM lparam) {
  CaptureSession *session = nullptr;
  if (message == WM_NCCREATE) {
    const auto *create_struct = reinterpret_cast<const CREATESTRUCTW *>(lparam);
    session = static_cast<CaptureSession *>(create_struct->lpCreateParams);
    if (session != nullptr) {
      session->hwnd = hwnd;
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(session));
    }
  } else {
    session = reinterpret_cast<CaptureSession *>(
        GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  }
  if (session == nullptr) {
    return DefWindowProcW(hwnd, message, wparam, lparam);
  }
  switch (message) {
  case WM_NCCREATE:
    return TRUE;
  case WM_MOUSEACTIVATE:
    return MA_ACTIVATE;
  case WM_ERASEBKGND:
    return 1;
  case WM_PAINT: {
    PAINTSTRUCT paint{};
    HDC dc = BeginPaint(hwnd, &paint);
    if (dc != nullptr) {
      PaintOverlay(*session, dc, paint.rcPaint);
      EndPaint(hwnd, &paint);
    }
    return 0;
  }
  case WM_LBUTTONDOWN: {
    if (!session->done) {
      session->dragging = true;
      session->has_selection = true;
      const int x = ClampCoord(GET_X_LPARAM(lparam), session->width);
      const int y = ClampCoord(GET_Y_LPARAM(lparam), session->height);
      session->start_x = x;
      session->start_y = y;
      session->current_x = x;
      session->current_y = y;
      SetFocus(hwnd);
      if (GetCapture() != hwnd) {
        SetCapture(hwnd);
      }
      session->mouse_captured = (GetCapture() == hwnd);
      InvalidateRect(hwnd, nullptr, FALSE);
    }
    return 0;
  }
  case WM_MOUSEMOVE: {
    if (session->dragging) {
      const int x = ClampCoord(GET_X_LPARAM(lparam), session->width);
      const int y = ClampCoord(GET_Y_LPARAM(lparam), session->height);
      if (x != session->current_x || y != session->current_y) {
        const RECT old_rect = SelectionRect(*session);
        session->current_x = x;
        session->current_y = y;
        const RECT new_rect = SelectionRect(*session);
        RECT old_expanded = ExpandRect(old_rect, kFrameThickness);
        RECT new_expanded = ExpandRect(new_rect, kFrameThickness);
        InvalidateRect(hwnd, &old_expanded, FALSE);
        InvalidateRect(hwnd, &new_expanded, FALSE);
      }
    }
    return 0;
  }
  case WM_LBUTTONUP: {
    if (session->dragging) {
      const int x = ClampCoord(GET_X_LPARAM(lparam), session->width);
      const int y = ClampCoord(GET_Y_LPARAM(lparam), session->height);
      session->current_x = x;
      session->current_y = y;
      session->dragging = false;
      ReleaseMouseCapture(session);
      const RECT selection = SelectionRect(*session);
      const int width = static_cast<int>(selection.right - selection.left);
      const int height = static_cast<int>(selection.bottom - selection.top);
      if (width < kMinSelectionSize || height < kMinSelectionSize) {
        session->cancelled = true;
      }
      session->done = true;
    }
    return 0;
  }
  case WM_CAPTURECHANGED:
    session->mouse_captured = false;
    if (session->dragging) {
      session->dragging = false;
      session->cancelled = true;
      session->done = true;
    }
    return 0;
  case WM_RBUTTONDOWN:
    CancelCaptureSession(session);
    return 0;
  case WM_RBUTTONUP:
    return 0;
  case WM_KEYDOWN:
    if (wparam == VK_ESCAPE) {
      CancelCaptureSession(session);
    }
    return 0;
  case WM_KILLFOCUS:
    CancelCaptureSession(session);
    return 0;
  case WM_CLOSE:
    CancelCaptureSession(session);
    return 0;
  case kMsgCancelCapture:
    CancelCaptureSession(session);
    return 0;
  case WM_DESTROY:
    ReleaseMouseCapture(session);
    session->hwnd = nullptr;
    if (!session->done) {
      session->cancelled = true;
      session->done = true;
    }
    return 0;
  case WM_DPICHANGED:
    return 0;
  default:
    break;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

enum class HotkeyParseResult { kAbsent, kOk, kInvalid };

struct ParsedHotkey {
  bool present = false;
  UINT modifiers = 0;
  UINT virtual_key = 0;
};

HotkeyParseResult ParseHotkeyArgument(const EncodableMap &arguments,
                                      const char *key, ParsedHotkey *out) {
  const EncodableValue *value = FindValue(arguments, key);
  if (value == nullptr || value->IsNull()) {
    return HotkeyParseResult::kAbsent;
  }
  const auto *map = std::get_if<EncodableMap>(value);
  if (map == nullptr) {
    return HotkeyParseResult::kInvalid;
  }
  const EncodableValue *modifiers_value = FindValue(*map, "modifiers");
  const EncodableValue *virtual_key_value = FindValue(*map, "virtualKey");
  if (modifiers_value == nullptr || virtual_key_value == nullptr) {
    return HotkeyParseResult::kInvalid;
  }
  int64_t modifiers = 0;
  int64_t virtual_key = 0;
  if (!TryGetInt(*modifiers_value, &modifiers) ||
      !TryGetInt(*virtual_key_value, &virtual_key)) {
    return HotkeyParseResult::kInvalid;
  }
  if (modifiers < 0 || (static_cast<uint64_t>(modifiers) &
                        ~static_cast<uint64_t>(kAllowedModifiers)) != 0) {
    return HotkeyParseResult::kInvalid;
  }
  if (virtual_key < 1 || virtual_key > 255 || virtual_key == kVkF12) {
    return HotkeyParseResult::kInvalid;
  }
  out->present = true;
  out->modifiers = static_cast<UINT>(modifiers);
  out->virtual_key = static_cast<UINT>(virtual_key);
  return HotkeyParseResult::kOk;
}

EncodableMap MakeHotkeyErrorMap(DWORD error, const char *failed) {
  EncodableMap map;
  map[MakeString("ok")] = EncodableValue(false);
  map[MakeString("error")] = MakeInt(static_cast<int64_t>(error));
  map[MakeString("failed")] = MakeString(failed);
  return map;
}

EncodableValue MakeEmptyImageMap() {
  EncodableMap map;
  map[MakeString("width")] = MakeInt(0);
  map[MakeString("height")] = MakeInt(0);
  map[MakeString("bytes")] = EncodableValue(std::vector<uint8_t>());
  return EncodableValue(std::move(map));
}

} // namespace

QuickCapture::QuickCapture(HWND host_window) : host_window_(host_window) {}

QuickCapture::~QuickCapture() {
  shutting_down_ = true;
  UnregisterAllHotkeys();
  CancelCapture();
  RemoveClipboardListener();
  ReleaseChannel();
}

void QuickCapture::Initialize(flutter::BinaryMessenger *messenger) {
  if (host_window_ != nullptr && AddClipboardFormatListener(host_window_)) {
    clipboard_listener_added_ = true;
  }
  if (messenger == nullptr) {
    return;
  }
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });
}

void QuickCapture::Shutdown() {
  // Если модальный цикл захвата ещё активен, канал освобождается повторным
  // вызовом Shutdown() из ~FlutterWindow (вне обработчика вызова канала).
  if (shutting_down_) {
    if (!capturing_) {
      ReleaseChannel();
    }
    return;
  }
  shutting_down_ = true;
  UnregisterAllHotkeys();
  CancelCapture();
  RemoveClipboardListener();
  if (!capturing_) {
    ReleaseChannel();
  }
}

bool QuickCapture::HandleHotkeyMessage(WPARAM wparam) {
  const UINT id = static_cast<UINT>(wparam);
  const char *name = nullptr;
  if (id == kScreenHotkeyId) {
    name = "screenOcr";
  } else if (id == kClipboardHotkeyId) {
    name = "clipboardOcr";
  } else {
    return false;
  }
  if (!channel_) {
    return true;
  }
  EncodableMap arguments;
  arguments[MakeString("id")] = MakeString(name);
  channel_->InvokeMethod("onHotkey", std::make_unique<flutter::EncodableValue>(
                                         std::move(arguments)));
  return true;
}

void QuickCapture::CancelCapture() {
  if (!capturing_) {
    return;
  }
  cancel_requested_ = true;
  if (overlay_window_ != nullptr) {
    PostMessageW(overlay_window_, kMsgCancelCapture, 0, 0);
  }
}

void QuickCapture::UnregisterAllHotkeys() {
  if (host_window_ == nullptr) {
    return;
  }
  UnregisterHotKey(host_window_, static_cast<int>(kScreenHotkeyId));
  UnregisterHotKey(host_window_, static_cast<int>(kClipboardHotkeyId));
}

bool QuickCapture::OpenClipboardWithRetry() {
  for (int attempt = 0; attempt < kClipboardOpenAttempts; ++attempt) {
    if (OpenClipboard(host_window_)) {
      return true;
    }
    if (attempt + 1 < kClipboardOpenAttempts) {
      Sleep(kClipboardRetryDelayMs);
    }
  }
  return false;
}

void QuickCapture::RemoveClipboardListener() {
  if (clipboard_listener_added_ && host_window_ != nullptr) {
    RemoveClipboardFormatListener(host_window_);
  }
  clipboard_listener_added_ = false;
}

void QuickCapture::ReleaseChannel() {
  if (!channel_) {
    return;
  }
  channel_->SetMethodCallHandler(nullptr);
  channel_.reset();
}

void QuickCapture::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue> &call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string &method = call.method_name();
  if (method == "ping") {
    EncodableMap map;
    map[MakeString("available")] = EncodableValue(true);
    map[MakeString("platform")] = MakeString("windows");
    result->Success(EncodableValue(std::move(map)));
    return;
  }
  if (shutting_down_) {
    result->Error("UNAVAILABLE", "Приложение завершает работу.");
    return;
  }
  if (method == "configureHotkeys") {
    HandleConfigureHotkeys(call.arguments(), result.get());
    return;
  }
  if (method == "clearHotkeys") {
    HandleClearHotkeys(result.get());
    return;
  }
  if (method == "startRegionCapture") {
    HandleStartRegionCapture(std::move(result));
    return;
  }
  if (method == "readClipboardImage") {
    HandleReadClipboardImage(result.get());
    return;
  }
  if (method == "readClipboardFiles") {
    HandleReadClipboardFiles(result.get());
    return;
  }
  if (method == "readClipboardText") {
    HandleReadClipboardText(result.get());
    return;
  }
  if (method == "clipboardFormats") {
    HandleClipboardFormats(result.get());
    return;
  }
  result->NotImplemented();
}

void QuickCapture::HandleConfigureHotkeys(
    const flutter::EncodableValue *arguments,
    flutter::MethodResult<flutter::EncodableValue> *result) {
  const auto *argument_map =
      arguments == nullptr ? nullptr : std::get_if<EncodableMap>(arguments);
  if (argument_map == nullptr) {
    result->Error("INVALID_ARGUMENT",
                  "Ожидается объект с настройками горячих клавиш.");
    return;
  }
  ParsedHotkey screen;
  const HotkeyParseResult screen_result =
      ParseHotkeyArgument(*argument_map, "screenOcr", &screen);
  if (screen_result == HotkeyParseResult::kInvalid) {
    result->Success(EncodableValue(
        MakeHotkeyErrorMap(ERROR_INVALID_PARAMETER, "screenOcr")));
    return;
  }
  ParsedHotkey clipboard;
  const HotkeyParseResult clipboard_result =
      ParseHotkeyArgument(*argument_map, "clipboardOcr", &clipboard);
  if (clipboard_result == HotkeyParseResult::kInvalid) {
    result->Success(EncodableValue(
        MakeHotkeyErrorMap(ERROR_INVALID_PARAMETER, "clipboardOcr")));
    return;
  }
  if (host_window_ == nullptr) {
    result->Success(EncodableValue(
        MakeHotkeyErrorMap(ERROR_INVALID_WINDOW_HANDLE,
                           screen.present ? "screenOcr" : "clipboardOcr")));
    return;
  }

  UnregisterAllHotkeys();
  std::vector<std::string> registered;
  if (screen.present) {
    if (!RegisterHotKey(host_window_, static_cast<int>(kScreenHotkeyId),
                        screen.modifiers | MOD_NOREPEAT, screen.virtual_key)) {
      const DWORD error = GetLastError();
      UnregisterAllHotkeys();
      result->Success(EncodableValue(MakeHotkeyErrorMap(error, "screenOcr")));
      return;
    }
    registered.emplace_back("screenOcr");
  }
  if (clipboard.present) {
    if (!RegisterHotKey(host_window_, static_cast<int>(kClipboardHotkeyId),
                        clipboard.modifiers | MOD_NOREPEAT,
                        clipboard.virtual_key)) {
      const DWORD error = GetLastError();
      UnregisterAllHotkeys();
      result->Success(
          EncodableValue(MakeHotkeyErrorMap(error, "clipboardOcr")));
      return;
    }
    registered.emplace_back("clipboardOcr");
  }

  EncodableList registered_list;
  registered_list.reserve(registered.size());
  for (const std::string &name : registered) {
    registered_list.emplace_back(EncodableValue(name));
  }
  EncodableMap response;
  response[MakeString("ok")] = EncodableValue(true);
  response[MakeString("registered")] =
      EncodableValue(std::move(registered_list));
  result->Success(EncodableValue(std::move(response)));
}

void QuickCapture::HandleClearHotkeys(
    flutter::MethodResult<flutter::EncodableValue> *result) {
  UnregisterAllHotkeys();
  result->Success(EncodableValue(true));
}

void QuickCapture::HandleStartRegionCapture(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (shutting_down_) {
    result->Error("UNAVAILABLE", "Приложение завершает работу.");
    return;
  }
  if (capturing_) {
    result->Error("BUSY", "Захват области уже выполняется.");
    return;
  }
  capturing_ = true;
  cancel_requested_ = false;
  ScopeExit capturing_guard([this]() { capturing_ = false; });

  const auto finish_error = [&](const std::string &code,
                                const std::string &message) {
    result->Error(code, message);
  };
  const auto fail_capture = [&](const std::string &detail) {
    finish_error("CAPTURE_ERROR", "Не удалось захватить экран: " + detail);
  };
  const auto make_cancelled_result = []() {
    EncodableMap map;
    map[MakeString("cancelled")] = EncodableValue(true);
    map[MakeString("width")] = MakeInt(0);
    map[MakeString("height")] = MakeInt(0);
    map[MakeString("bytes")] = EncodableValue(std::vector<uint8_t>());
    return EncodableValue(std::move(map));
  };

  const int virtual_x = GetSystemMetrics(SM_XVIRTUALSCREEN);
  const int virtual_y = GetSystemMetrics(SM_YVIRTUALSCREEN);
  const int virtual_width = GetSystemMetrics(SM_CXVIRTUALSCREEN);
  const int virtual_height = GetSystemMetrics(SM_CYVIRTUALSCREEN);
  if (virtual_width <= 0 || virtual_height <= 0) {
    fail_capture("не удалось определить размеры виртуального рабочего стола.");
    return;
  }
  const int64_t width64 = static_cast<int64_t>(virtual_width);
  const int64_t height64 = static_cast<int64_t>(virtual_height);
  if (width64 > kMaxCaptureDimension || height64 > kMaxCaptureDimension ||
      width64 * height64 > kMaxImagePixels) {
    fail_capture("разрешение виртуального рабочего стола слишком велико (" +
                 std::to_string(virtual_width) + "x" +
                 std::to_string(virtual_height) + ").");
    return;
  }

  // Сначала снимаем весь виртуальный рабочий стол, затем показываем оверлей.
  HDC screen_dc = GetDC(nullptr);
  if (screen_dc == nullptr) {
    const DWORD error = GetLastError();
    fail_capture("не удалось получить контекст экрана (" +
                 FormatWin32Error(error) + ").");
    return;
  }
  ScopedReleaseDC screen_dc_guard(screen_dc);
  HDC memory_dc = CreateCompatibleDC(screen_dc);
  if (memory_dc == nullptr) {
    const DWORD error = GetLastError();
    fail_capture("не удалось создать совместимый контекст (" +
                 FormatWin32Error(error) + ").");
    return;
  }
  ScopedDC memory_dc_guard(memory_dc);
  BITMAPINFO bitmap_info{};
  bitmap_info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bitmap_info.bmiHeader.biWidth = virtual_width;
  bitmap_info.bmiHeader.biHeight = -virtual_height;
  bitmap_info.bmiHeader.biPlanes = 1;
  bitmap_info.bmiHeader.biBitCount = 32;
  bitmap_info.bmiHeader.biCompression = BI_RGB;
  void *bits = nullptr;
  HBITMAP dib = CreateDIBSection(screen_dc, &bitmap_info, DIB_RGB_COLORS, &bits,
                                 nullptr, 0);
  if (dib == nullptr || bits == nullptr) {
    const DWORD error = GetLastError();
    fail_capture("не удалось создать DIB-секцию (" + FormatWin32Error(error) +
                 ").");
    return;
  }
  ScopedGdiObject dib_guard(dib);
  HGDIOBJ previous_object = SelectObject(memory_dc, dib);
  if (previous_object == nullptr || previous_object == HGDI_ERROR) {
    const DWORD error = GetLastError();
    fail_capture("не удалось выбрать DIB в контекст (" +
                 FormatWin32Error(error) + ").");
    return;
  }
  ScopedSelectObject select_guard(memory_dc, previous_object);
  if (!BitBlt(memory_dc, 0, 0, virtual_width, virtual_height, screen_dc,
              virtual_x, virtual_y, SRCCOPY | CAPTUREBLT)) {
    const DWORD error = GetLastError();
    fail_capture("копирование экрана завершилось с ошибкой (" +
                 FormatWin32Error(error) + ").");
    return;
  }
  const uint8_t *pixels = static_cast<const uint8_t *>(bits);

  WNDCLASSEXW window_class{};
  window_class.cbSize = sizeof(WNDCLASSEXW);
  window_class.style = CS_HREDRAW | CS_VREDRAW;
  window_class.lpfnWndProc = OverlayWndProc;
  window_class.hInstance = GetModuleHandleW(nullptr);
  window_class.hCursor = LoadCursorW(nullptr, IDC_CROSS);
  window_class.lpszClassName = kOverlayClassName;
  const ATOM class_atom = RegisterClassExW(&window_class);
  const DWORD class_error =
      class_atom == 0 ? GetLastError() : static_cast<DWORD>(ERROR_SUCCESS);
  bool class_registered_here = false;
  if (class_atom != 0) {
    class_registered_here = true;
  } else if (class_error != ERROR_CLASS_ALREADY_EXISTS) {
    fail_capture("не удалось зарегистрировать класс оверлея (" +
                 FormatWin32Error(class_error) + ").");
    return;
  }
  ScopeExit class_guard([class_registered_here]() {
    if (class_registered_here) {
      UnregisterClassW(kOverlayClassName, GetModuleHandleW(nullptr));
    }
  });

  CaptureSession session;
  session.pixels = pixels;
  session.width = virtual_width;
  session.height = virtual_height;

  HWND overlay = CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED, kOverlayClassName,
      L"OmniForge — захват области", WS_POPUP, virtual_x, virtual_y,
      virtual_width, virtual_height, nullptr, nullptr,
      GetModuleHandleW(nullptr), &session);
  if (overlay == nullptr) {
    const DWORD error = GetLastError();
    fail_capture("не удалось создать окно оверлея (" + FormatWin32Error(error) +
                 ").");
    return;
  }
  overlay_window_ = overlay;
  ScopeExit overlay_guard([this, overlay]() {
    if (overlay_window_ == overlay) {
      overlay_window_ = nullptr;
    }
    if (IsWindow(overlay)) {
      DestroyWindow(overlay);
    }
  });

  if (!SetLayeredWindowAttributes(overlay, 0, 255, LWA_ALPHA)) {
    const DWORD error = GetLastError();
    fail_capture("не удалось настроить слоистое окно (" +
                 FormatWin32Error(error) + ").");
    return;
  }
  ShowWindow(overlay, SW_SHOW);
  SetWindowPos(overlay, HWND_TOPMOST, virtual_x, virtual_y, virtual_width,
               virtual_height, SWP_NOACTIVATE | SWP_SHOWWINDOW);
  SetForegroundWindow(overlay);
  BringWindowToTop(overlay);
  SetFocus(overlay);
  UpdateWindow(overlay);

  bool loop_error = false;
  DWORD loop_error_code = 0;
  while (!session.done && !session.cancelled && !cancel_requested_ &&
         !shutting_down_) {
    MSG message{};
    const BOOL get_result = GetMessageW(&message, nullptr, 0, 0);
    if (get_result == 0) {
      // WM_QUIT: отменяем захват и возвращаем сообщение в очередь, чтобы
      // главный цикл приложения завершился после ответа на вызов канала.
      session.cancelled = true;
      session.done = true;
      PostQuitMessage(static_cast<int>(message.wParam));
      break;
    }
    if (get_result == -1) {
      loop_error = true;
      loop_error_code = GetLastError();
      session.cancelled = true;
      session.done = true;
      break;
    }
    TranslateMessage(&message);
    DispatchMessageW(&message);
  }
  if ((cancel_requested_ || shutting_down_) && !session.done) {
    session.cancelled = true;
    session.done = true;
  }
  ReleaseMouseCapture(&session);
  if (session.hwnd != nullptr && GetCapture() == session.hwnd) {
    ReleaseCapture();
  }

  if (loop_error) {
    finish_error("CAPTURE_ERROR",
                 "Не удалось захватить экран: ошибка цикла сообщений (" +
                     FormatWin32Error(loop_error_code) + ").");
    return;
  }
  if (session.cancelled) {
    result->Success(make_cancelled_result());
    return;
  }
  const RECT selection = SelectionRect(session);
  const int selected_width = static_cast<int>(selection.right - selection.left);
  const int selected_height =
      static_cast<int>(selection.bottom - selection.top);
  if (selected_width < kMinSelectionSize ||
      selected_height < kMinSelectionSize || selection.left < 0 ||
      selection.top < 0 || selection.right > virtual_width ||
      selection.bottom > virtual_height) {
    result->Success(make_cancelled_result());
    return;
  }
  std::vector<uint8_t> bmp_bytes;
  if (!EncodeBgraToBmp24(pixels, virtual_width, virtual_height, selection,
                         &bmp_bytes)) {
    fail_capture("не удалось сформировать BMP выбранной области.");
    return;
  }
  EncodableMap response;
  response[MakeString("cancelled")] = EncodableValue(false);
  response[MakeString("width")] = MakeInt(selected_width);
  response[MakeString("height")] = MakeInt(selected_height);
  response[MakeString("bytes")] = EncodableValue(std::move(bmp_bytes));
  result->Success(EncodableValue(std::move(response)));
}

void QuickCapture::HandleReadClipboardImage(
    flutter::MethodResult<flutter::EncodableValue> *result) {
  if (!OpenClipboardWithRetry()) {
    result->Error("CLIPBOARD_BUSY", "Буфер обмена занят другим приложением.");
    return;
  }
  ScopedClipboard clipboard;
  clipboard.opened = true;

  UINT format = 0;
  if (IsClipboardFormatAvailable(CF_DIBV5)) {
    format = CF_DIBV5;
  } else if (IsClipboardFormatAvailable(CF_DIB)) {
    format = CF_DIB;
  }
  if (format == 0) {
    result->Success(MakeEmptyImageMap());
    return;
  }
  HANDLE handle = GetClipboardData(format);
  if (handle == nullptr) {
    const DWORD error = GetLastError();
    if (error == 0) {
      result->Error("CLIPBOARD_ERROR",
                    "Не удалось прочитать изображение из буфера обмена: "
                    "формат больше недоступен.");
    } else {
      result->Error("CLIPBOARD_ERROR",
                    "Не удалось прочитать изображение из буфера обмена: " +
                        FormatWin32Error(error) + ".");
    }
    return;
  }
  const SIZE_T data_size = GlobalSize(handle);
  if (data_size == 0) {
    result->Error("CLIPBOARD_ERROR",
                  "Не удалось прочитать изображение из буфера обмена: "
                  "пустой блок данных.");
    return;
  }
  void *data_pointer = GlobalLock(handle);
  if (data_pointer == nullptr) {
    const DWORD error = GetLastError();
    result->Error("CLIPBOARD_ERROR",
                  "Не удалось прочитать изображение из буфера обмена: " +
                      FormatWin32Error(error) + ".");
    return;
  }
  ScopedGlobalLock lock_guard(handle, data_pointer);

  DecodedDib decoded;
  std::string error_code;
  std::string error_message;
  const DibStatus status = DecodeDibToBmp24(
      static_cast<const uint8_t *>(data_pointer),
      static_cast<size_t>(data_size), &decoded, &error_code, &error_message);
  if (status != DibStatus::kOk) {
    result->Error(error_code, error_message);
    return;
  }
  EncodableMap response;
  response[MakeString("width")] = MakeInt(decoded.width);
  response[MakeString("height")] = MakeInt(decoded.height);
  response[MakeString("bytes")] = EncodableValue(std::move(decoded.bmp));
  result->Success(EncodableValue(std::move(response)));
}

void QuickCapture::HandleReadClipboardFiles(
    flutter::MethodResult<flutter::EncodableValue> *result) {
  if (!OpenClipboardWithRetry()) {
    result->Error("CLIPBOARD_BUSY", "Буфер обмена занят другим приложением.");
    return;
  }
  ScopedClipboard clipboard;
  clipboard.opened = true;
  HANDLE handle = GetClipboardData(CF_HDROP);
  if (handle == nullptr) {
    result->Success(EncodableValue(EncodableList{}));
    return;
  }
  HDROP drop = reinterpret_cast<HDROP>(handle);
  const UINT count = DragQueryFileW(drop, 0xFFFFFFFFu, nullptr, 0);
  std::vector<std::string> files;
  files.reserve(static_cast<size_t>(count));
  for (UINT index = 0; index < count; ++index) {
    const UINT length = DragQueryFileW(drop, index, nullptr, 0);
    if (length == 0) {
      continue;
    }
    std::wstring buffer(static_cast<size_t>(length) + 1, L'\0');
    const UINT copied = DragQueryFileW(drop, index, buffer.data(), length + 1);
    if (copied == 0) {
      continue;
    }
    buffer.resize(static_cast<size_t>(copied));
    std::string path = Utf8FromWideBounded(buffer.c_str(), buffer.size());
    if (!path.empty()) {
      files.push_back(std::move(path));
    }
  }
  EncodableList list;
  list.reserve(files.size());
  for (const std::string &file : files) {
    list.emplace_back(EncodableValue(file));
  }
  result->Success(EncodableValue(std::move(list)));
}

void QuickCapture::HandleReadClipboardText(
    flutter::MethodResult<flutter::EncodableValue> *result) {
  if (!OpenClipboardWithRetry()) {
    result->Error("CLIPBOARD_BUSY", "Буфер обмена занят другим приложением.");
    return;
  }
  ScopedClipboard clipboard;
  clipboard.opened = true;
  HANDLE handle = GetClipboardData(CF_UNICODETEXT);
  if (handle == nullptr) {
    result->Success(MakeString(""));
    return;
  }
  const SIZE_T data_size = GlobalSize(handle);
  if (data_size < sizeof(wchar_t)) {
    result->Success(MakeString(""));
    return;
  }
  void *data_pointer = GlobalLock(handle);
  if (data_pointer == nullptr) {
    const DWORD error = GetLastError();
    result->Error("CLIPBOARD_ERROR",
                  "Не удалось прочитать текст из буфера обмена: " +
                      FormatWin32Error(error) + ".");
    return;
  }
  ScopedGlobalLock lock_guard(handle, data_pointer);
  const std::string utf8 =
      Utf8FromWideBounded(static_cast<const wchar_t *>(data_pointer),
                          static_cast<size_t>(data_size) / sizeof(wchar_t));
  EncodableValue text_value(utf8);
  result->Success(text_value);
}

void QuickCapture::HandleClipboardFormats(
    flutter::MethodResult<flutter::EncodableValue> *result) {
  const bool has_image = IsClipboardFormatAvailable(CF_DIBV5) != FALSE ||
                         IsClipboardFormatAvailable(CF_DIB) != FALSE;
  const bool has_files = IsClipboardFormatAvailable(CF_HDROP) != FALSE;
  const bool has_text = IsClipboardFormatAvailable(CF_UNICODETEXT) != FALSE;
  EncodableMap response;
  response[MakeString("image")] = EncodableValue(has_image);
  response[MakeString("files")] = EncodableValue(has_files);
  response[MakeString("text")] = EncodableValue(has_text);
  result->Success(EncodableValue(std::move(response)));
}
