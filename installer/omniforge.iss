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
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Comment: "OmniForge — офлайн-инструменты для документов"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "Запустить {#AppName}"; Flags: nowait postinstall skipifsilent
