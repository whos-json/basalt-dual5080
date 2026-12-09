' basalt-watchdog-hidden.vbs - windowless launcher for basalt-watchdog.ps1.
'
' The BasaltWatchdog scheduled task runs this file with wscript instead of powershell
' directly. wscript is a GUI-subsystem app, so firing the task allocates no console of
' its own, and the watchdog powershell is started with window style 0 (hidden from
' process creation). Calling powershell.exe -WindowStyle Hidden from an interactive
' task is not enough on its own: conhost is attached at process creation, before that
' flag takes effect, so a console window flashes on the desktop on every per-minute
' tick. This wrapper removes the flash without changing any watchdog behavior.
'
' The watchdog logic, its logs and the restart path are unchanged; only the way the
' process is launched differs.
Option Explicit
Dim fso, sh, root, cmd
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
root = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & root & "\basalt-watchdog.ps1"""
sh.Run cmd, 0, False