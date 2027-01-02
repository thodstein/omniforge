#ifndef OMNIFORGE_SHELL_EXT_CLASS_IDS_H_
#define OMNIFORGE_SHELL_EXT_CLASS_IDS_H_

#include <guiddef.h>

namespace omniforge {

// CLSID OmniForgeExplorerCommand (IExplorerCommand + IEnumExplorerCommand).
// Эти GUID фиксированы и совпадают с installer/omniforge.iss; менять нельзя.
inline constexpr GUID kClsidExplorerCommand = {
    0xb7e4c3a2,
    0x6f1d,
    0x4e8a,
    {0x9c, 0x35, 0x2d, 0x7a, 0x1f, 0x0b, 0x6e, 0x41}};

// CLSID OmniForgeThumbnailProvider (IThumbnailProvider +
// IInitializeWithStream).
inline constexpr GUID kClsidThumbnailProvider = {
    0xc3a9f1d4,
    0x2b6e,
    0x4c57,
    {0x8a, 0x10, 0x5e, 0x9d, 0x2f, 0x7c, 0x4b, 0x83}};

// Канонические имена подкоманд (стабильные GUID для GetCanonicalName).
inline constexpr GUID kGuidCanonicalOcr = {
    0xd1f2a3b4,
    0x5c6d,
    0x4e7f,
    {0x8a, 0x90, 0x1b, 0x2c, 0x3d, 0x4e, 0x5f, 0x61}};
inline constexpr GUID kGuidCanonicalCompressPdf = {
    0xd1f2a3b4,
    0x5c6d,
    0x4e7f,
    {0x8a, 0x90, 0x1b, 0x2c, 0x3d, 0x4e, 0x5f, 0x62}};
inline constexpr GUID kGuidCanonicalToPdf = {
    0xd1f2a3b4,
    0x5c6d,
    0x4e7f,
    {0x8a, 0x90, 0x1b, 0x2c, 0x3d, 0x4e, 0x5f, 0x63}};
inline constexpr GUID kGuidCanonicalOpen = {
    0xd1f2a3b4,
    0x5c6d,
    0x4e7f,
    {0x8a, 0x90, 0x1b, 0x2c, 0x3d, 0x4e, 0x5f, 0x64}};

} // namespace omniforge

#endif // OMNIFORGE_SHELL_EXT_CLASS_IDS_H_
