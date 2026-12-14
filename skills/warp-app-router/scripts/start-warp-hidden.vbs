Option Explicit

Dim shell, dir, cmd
Set shell = CreateObject("WScript.Shell")
dir = shell.Environment("PROCESS")("WARP_APP_ROUTER_DIR")
If Len(dir) = 0 Then dir = shell.ExpandEnvironmentStrings("%LOCALAPPDATA%") & "\warp-proxy"

shell.CurrentDirectory = dir
cmd = """" & dir & "\wireproxy.exe"" -c """ & dir & "\wireproxy.conf"" -i 127.0.0.1:40002 -s"
shell.Run cmd, 0, False
