; Instalador de PipoBox para Windows 10/11 x64. Lo arma construir.sh.
Unicode true
!include "MUI2.nsh"
!include "x64.nsh"
!include "WinVer.nsh"

Name "PipoBox"
OutFile "${SALIDA}"
InstallDir "$PROGRAMFILES64\PipoBox"
RequestExecutionLevel admin
SetCompressor /SOLID lzma
!define UNINST "Software\Microsoft\Windows\CurrentVersion\Uninstall\PipoBox"

!define MUI_ICON "${ICONO}"
!define MUI_UNICON "${ICONO}"
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_FUNCTION Abrir
!define MUI_FINISHPAGE_RUN_TEXT "Abrir PipoBox"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "Spanish"

; Por el Explorador: así no hereda el permiso de administrador (que impediría arrastrar al DAW).
Function Abrir
  Exec '"$WINDIR\explorer.exe" "$INSTDIR\PipoBox.exe"'
FunctionEnd

Function .onInit
  ${IfNot} ${RunningX64}
  ${OrIfNot} ${AtLeastWin10}
    MessageBox MB_ICONSTOP "PipoBox necesita Windows 10 u 11 de 64 bits."
    Abort
  ${EndIf}
  SetRegView 64
FunctionEnd

Section "PipoBox"
  SetShellVarContext all
  SetOutPath "$INSTDIR"
  File /r "${APP}/*.*"
  WriteUninstaller "$INSTDIR\Desinstalar.exe"
  CreateShortcut "$SMPROGRAMS\PipoBox.lnk" "$INSTDIR\PipoBox.exe"
  CreateShortcut "$DESKTOP\PipoBox.lnk" "$INSTDIR\PipoBox.exe"
  WriteRegStr HKLM "Software\Classes\.pipobox" "" "PipoBox.Sesion"
  WriteRegStr HKLM "Software\Classes\PipoBox.Sesion" "" "Sesión de PipoBox"
  WriteRegStr HKLM "Software\Classes\PipoBox.Sesion\DefaultIcon" "" "$INSTDIR\PipoBox.exe,0"
  WriteRegStr HKLM "Software\Classes\PipoBox.Sesion\shell\open\command" "" '"$INSTDIR\PipoBox.exe" "%1"'
  WriteRegStr HKLM "${UNINST}" "DisplayName" "PipoBox"
  WriteRegStr HKLM "${UNINST}" "DisplayVersion" "1.0.0"
  WriteRegStr HKLM "${UNINST}" "DisplayIcon" "$INSTDIR\PipoBox.exe"
  WriteRegStr HKLM "${UNINST}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "${UNINST}" "UninstallString" '"$INSTDIR\Desinstalar.exe"'
  WriteRegDWORD HKLM "${UNINST}" "NoModify" 1
  WriteRegDWORD HKLM "${UNINST}" "NoRepair" 1
  System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0, p 0, p 0)'
SectionEnd

Function un.onInit
  SetRegView 64
FunctionEnd

Section "Uninstall"
  SetShellVarContext all
  !include "${LISTA}" ; borra solo lo instalado, nunca la carpeta entera
  Delete "$INSTDIR\Desinstalar.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\PipoBox.lnk"
  Delete "$DESKTOP\PipoBox.lnk"
  DeleteRegKey HKLM "Software\Classes\.pipobox"
  DeleteRegKey HKLM "Software\Classes\PipoBox.Sesion"
  DeleteRegKey HKLM "${UNINST}"
SectionEnd
