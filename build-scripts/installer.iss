; Dropwith - installer Windows (x64)
; Compilado pelo workflow .github/workflows/windows.yml:
;   iscc /DMyAppVersion=1.0.0 build-scripts\installer.iss
; Entrada: build\windows\x64\runner\Release (flutter build windows --release)
; Saida:   build\installer\Dropwith-Setup-<versao>-x64.exe

#ifndef MyAppVersion
  #define MyAppVersion "0.0.0"
#endif
#define MyAppName "Dropwith"
#define MyAppExe "dropwith.exe"
#define SourceDir "..\build\windows\x64\runner\Release"

[Setup]
; NAO mudar o AppId: e o que permite ao Inno tratar upgrades.
AppId={{6B0E5C1F-6E0B-4C59-9B5D-3D2C6E1B7A41}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=Aptrue
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
; Admin e necessario para criar a regra da firewall.
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir=..\build\installer
OutputBaseFilename=Dropwith-Setup-{#MyAppVersion}-x64
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExe}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "portuguese"; MessagesFile: "compiler:Languages\Portuguese.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExe}"; Tasks: desktopicon

[Run]
; Regra por programa: cobre o TCP (transferencia, porta 48321 ou efemera) e o
; UDP (descoberta por multicast). So em redes privadas e de dominio.
Filename: "{sys}\netsh.exe"; \
  Parameters: "advfirewall firewall delete rule name=""{#MyAppName}"""; \
  Flags: runhidden; StatusMsg: "A configurar a firewall..."
Filename: "{sys}\netsh.exe"; \
  Parameters: "advfirewall firewall add rule name=""{#MyAppName}"" dir=in action=allow program=""{app}\{#MyAppExe}"" enable=yes profile=private,domain"; \
  Flags: runhidden; StatusMsg: "A configurar a firewall..."
Filename: "{app}\{#MyAppExe}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; \
  Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\netsh.exe"; \
  Parameters: "advfirewall firewall delete rule name=""{#MyAppName}"""; \
  Flags: runhidden; RunOnceId: "DropwithFirewall"
