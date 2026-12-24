; Cross-platform packaging of the same self-contained WPF output as Tally.iss.
Unicode true
!include MUI2.nsh
!include x64.nsh
!include LogicLib.nsh
Name "Tally ${VERSION}"
OutFile "${OUTPUT}"
InstallDir "$PROGRAMFILES64\Tally"
RequestExecutionLevel admin
SetCompressor /SOLID lzma
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\app.tally.desktop"
!define MUI_ICON "../Resources/DingPin.ico"
!define MUI_ABORTWARNING
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"
Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "Tally requires Windows x64."
    Abort
  ${EndIf}
  SetRegView 64
  ReadRegStr $0 HKLM "${UNINSTALL_KEY}" "InstallLocation"
  ${If} $0 != ""
    StrCpy $INSTDIR $0
  ${EndIf}
FunctionEnd
Section "Tally" Main
  SectionIn RO
  SetOutPath "$INSTDIR"
  SetShellVarContext all
  ; Existing services and login tasks may still launch the original apphost path.
  ${If} ${FileExists} "$INSTDIR\DingPin.exe"
  ${AndIf} ${FileExists} "$INSTDIR\DingPin.runtimeconfig.json"
    File /oname=DingPin.exe "${SOURCE}/Tally.exe"
    WriteRegDWORD HKLM "${UNINSTALL_KEY}" "LegacyAppHost" 1
  ${EndIf}
  File /r "${SOURCE}/*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\Tally.lnk" "$INSTDIR\Tally.exe"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "DisplayName" "Tally"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\Tally.exe"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "UninstallString" '$\"$INSTDIR\Uninstall.exe$\"'
SectionEnd
Section /o "Desktop shortcut"
  CreateShortcut "$DESKTOP\Tally.lnk" "$INSTDIR\Tally.exe"
SectionEnd
Section /o "Tally Background Service"
  ExecWait '$\"$INSTDIR\Tally.exe$\" --install-service'
SectionEnd
Section "Uninstall"
  SetShellVarContext all
  SetRegView 64
  ExecWait '$\"$INSTDIR\Tally.exe$\" --uninstall-service'
  Delete "$SMPROGRAMS\Tally.lnk"
  Delete "$DESKTOP\Tally.lnk"
  ReadRegDWORD $0 HKLM "${UNINSTALL_KEY}" "LegacyAppHost"
  ${If} $0 == 1
    Delete "$INSTDIR\DingPin.exe"
  ${EndIf}
  DeleteRegKey HKLM "${UNINSTALL_KEY}"
  !include "${REMOVE_FILES}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
