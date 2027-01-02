#include "class_ids.h"
#include "explorer_command.h"
#include "thumbnail_provider.h"
#include "util.h"

#include <objbase.h>

#include <new>

namespace omniforge {

class ClassFactory final : public IClassFactory {
public:
  explicit ClassFactory(bool thumbnail) : thumbnail_(thumbnail) {}
  ClassFactory(const ClassFactory &) = delete;
  ClassFactory &operator=(const ClassFactory &) = delete;

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void **ppv_object) override {
    if (ppv_object == nullptr) {
      return E_POINTER;
    }
    *ppv_object = nullptr;
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_IClassFactory)) {
      *ppv_object = static_cast<IClassFactory *>(this);
      AddRef();
      return S_OK;
    }
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return static_cast<ULONG>(InterlockedIncrement(&ref_count_));
  }

  ULONG STDMETHODCALLTYPE Release() override {
    const LONG remaining = InterlockedDecrement(&ref_count_);
    if (remaining == 0) {
      delete this;
      return 0;
    }
    return static_cast<ULONG>(remaining);
  }

  HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown *outer, REFIID riid,
                                           void **ppv_object) override {
    if (ppv_object == nullptr) {
      return E_POINTER;
    }
    *ppv_object = nullptr;
    if (outer != nullptr) {
      return CLASS_E_NOAGGREGATION;
    }
    if (thumbnail_) {
      ThumbnailProvider *provider = new (std::nothrow) ThumbnailProvider();
      if (provider == nullptr) {
        return E_OUTOFMEMORY;
      }
      const HRESULT hr = provider->QueryInterface(riid, ppv_object);
      provider->Release();
      return hr;
    }
    ExplorerCommand *command =
        new (std::nothrow) ExplorerCommand(CommandKind::kRoot);
    if (command == nullptr) {
      return E_OUTOFMEMORY;
    }
    const HRESULT hr = command->QueryInterface(riid, ppv_object);
    command->Release();
    return hr;
  }

  HRESULT STDMETHODCALLTYPE LockServer(BOOL lock) override {
    if (lock) {
      LockModule();
    } else {
      UnlockModule();
    }
    return S_OK;
  }

private:
  ~ClassFactory() = default;

  volatile LONG ref_count_ = 1;
  bool thumbnail_;
};

} // namespace omniforge

STDAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID *ppv_object) {
  if (ppv_object == nullptr) {
    return E_POINTER;
  }
  *ppv_object = nullptr;
  bool thumbnail = false;
  if (IsEqualCLSID(rclsid, omniforge::kClsidExplorerCommand)) {
    thumbnail = false;
  } else if (IsEqualCLSID(rclsid, omniforge::kClsidThumbnailProvider)) {
    thumbnail = true;
  } else {
    return CLASS_E_CLASSNOTAVAILABLE;
  }
  omniforge::ClassFactory *factory =
      new (std::nothrow) omniforge::ClassFactory(thumbnail);
  if (factory == nullptr) {
    return E_OUTOFMEMORY;
  }
  const HRESULT hr = factory->QueryInterface(riid, ppv_object);
  factory->Release();
  return hr;
}

STDAPI DllCanUnloadNow(void) {
  return omniforge::ModuleLockCount() == 0 ? S_OK : S_FALSE;
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved) {
  (void)reserved;
  if (reason == DLL_PROCESS_ATTACH) {
    omniforge::g_module_instance = instance;
    DisableThreadLibraryCalls(instance);
  }
  return TRUE;
}
