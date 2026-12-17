[Setup]
AppId={{D412D442-7B0A-40CA-B236-50CE0229A2E1}
AppName=MarkiNotes
AppVersion={#ReleaseVersion}
DefaultDirName={localappdata}\Programs\MarkiNotes
PrivilegesRequired=lowest
MinVersion=10.0.22621
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
DisableProgramGroupPage=yes
UninstallDisplayIcon={app}\MarkiNotes.exe
SetupIconFile={#Payload}\Assets\MarkiNotes.ico
OutputDir={#ReleaseOutput}
OutputBaseFilename=MarkiNotes-{#ReleaseVersion}-Windows-x64-Setup
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
RestartApplications=no
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "{#Payload}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\MarkiNotes"; Filename: "{app}\MarkiNotes.exe"; WorkingDir: "{app}"
Name: "{userdesktop}\MarkiNotes"; Filename: "{app}\MarkiNotes.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\MarkiNotes.exe"; Description: "Launch MarkiNotes"; Flags: nowait postinstall skipifsilent
