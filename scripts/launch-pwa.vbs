Option Explicit

If WScript.Arguments.Count <> 2 Then WScript.Quit 1

Dim shell, files, powershell, command
Set shell = CreateObject("WScript.Shell")
Set files = CreateObject("Scripting.FileSystemObject")
shell.CurrentDirectory = files.GetParentFolderName(WScript.ScriptFullName)
powershell = shell.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"

' This short-lived shim's process environment is what the launcher inherits.
Dim environment, keys, entry, separator, key
Set environment = shell.Environment("Process")
Set keys = CreateObject("Scripting.Dictionary")
For Each entry In environment
    separator = InStr(entry, "=")
    If separator > 1 Then
        key = Left(entry, separator - 1)
        If UCase(Left(key, 6)) = "EIGHT_" Then keys(key) = True
    End If
Next
For Each key In keys.Keys
    environment.Remove key
Next

' The shortcut carries the browser path and arguments as Base64 so Run cannot
' expand percent signs or reinterpret the browser's quoting.
command = """" & powershell & """ -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass" & _
    " -File .\app-control.ps1 launch -FromShortcut -BrowserPathBase64 " & WScript.Arguments(0) & _
    " -BrowserArgumentsBase64 " & WScript.Arguments(1)
shell.Run command, 0, False
