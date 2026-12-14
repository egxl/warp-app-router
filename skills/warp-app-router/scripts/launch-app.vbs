Set shell = CreateObject("WScript.Shell")
Dim args, i
args = ""
For i = 0 To WScript.Arguments.Count - 1
  args = args & " """ & Replace(WScript.Arguments(i), """", """""") & """"
Next
psCmd = "powershell.exe -NoProfile -InputFormat None -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & shell.ExpandEnvironmentStrings("%LOCALAPPDATA%") & "\warp-proxy\launch-app.ps1""" & args
shell.Run psCmd, 0, False
