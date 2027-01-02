#ifndef OMNIFORGE_SHELL_EXT_EXPLORER_COMMAND_H_
#define OMNIFORGE_SHELL_EXT_EXPLORER_COMMAND_H_

#include "util.h"

#include <objbase.h>
#include <shobjidl.h>

namespace omniforge {

enum class CommandKind {
  kRoot,
  kOcr,
  kCompressPdf,
  kToPdf,
  kOpen,
};

// IExplorerCommand: корневая команда «OmniForge: быстрые действия» с
// подкомандами OCR / Сжать PDF / Конвертировать в PDF / Открыть.
class ExplorerCommand final : public IExplorerCommand {
public:
  explicit ExplorerCommand(CommandKind kind);
  ExplorerCommand(const ExplorerCommand &) = delete;
  ExplorerCommand &operator=(const ExplorerCommand &) = delete;

  // IUnknown
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void **ppv_object) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  // IExplorerCommand
  HRESULT STDMETHODCALLTYPE GetTitle(IShellItemArray *items,
                                     LPWSTR *name) override;
  HRESULT STDMETHODCALLTYPE GetIcon(IShellItemArray *items,
                                    LPWSTR *icon) override;
  HRESULT STDMETHODCALLTYPE GetToolTip(IShellItemArray *items,
                                       LPWSTR *infotip) override;
  HRESULT STDMETHODCALLTYPE GetCanonicalName(GUID *guid) override;
  HRESULT STDMETHODCALLTYPE GetState(IShellItemArray *items, BOOL ok_to_be_slow,
                                     EXPCMDSTATE *state) override;
  HRESULT STDMETHODCALLTYPE Invoke(IShellItemArray *items,
                                   IBindCtx *bind_context) override;
  HRESULT STDMETHODCALLTYPE GetFlags(EXPCMDFLAGS *flags) override;
  HRESULT STDMETHODCALLTYPE
  EnumSubCommands(IEnumExplorerCommand **enumerator) override;

private:
  ~ExplorerCommand();

  volatile LONG ref_count_ = 1;
  CommandKind kind_;
};

// IEnumExplorerCommand по фиксированному списку подкоманд.
class EnumExplorerCommand final : public IEnumExplorerCommand {
public:
  explicit EnumExplorerCommand(size_t index = 0);
  EnumExplorerCommand(const EnumExplorerCommand &) = delete;
  EnumExplorerCommand &operator=(const EnumExplorerCommand &) = delete;

  // IUnknown
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void **ppv_object) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  // IEnumExplorerCommand
  HRESULT STDMETHODCALLTYPE Next(ULONG count, IExplorerCommand **commands,
                                 ULONG *fetched) override;
  HRESULT STDMETHODCALLTYPE Skip(ULONG count) override;
  HRESULT STDMETHODCALLTYPE Reset() override;
  HRESULT STDMETHODCALLTYPE Clone(IEnumExplorerCommand **enumerator) override;

private:
  ~EnumExplorerCommand();

  volatile LONG ref_count_ = 1;
  size_t index_ = 0;
};

// Количество подкоманд корневой команды.
size_t SubCommandCount();

} // namespace omniforge

#endif // OMNIFORGE_SHELL_EXT_EXPLORER_COMMAND_H_
