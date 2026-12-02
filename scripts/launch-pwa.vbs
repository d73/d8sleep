Option Explicit

If WScript.Arguments.Count <> 2 Then WScript.Quit 1

Dim shell, files, powershell, command
Set shell = CreateObject("WScript.Shell")
Set files = CreateObject("Scripting.FileSystemObject")
shell.CurrentDirectory = files.GetParentFolderName(WScript.ScriptFullName)
powershell = shell.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"

' The shortcut carries the browser path and arguments as Base64 so Run cannot
' expand percent signs or reinterpret the browser's quoting.
command = """" & powershell & """ -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass" & _
    " -File .\app-control.ps1 launch -BrowserPathBase64 " & WScript.Arguments(0) & _
    " -BrowserArgumentsBase64 " & WScript.Arguments(1)
shell.Run command, 0, False
