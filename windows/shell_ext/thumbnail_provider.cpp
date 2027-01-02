#include "thumbnail_provider.h"

#include <propvarutil.h>
#include <wincodec.h>

#include <algorithm>
#include <vector>

namespace omniforge {

namespace {

constexpr UINT kMaxThumbnailEdge = 256;

template <typename T> class ComRef {
public:
  ComRef() = default;
  ~ComRef() { Reset(); }
  ComRef(const ComRef &) = delete;
  ComRef &operator=(const ComRef &) = delete;

  T **Put() {
    Reset();
    return &pointer_;
  }
  T *Get() const { return pointer_; }
  T *operator->() const { return pointer_; }
  explicit operator bool() const { return pointer_ != nullptr; }
  void Reset() {
    if (pointer_ != nullptr) {
      pointer_->Release();
      pointer_ = nullptr;
    }
  }
  void Attach(T *pointer) {
    Reset();
    pointer_ = pointer;
  }

private:
  T *pointer_ = nullptr;
};

// Держит владеющие COM-ссылки на цепочку WIC-преобразований до конца
// GetThumbnail: источники должны оставаться живыми во время CopyPixels.
class SourceChain {
public:
  ~SourceChain() {
    for (IUnknown *object : objects_) {
      object->Release();
    }
  }
  void Take(IUnknown *object) {
    if (object != nullptr) {
      objects_.push_back(object);
    }
  }

private:
  std::vector<IUnknown *> objects_;
};

UINT ReadOrientation(IWICBitmapFrameDecode *frame) {
  ComRef<IWICMetadataQueryReader> reader;
  if (FAILED(frame->GetMetadataQueryReader(reader.Put()))) {
    return 1;
  }
  const wchar_t *const names[] = {L"System.Photo.Orientation",
                                  L"/app1/ifd/{ushort=274}"};
  for (const wchar_t *name : names) {
    PROPVARIANT value;
    PropVariantInit(&value);
    const HRESULT hr = reader->GetMetadataByName(name, &value);
    UINT orientation = 1;
    if (SUCCEEDED(hr)) {
      switch (value.vt) {
      case VT_UI2:
        orientation = value.uiVal;
        break;
      case VT_I2:
        orientation = value.iVal > 0 ? static_cast<UINT>(value.iVal) : 1;
        break;
      case VT_UI4:
        orientation = value.ulVal;
        break;
      case VT_I4:
        orientation = value.lVal > 0 ? static_cast<UINT>(value.lVal) : 1;
        break;
      default:
        break;
      }
    }
    PropVariantClear(&value);
    if (orientation >= 1 && orientation <= 8) {
      return orientation;
    }
  }
  return 1;
}

HRESULT ApplyFlipRotator(IWICImagingFactory *factory, IWICBitmapSource *source,
                         WICBitmapTransformOptions option, SourceChain *chain,
                         IWICBitmapSource **current) {
  ComRef<IWICBitmapFlipRotator> rotator;
  HRESULT hr = factory->CreateBitmapFlipRotator(rotator.Put());
  if (FAILED(hr)) {
    return hr;
  }
  hr = rotator->Initialize(source, option);
  if (FAILED(hr)) {
    return hr;
  }
  IWICBitmapSource *transformed = nullptr;
  hr = rotator->QueryInterface(IID_PPV_ARGS(&transformed));
  if (FAILED(hr) || transformed == nullptr) {
    return FAILED(hr) ? hr : E_FAIL;
  }
  chain->Take(transformed);
  *current = transformed;
  return S_OK;
}

} // namespace

ThumbnailProvider::ThumbnailProvider() { LockModule(); }

ThumbnailProvider::~ThumbnailProvider() {
  if (stream_ != nullptr) {
    stream_->Release();
    stream_ = nullptr;
  }
  UnlockModule();
}

HRESULT STDMETHODCALLTYPE ThumbnailProvider::QueryInterface(REFIID riid,
                                                            void **ppv_object) {
  if (ppv_object == nullptr) {
    return E_POINTER;
  }
  *ppv_object = nullptr;
  if (IsEqualIID(riid, IID_IUnknown)) {
    *ppv_object =
        static_cast<IUnknown *>(static_cast<IThumbnailProvider *>(this));
    AddRef();
    return S_OK;
  }
  if (IsEqualIID(riid, IID_IThumbnailProvider)) {
    *ppv_object = static_cast<IThumbnailProvider *>(this);
    AddRef();
    return S_OK;
  }
  if (IsEqualIID(riid, IID_IInitializeWithStream)) {
    *ppv_object = static_cast<IInitializeWithStream *>(this);
    AddRef();
    return S_OK;
  }
  return E_NOINTERFACE;
}

ULONG STDMETHODCALLTYPE ThumbnailProvider::AddRef() {
  return static_cast<ULONG>(InterlockedIncrement(&ref_count_));
}

ULONG STDMETHODCALLTYPE ThumbnailProvider::Release() {
  const LONG remaining = InterlockedDecrement(&ref_count_);
  if (remaining == 0) {
    delete this;
    return 0;
  }
  return static_cast<ULONG>(remaining);
}

HRESULT STDMETHODCALLTYPE ThumbnailProvider::Initialize(IStream *stream,
                                                        DWORD mode) {
  (void)mode;
  if (stream == nullptr) {
    return E_POINTER;
  }
  if (stream_ != nullptr) {
    return HRESULT_FROM_WIN32(ERROR_ALREADY_INITIALIZED);
  }
  stream_ = stream;
  stream_->AddRef();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE ThumbnailProvider::GetThumbnail(
    UINT cx, HBITMAP *phbmp, WTS_ALPHATYPE *pdw_alpha) {
  if (phbmp == nullptr || pdw_alpha == nullptr) {
    return E_POINTER;
  }
  *phbmp = nullptr;
  *pdw_alpha = WTSAT_UNKNOWN;
  if (stream_ == nullptr) {
    return E_UNEXPECTED;
  }
  if (cx == 0) {
    return E_INVALIDARG;
  }

  LARGE_INTEGER origin{};
  stream_->Seek(origin, STREAM_SEEK_SET, nullptr);

  ComRef<IWICImagingFactory> factory;
  HRESULT hr =
      CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                       IID_PPV_ARGS(factory.Put()));
  if (FAILED(hr) || !factory) {
    return E_FAIL;
  }

  ComRef<IWICBitmapDecoder> decoder;
  hr = factory->CreateDecoderFromStream(
      stream_, nullptr, WICDecodeMetadataCacheOnDemand, decoder.Put());
  if (FAILED(hr) || !decoder) {
    return E_FAIL;
  }
  UINT frame_count = 0;
  if (FAILED(decoder->GetFrameCount(&frame_count)) || frame_count == 0) {
    return E_FAIL;
  }
  ComRef<IWICBitmapFrameDecode> frame;
  if (FAILED(decoder->GetFrame(0, frame.Put())) || !frame) {
    return E_FAIL;
  }

  ComRef<IWICBitmapSource> base_source;
  hr = frame->QueryInterface(IID_PPV_ARGS(base_source.Put()));
  if (FAILED(hr) || !base_source) {
    return E_FAIL;
  }

  SourceChain chain;
  IWICBitmapSource *current = base_source.Get();

  const UINT orientation = ReadOrientation(frame.Get());
  if (orientation != 1) {
    const bool flip_horizontal =
        orientation == 2 || orientation == 5 || orientation == 7;
    if (orientation == 4) {
      hr = ApplyFlipRotator(factory.Get(), current,
                            WICBitmapTransformFlipVertical, &chain, &current);
      if (FAILED(hr)) {
        return E_FAIL;
      }
    } else if (flip_horizontal) {
      hr = ApplyFlipRotator(factory.Get(), current,
                            WICBitmapTransformFlipHorizontal, &chain, &current);
      if (FAILED(hr)) {
        return E_FAIL;
      }
    }
    WICBitmapTransformOptions rotation = WICBitmapTransformRotate0;
    switch (orientation) {
    case 3:
      rotation = WICBitmapTransformRotate180;
      break;
    case 6:
    case 7:
      rotation = WICBitmapTransformRotate90;
      break;
    case 5:
    case 8:
      rotation = WICBitmapTransformRotate270;
      break;
    default:
      break;
    }
    if (rotation != WICBitmapTransformRotate0) {
      hr = ApplyFlipRotator(factory.Get(), current, rotation, &chain, &current);
      if (FAILED(hr)) {
        return E_FAIL;
      }
    }
  }

  UINT width = 0;
  UINT height = 0;
  if (FAILED(current->GetSize(&width, &height)) || width == 0 || height == 0) {
    return E_FAIL;
  }

  const UINT max_edge = std::min<UINT>(cx, kMaxThumbnailEdge);
  UINT target_width = width;
  UINT target_height = height;
  const UINT longest = std::max(width, height);
  if (longest > max_edge) {
    if (width >= height) {
      target_width = max_edge;
      const unsigned long long scaled =
          (static_cast<unsigned long long>(height) * max_edge + width / 2) /
          width;
      target_height =
          static_cast<UINT>(std::max<unsigned long long>(1, scaled));
    } else {
      target_height = max_edge;
      const unsigned long long scaled =
          (static_cast<unsigned long long>(width) * max_edge + height / 2) /
          height;
      target_width = static_cast<UINT>(std::max<unsigned long long>(1, scaled));
    }
  }
  if (target_width == 0 || target_height == 0 ||
      target_width > kMaxThumbnailEdge || target_height > kMaxThumbnailEdge) {
    return E_FAIL;
  }

  if (target_width != width || target_height != height) {
    ComRef<IWICBitmapScaler> scaler;
    hr = factory->CreateBitmapScaler(scaler.Put());
    if (FAILED(hr) || !scaler) {
      return E_FAIL;
    }
    hr = scaler->Initialize(current, target_width, target_height,
                            WICBitmapInterpolationModeHighQualityCubic);
    if (FAILED(hr)) {
      return E_FAIL;
    }
    IWICBitmapSource *scaled_source = nullptr;
    hr = scaler->QueryInterface(IID_PPV_ARGS(&scaled_source));
    if (FAILED(hr) || scaled_source == nullptr) {
      return E_FAIL;
    }
    chain.Take(scaled_source);
    current = scaled_source;
  }

  ComRef<IWICFormatConverter> converter;
  hr = factory->CreateFormatConverter(converter.Put());
  if (FAILED(hr) || !converter) {
    return E_FAIL;
  }
  hr = converter->Initialize(current, GUID_WICPixelFormat32bppBGRA,
                             WICBitmapDitherTypeNone, nullptr, 0.0,
                             WICBitmapPaletteTypeCustom);
  if (FAILED(hr)) {
    return E_FAIL;
  }

  BITMAPINFO bitmap_info{};
  bitmap_info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bitmap_info.bmiHeader.biWidth = static_cast<LONG>(target_width);
  bitmap_info.bmiHeader.biHeight = -static_cast<LONG>(target_height);
  bitmap_info.bmiHeader.biPlanes = 1;
  bitmap_info.bmiHeader.biBitCount = 32;
  bitmap_info.bmiHeader.biCompression = BI_RGB;
  void *bits = nullptr;
  HBITMAP bitmap = CreateDIBSection(nullptr, &bitmap_info, DIB_RGB_COLORS,
                                    &bits, nullptr, 0);
  if (bitmap == nullptr || bits == nullptr) {
    if (bitmap != nullptr) {
      DeleteObject(bitmap);
    }
    return E_FAIL;
  }
  const UINT stride = target_width * 4;
  hr = converter->CopyPixels(nullptr, stride, stride * target_height,
                             static_cast<BYTE *>(bits));
  if (FAILED(hr)) {
    DeleteObject(bitmap);
    return E_FAIL;
  }
  *phbmp = bitmap;
  *pdw_alpha = WTSAT_ARGB;
  return S_OK;
}

} // namespace omniforge
