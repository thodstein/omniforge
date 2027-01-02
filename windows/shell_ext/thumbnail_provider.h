#ifndef OMNIFORGE_SHELL_EXT_THUMBNAIL_PROVIDER_H_
#define OMNIFORGE_SHELL_EXT_THUMBNAIL_PROVIDER_H_

#include "util.h"

#include <objbase.h>
#include <propsys.h>
#include <thumbcache.h>

namespace omniforge {

// IThumbnailProvider + IInitializeWithStream: генерирует миниатюры
// jpg/png/bmp/gif/tiff/webp через WIC (максимальная сторона ≤ 256 px,
// HBITMAP 32bpp BGRA + WTSAT_ARGB). При ошибке декодирования возвращает
// E_FAIL — Проводник покажет стандартную иконку.
class ThumbnailProvider final : public IThumbnailProvider,
                                public IInitializeWithStream {
public:
  ThumbnailProvider();
  ThumbnailProvider(const ThumbnailProvider &) = delete;
  ThumbnailProvider &operator=(const ThumbnailProvider &) = delete;

  // IUnknown
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void **ppv_object) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  // IInitializeWithStream
  HRESULT STDMETHODCALLTYPE Initialize(IStream *stream, DWORD mode) override;

  // IThumbnailProvider
  HRESULT STDMETHODCALLTYPE GetThumbnail(UINT cx, HBITMAP *phbmp,
                                         WTS_ALPHATYPE *pdw_alpha) override;

private:
  ~ThumbnailProvider();

  volatile LONG ref_count_ = 1;
  IStream *stream_ = nullptr;
};

} // namespace omniforge

#endif // OMNIFORGE_SHELL_EXT_THUMBNAIL_PROVIDER_H_
