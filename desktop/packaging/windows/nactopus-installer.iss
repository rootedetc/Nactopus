; Nactopus Installer per-user setup script for Inno Setup 6.3.2.
; Installs only desktop app files; never touches a NAC or device.
#ifndef AppVersion
  #define AppVersion "0.2.0"
#endif
#ifndef SourceDir
  #define SourceDir "."
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif
#ifndef OutputBaseFilename
  #define OutputBaseFilename "Nactopus-Installer-0.2.0-Windows-x64-setup"
#endif
#ifndef SetupIconFile
  #define SetupIconFile ""
#endif

[Setup]
AppId=design.nactopus.NactopusInstaller
AppName=Nactopus Installer
AppVersion={#AppVersion}
AppVerName=Nactopus Installer {#AppVersion}
AppPublisher=Nactopus
DefaultDirName={localappdata}\Programs\Nactopus Installer
DefaultGroupName=Nactopus Installer
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename={#OutputBaseFilename}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
UninstallDisplayName=Nactopus Installer
#if SetupIconFile != ""
SetupIconFile={#SetupIconFile}
#endif
VersionInfoVersion={#AppVersion}
VersionInfoProductName=Nactopus Installer
VersionInfoCompany=Nactopus
VersionInfoDescription=Nactopus desktop installer for a stationary, user-owned NAC

[Files]
Source: "{#SourceDir}\nactopus-installer.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\Resources\helper\nactopus-helper.exe"; DestDir: "{app}\Resources\helper"; Flags: ignoreversion
Source: "{#SourceDir}\nactopus-repo\*"; DestDir: "{app}\nactopus-repo"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Nactopus Installer"; Filename: "{app}\nactopus-installer.exe"
Name: "{autodesktop}\Nactopus Installer"; Filename: "{app}\nactopus-installer.exe"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional shortcuts:"; Flags: unchecked

[Run]
Filename: "{app}\nactopus-installer.exe"; Description: "Launch Nactopus Installer"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: filesandordirs; Name: "{app}"
