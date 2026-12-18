; Inno Setup script for ZiVRA (zvr) Windows 64-bit Installer
; Build with: iscc /DAppVersion=0.1.0 /DStagingDir=..\..\dist\win64 packaging\windows\zivra.iss

#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif

#ifndef StagingDir
  #define StagingDir "..\..\zig-out\bin"
#endif

#define AppName "ZiVRA"
#define AppPublisher "Ryuji-Kitamura"
#define AppURL "https://github.com/Ryuji-Kitamura/ZiVRA"
#define AppExeName "zvr.exe"

[Setup]
AppId={{8F4E6C2A-3B7D-4A91-9E12-7C5D8A3F1B04}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}
AppUpdatesURL={#AppURL}
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
AllowNoIcons=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\dist
OutputBaseFilename=ZiVRA-Setup-{#AppVersion}-win64
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
ChangesAssociations=yes
ChangesEnvironment=yes
PrivilegesRequiredOverridesAllowed=dialog

[Languages]
Name: "japanese"; MessagesFile: "compiler:Languages\Japanese.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "associate_vtk"; Description: "VTK / VTU / PVD ファイルを {#AppName} に関連付ける"; GroupDescription: "ファイル関連付け:"; Flags: checkedonce
Name: "add_to_path"; Description: "PATH 環境変数に追加する（CLI 利用向け）"; GroupDescription: "システム設定:"; Flags: unchecked

[Files]
Source: "{#StagingDir}\{#AppExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StagingDir}\ffmpeg.exe"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "..\..\assets\fonts\gen-interface-jp\OFL.txt"; DestDir: "{app}\licenses"; DestName: "GenInterfaceJP-OFL.txt"; Flags: ignoreversion

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{group}\{cm:UninstallProgram,{#AppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Registry]
; File associations for VTK / XML VTK / PVD
Root: HKA; Subkey: "Software\Classes\.vtk"; ValueType: string; ValueName: ""; ValueData: "ZiVRA.Dataset"; Flags: uninsdeletevalue; Tasks: associate_vtk
Root: HKA; Subkey: "Software\Classes\.vtu"; ValueType: string; ValueName: ""; ValueData: "ZiVRA.Dataset"; Flags: uninsdeletevalue; Tasks: associate_vtk
Root: HKA; Subkey: "Software\Classes\.vtp"; ValueType: string; ValueName: ""; ValueData: "ZiVRA.Dataset"; Flags: uninsdeletevalue; Tasks: associate_vtk
Root: HKA; Subkey: "Software\Classes\.vti"; ValueType: string; ValueName: ""; ValueData: "ZiVRA.Dataset"; Flags: uninsdeletevalue; Tasks: associate_vtk
Root: HKA; Subkey: "Software\Classes\.vts"; ValueType: string; ValueName: ""; ValueData: "ZiVRA.Dataset"; Flags: uninsdeletevalue; Tasks: associate_vtk
Root: HKA; Subkey: "Software\Classes\.vtr"; ValueType: string; ValueName: ""; ValueData: "ZiVRA.Dataset"; Flags: uninsdeletevalue; Tasks: associate_vtk
Root: HKA; Subkey: "Software\Classes\.pvd"; ValueType: string; ValueName: ""; ValueData: "ZiVRA.Dataset"; Flags: uninsdeletevalue; Tasks: associate_vtk
Root: HKA; Subkey: "Software\Classes\ZiVRA.Dataset"; ValueType: string; ValueName: ""; ValueData: "ZiVRA 3D Scientific Dataset"; Flags: uninsdeletekey; Tasks: associate_vtk
Root: HKA; Subkey: "Software\Classes\ZiVRA.Dataset\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#AppExeName},0"; Tasks: associate_vtk
Root: HKA; Subkey: "Software\Classes\ZiVRA.Dataset\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExeName}"" ""%1"""; Tasks: associate_vtk

; Optional PATH entry
Root: HKA; Subkey: "Environment"; ValueType: expandsz; ValueName: "Path"; ValueData: "{olddata};{app}"; Check: NeedsAddPath(ExpandConstant('{app}')); Tasks: add_to_path

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(AppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[Code]
function NeedsAddPath(Param: string): boolean;
var
  OrigPath: string;
begin
  if not RegQueryStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', OrigPath) then
  begin
    Result := True;
    exit;
  end;
  Result := Pos(';' + Param + ';', ';' + OrigPath + ';') = 0;
end;
