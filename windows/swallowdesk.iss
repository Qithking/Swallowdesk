; Swallowdesk Windows 安装包脚本（Inno Setup 6）
; CI 调用（release.yml build-windows job，/O 覆盖输出目录）：
;   iscc /DAPP_VERSION=1.0.1 /DTAG=v1.0.1 /Orelease_dist windows\swallowdesk.iss
; 版本口径：tag v*.*.* → APP_VERSION = tag 去掉 v 前缀；预发布 tag（v1.0.3-beta.1）
; 原样保留（用户要求：是 1.0.3-beta.1 就是 1.0.3-beta.1，不做数字派生/回退）。
; AppVersion 与「产品版本」文本（Inno 缺省取 AppVersion）= 完整 beta 语义。
; 不设 VersionInfoVersion：Windows PE 文件版本字段只能 4 段纯数字、无法承载
; beta 后缀；Inno 源码实证该指令缺省时不校验（2026-12-08 CI 失败根因 = 显式
; 传了 1.0.3-beta.1.0）；TAG 原样进资产名 swallowdesk-{TAG}-windows-x64-setup.exe
; AppId 固定 GUID：升级/重装时识别同一产品（覆盖安装 + 卸载入口一致）

#ifndef APP_VERSION
  #define APP_VERSION "0.0.0"
#endif
#ifndef TAG
  #define TAG "dev"
#endif

[Setup]
AppId={{D4C1A8F3-92C1-4E7B-B3A2-1F0E5D6C7A89}
AppName=Swallowdesk
AppVersion={#APP_VERSION}
AppPublisher=Qithking
; {autopf} = C:\Program Files（64 位安装模式）
DefaultDirName={autopf}\Swallowdesk
DefaultGroupName=Swallowdesk
DisableProgramGroupPage=yes
OutputBaseFilename=swallowdesk-{#TAG}-windows-x64-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; 64 位安装模式（x64 兼容 Inno 6.x 全系；6.3+ 新写法 x64compatible 有弃用兼容层）
ArchitecturesInstallIn64BitMode=x64
UninstallDisplayIcon={app}\swallowdesk.exe

[Languages]
; 简体中文语言文件收进仓库：Inno 官方安装包（含 choco innosetup）默认语言集不含
; 简体中文，CI runner 的安装目录内无此文件（2026-12-07 CI 失败根因）。
; 来源：jrsoftware issrc main Files/Languages/ChineseSimplified.isl（6.5.0+ 口径）。
; MessagesFile 相对路径基于脚本目录（windows/）
Name: "chinesesimplified"; MessagesFile: "languages\ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; \
    GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; 打包 Flutter Release 全量（exe + flutter_windows.dll + fabric_flutter.dll + data/ 等）；
; Source 相对路径基于本脚本所在目录（windows/），故带 ..\ 前缀
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; \
    Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Swallowdesk"; Filename: "{app}\swallowdesk.exe"
Name: "{autodesktop}\Swallowdesk"; Filename: "{app}\swallowdesk.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\swallowdesk.exe"; Description: "{cm:LaunchProgram,Swallowdesk}"; \
    Flags: nowait postinstall skipifsilent
