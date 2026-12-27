Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")
orbitDir = fso.GetParentFolderName(WScript.ScriptFullName)
repoRoot = fso.GetParentFolderName(orbitDir)
psScript = fso.BuildPath(orbitDir, "orbitdesk.ps1")
shell.CurrentDirectory = repoRoot
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & psScript & """"
exitCode = shell.Run(cmd, 0, True)
If exitCode <> 0 Then
  MsgBox "OrbitDesk Pool failed to launch (exit code " & exitCode & ")." & vbCrLf & "See .t3\orbitdesk-last.log", 16, "OrbitDesk Pool"
End If
