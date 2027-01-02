; OmniForge — автономный установщик Windows x64 (Inno Setup 6).
;
; Сборка (из корня репозитория, после flutter build windows --release и упаковки staging):
;   ISCC.exe /DAppVersion=0.1.0 /DAppBuild=13 ^
;     /DStageDir="..\build\windows\package\OmniForge" ^
;     /DOutputDir="..\dist" installer\omniforge.iss
;
; StageDir должен содержать Release-сборку Windows (omniforge.exe, DLL, data) и
; omniforge-cli.exe. Если CI-вход bundle_engines=true, там же лежат engines/ и models/ —
; установщик упаковывает их вместе с приложением.

#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif
#ifndef AppBuild
  #define AppBuild "1"
#endif
#ifndef StageDir
  #define StageDir "..\build\windows\package\OmniForge"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif
#ifndef OutputBaseFilename
  #define OutputBaseFilename "OmniForge-setup-" + AppVersion
#endif

#define AppName "OmniForge"
#define AppPublisher "OmniForge"
#define AppExeName "omniforge.exe"

[Setup]
; Стабильный AppId: обновление установщиком заменяет существующую установку.
AppId={{9C6D2E54-7A3B-4F18-B0E2-6D4A1C8F5B37}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion} (сборка {#AppBuild})
AppPublisher={#AppPublisher}
VersionInfoProductName={#AppName}
VersionInfoProductTextVersion={#AppVersion} (build {#AppBuild})
VersionInfoDescription=OmniForge Setup
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
; Установка в профиль пользователя без прав администратора (autopf = LocalAppData\Programs).
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename={#OutputBaseFilename}
SetupIconFile=..\windows\runner\resources\app_icon.ico
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
UsePreviousAppDir=yes
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\{#AppExeName}

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "Создать ярлык на рабочем столе"; GroupDescription: "Дополнительные ярлыки:"; Flags: unchecked

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Excludes: "OmniForgeShellExt.dll"; Flags: ignoreversion recursesubdirs createallsubdirs
; COM-расширение Проводника (IExplorerCommand + IThumbnailProvider WIC).
Source: "{#StageDir}\OmniForgeShellExt.dll"; DestDir: "{app}"; Flags: ignoreversion

[Registry]
; Per-user (HKCU) регистрация COM-расширения — без прав администратора.
; Путь установки читает OmniForgeShellExt.dll (fallback — каталог DLL).
Root: HKCU; Subkey: "Software\OmniForge"; ValueType: string; ValueName: "InstallPath"; ValueData: "{app}"; Flags: uninsdeletekey

; CLSID OmniForgeExplorerCommand (IExplorerCommand + IEnumExplorerCommand).
Root: HKCU; Subkey: "Software\Classes\CLSID\{{B7E4C3A2-6F1D-4E8A-9C35-2D7A1F0B6E41}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\CLSID\{{B7E4C3A2-6F1D-4E8A-9C35-2D7A1F0B6E41}\InprocServer32"; ValueType: string; ValueName: ""; ValueData: "{app}\OmniForgeShellExt.dll"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\CLSID\{{B7E4C3A2-6F1D-4E8A-9C35-2D7A1F0B6E41}\InprocServer32"; ValueType: string; ValueName: "ThreadingModel"; ValueData: "Apartment"

; CLSID OmniForgeThumbnailProvider (IThumbnailProvider + IInitializeWithStream).
Root: HKCU; Subkey: "Software\Classes\CLSID\{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\CLSID\{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}\InprocServer32"; ValueType: string; ValueName: ""; ValueData: "{app}\OmniForgeShellExt.dll"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\CLSID\{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}\InprocServer32"; ValueType: string; ValueName: "ThreadingModel"; ValueData: "Apartment"

; IExplorerCommand регистрируется документированным значением ExplorerCommandHandler
; в ключе verb (ContextMenuHandlers предназначен для IContextMenu/IShellExtInit и с
; IExplorerCommand не работает). Отдельное имя verb, чтобы не конфликтовать с
; каскадным меню «OmniForge» (пайплайны пользователя).
Root: HKCU; Subkey: "Software\Classes\*\shell\OmniForgeQuick"; ValueType: string; ValueName: "MUIVerb"; ValueData: "OmniForge: быстрые действия"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\*\shell\OmniForgeQuick"; ValueType: string; ValueName: "Icon"; ValueData: "{app}\omniforge.exe"
Root: HKCU; Subkey: "Software\Classes\*\shell\OmniForgeQuick"; ValueType: string; ValueName: "ExplorerCommandHandler"; ValueData: "{{B7E4C3A2-6F1D-4E8A-9C35-2D7A1F0B6E41}"

; Миниатюры (IThumbnailProvider): jpg/png/bmp/gif/tif/tiff/webp. Обработчик
; использует WIC (те же системные кодеки), применяет EXIF-ориентацию и
; ограничивает сторону 256 px; при ошибке возвращает E_FAIL — Проводник
; показывает штатную иконку.
Root: HKCU; Subkey: "Software\Classes\SystemFileAssociations\.jpg\shellex\{{e357fccd-a995-4576-b01f-234630154e96}"; ValueType: string; ValueName: ""; ValueData: "{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\SystemFileAssociations\.jpeg\shellex\{{e357fccd-a995-4576-b01f-234630154e96}"; ValueType: string; ValueName: ""; ValueData: "{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\SystemFileAssociations\.png\shellex\{{e357fccd-a995-4576-b01f-234630154e96}"; ValueType: string; ValueName: ""; ValueData: "{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\SystemFileAssociations\.bmp\shellex\{{e357fccd-a995-4576-b01f-234630154e96}"; ValueType: string; ValueName: ""; ValueData: "{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\SystemFileAssociations\.gif\shellex\{{e357fccd-a995-4576-b01f-234630154e96}"; ValueType: string; ValueName: ""; ValueData: "{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\SystemFileAssociations\.tif\shellex\{{e357fccd-a995-4576-b01f-234630154e96}"; ValueType: string; ValueName: ""; ValueData: "{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\SystemFileAssociations\.tiff\shellex\{{e357fccd-a995-4576-b01f-234630154e96}"; ValueType: string; ValueName: ""; ValueData: "{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\SystemFileAssociations\.webp\shellex\{{e357fccd-a995-4576-b01f-234630154e96}"; ValueType: string; ValueName: ""; ValueData: "{{C3A9F1D4-2B6E-4C57-8A10-5E9D2F7C4B83}"; Flags: uninsdeletekey

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Comment: "OmniForge — офлайн-инструменты для документов"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "Запустить {#AppName}"; Flags: nowait postinstall skipifsilent
