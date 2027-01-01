# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# The MCP server installer, shared by register-mcp.ps1 and package-windows.ps1
# (dot-sourced; it defines functions only). It ships in the package beside
# register-mcp.ps1.

# Reads the headers of $Path and says whether it is a program image Windows
# can run on this machine: 'MZ', an e_lfanew inside the file, 'PE\0\0', a
# 64-bit optional header, an executable (not a DLL) and a Machine of this
# OS's architecture (AMD64 0x8664 or ARM64 0xAA64; ARM64 Windows also runs
# AMD64 images). Starts nothing. Returns @{ Ok; Error }. Never throws.
# Anything that may start a file checks it with this first: a file that is
# not an image (text, a half-written copy, a wrong-architecture build) must
# be refused here, never handed to CreateProcess, which can show a dialog.
function Test-RunnableImage([string]$Path) {
  $fs = $null
  try {
    $fs = [IO.File]::Open($Path, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
    $len = $fs.Length
    if ($len -lt 64) { return @{ Ok = $false; Error = 'too short to be a program image' } }
    $head = New-Object byte[] 64
    if ($fs.Read($head, 0, 64) -ne 64) { return @{ Ok = $false; Error = 'too short to be a program image' } }
    if ($head[0] -ne 0x4D -or $head[1] -ne 0x5A) { return @{ Ok = $false; Error = 'no MZ header' } }
    $lfanew = [BitConverter]::ToInt32($head, 0x3C)
    # The PE header (signature, file header, the optional header's magic) must lie inside the file.
    if ($lfanew -lt 64 -or $lfanew -gt $len - 26) { return @{ Ok = $false; Error = 'the PE header offset is outside the file' } }
    [void]$fs.Seek($lfanew, 'Begin')
    $pe = New-Object byte[] 26
    if ($fs.Read($pe, 0, 26) -ne 26) { return @{ Ok = $false; Error = 'the PE header is cut short' } }
    if ($pe[0] -ne 0x50 -or $pe[1] -ne 0x45 -or $pe[2] -ne 0 -or $pe[3] -ne 0) { return @{ Ok = $false; Error = 'no PE signature' } }
    $machine = [BitConverter]::ToUInt16($pe, 4)
    $characteristics = [BitConverter]::ToUInt16($pe, 22)
    $magic = [BitConverter]::ToUInt16($pe, 24)
    $os = $null
    try { $os = [string][Runtime.InteropServices.RuntimeInformation]::OSArchitecture } catch { }
    if (-not $os) { $os = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE } }
    $ok = switch -Regex ($os) {
      '^(X64|AMD64)$' { @(0x8664) }
      '^ARM64$' { @(0xAA64, 0x8664) }
      default { @() }
    }
    if (-not $ok) { return @{ Ok = $false; Error = "this OS's architecture ($os) is not one a Noted server runs on" } }
    if ($ok -notcontains [int]$machine) { return @{ Ok = $false; Error = ('the image is for machine 0x{0:X4}, not this OS ({1})' -f $machine, $os) } }
    if ($magic -ne 0x20B) { return @{ Ok = $false; Error = 'not a 64-bit (PE32+) image' } }
    if (($characteristics -band 0x0002) -eq 0 -or ($characteristics -band 0x2000) -ne 0) { return @{ Ok = $false; Error = 'not an executable image' } }
    # The optional header and the section table lie inside the file, and every
    # section's raw data too: a copy cut short is refused, not started.
    $nSections = [BitConverter]::ToUInt16($pe, 6)
    $optSize = [BitConverter]::ToUInt16($pe, 20)
    $tableAt = [long]$lfanew + 24 + $optSize
    if ($optSize -lt 112 -or $nSections -lt 1 -or $nSections -gt 96) { return @{ Ok = $false; Error = 'the PE header is not valid (optional header or section count)' } }
    if ($tableAt + 40L * $nSections -gt $len) { return @{ Ok = $false; Error = 'the optional header or section table is cut short' } }
    [void]$fs.Seek($tableAt, 'Begin')
    $table = New-Object byte[] (40 * $nSections)
    if ($fs.Read($table, 0, $table.Length) -ne $table.Length) { return @{ Ok = $false; Error = 'the section table is cut short' } }
    for ($i = 0; $i -lt $nSections; $i++) {
      $rawSize = [long][BitConverter]::ToUInt32($table, 40 * $i + 16)
      $rawPtr = [long][BitConverter]::ToUInt32($table, 40 * $i + 20)
      if ($rawSize -gt 0 -and $rawPtr + $rawSize -gt $len) { return @{ Ok = $false; Error = "section $i is cut short (its data ends beyond the end of the file)" } }
    }
    return @{ Ok = $true; Error = $null }
  } catch {
    return @{ Ok = $false; Error = "cannot read it: $($_.Exception.Message)" }
  } finally {
    if ($fs) { $fs.Dispose() }
  }
}

# Starts the program in $Psi, the one way a script in this folder starts one:
# refuses (throws, starts nothing) a file Test-RunnableImage does not pass,
# sets the error mode SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX |
# SEM_NOOPENFILEERRORBOX (0x8003) in this process before CreateProcess, so
# the child inherits it (CREATE_DEFAULT_ERROR_MODE is not passed) and a
# failed start is an exception here, never a Windows dialog, and puts the
# old mode back afterwards. Returns the process; throws on a refusal or a
# failed start.
function Start-CheckedProcess([Diagnostics.ProcessStartInfo]$Psi) {
  $check = Test-RunnableImage $Psi.FileName
  if (-not $check.Ok) { throw "refusing to start '$($Psi.FileName)': $($check.Error)" }
  if (-not ('NotedErrorMode' -as [type])) {
    Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class NotedErrorMode { [DllImport("kernel32.dll")] public static extern uint SetErrorMode(uint mode); }'
  }
  $old = [NotedErrorMode]::SetErrorMode(0x8003)
  try {
    [void][NotedErrorMode]::SetErrorMode($old -bor 0x8003)
    [Diagnostics.Process]::Start($Psi)
  } finally {
    [void][NotedErrorMode]::SetErrorMode($old)
  }
}

# Asks the server at $Exe who it is: starts it with $EmptyDir as its data
# folder, alias folder, APPDATA and LOCALAPPDATA (so nothing real is read),
# sends `initialize` and reads the answer. Returns @{ Ok; Name; Version;
# Error }. Never throws; kills only the process it started and removes
# $EmptyDir afterwards. A file that is not a program image for this machine
# (Test-RunnableImage) is not started at all: Error says it is not a Noted
# server executable. It is started only through Start-CheckedProcess.
function Get-McpServerVersion([string]$Exe, [string]$EmptyDir, [int]$TimeoutSec = 10) {
  $p = $null
  try {
    $image = Test-RunnableImage $Exe
    if (-not $image.Ok) { return @{ Ok = $false; Error = "not a Noted server executable ($($image.Error))" } }
    New-Item -ItemType Directory -Force $EmptyDir | Out-Null
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = "--data-dir `"$EmptyDir`" --alias-dir `"$EmptyDir`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.EnvironmentVariables['APPDATA'] = $EmptyDir
    $psi.EnvironmentVariables['LOCALAPPDATA'] = $EmptyDir
    $p = Start-CheckedProcess $psi
    $null = $p.StandardError.ReadToEndAsync()
    $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"noted-install","version":"1"}}}')
    $p.StandardInput.Flush()
    $task = $p.StandardOutput.ReadLineAsync()
    if (-not $task.Wait($TimeoutSec * 1000)) { return @{ Ok = $false; Error = 'no answer to initialize' } }
    $line = $task.Result
    if (-not $line) { return @{ Ok = $false; Error = 'the server closed its output without answering' } }
    # ConvertFrom-Json: both Windows PowerShell and PowerShell 7 have it.
    $info = ($line | ConvertFrom-Json).result.serverInfo
    if (-not $info) { return @{ Ok = $false; Error = 'the answer has no serverInfo' } }
    return @{ Ok = $true; Name = [string]$info.name; Version = [string]$info.version; Error = $null }
  } catch {
    return @{ Ok = $false; Error = $_.Exception.Message }
  } finally {
    if ($p) {
      try { $p.StandardInput.Close() } catch { }
      try { if (-not $p.WaitForExit(2000)) { $p.Kill(); [void]$p.WaitForExit(2000) } } catch { }
      try { $p.Dispose() } catch { }
    }
    try { Remove-ProbeFolder $EmptyDir } catch { }
  }
}

# Deletes what a probed server left in its own folder, without following a link
# (a link is removed, never what it points to), then the folder itself, only if
# nothing else is in it. Never throws.
function Remove-ProbeFolder([string]$Dir) {
  try {
    if (-not [IO.Directory]::Exists($Dir)) { return }
    foreach ($e in @((New-Object IO.DirectoryInfo $Dir).GetFileSystemInfos())) {
      $link = ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0
      if ($e -is [IO.DirectoryInfo]) {
        if ($link) { [IO.Directory]::Delete($e.FullName) } else { Remove-ProbeFolder $e.FullName }
      } else { [IO.File]::Delete($e.FullName) }
    }
    [IO.Directory]::Delete($Dir)
  } catch { }
}

# --- Held files ---------------------------------------------------------
# One rule over every file the installer decides about (H1-H4): a file is held
# before anything is decided about it, and every later read, rename and delete
# goes through that hold; a file is never acted on by name after a check.
# .NET cannot rename or delete through an open handle (File.Move, File.Delete
# and File.Replace act by path, and FileOptions.DeleteOnClose deletes on any
# close), so the type below is compiled once with Add-Type. Windows only.
#   Hold-to-act (HoldToAct): GENERIC_READ and DELETE, for the files the run may
#     rename or delete (the installer's own names in the held MCP folder, the
#     config temp file, .displaced). Refuses a reparse point, a directory, a
#     file with more than one link and a file outside the held folder.
#   Hold-to-read (HoldToRead): GENERIC_READ, share READ, for every other file a
#     decision reads (it needs no delete right, so it works in a read-only
#     package or in Program Files).
function Get-NotedHeldFileSource {
@'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.Win32.SafeHandles;

public class NotedRefusedException : IOException {
  public NotedRefusedException(string message) : base(message) { }
}

public class NotedRead {
  public byte[] Bytes;
  public string Identity;
}

public sealed class NotedHold : IDisposable {
  public string Path;
  public string Folder;
  public string Name;
  public string Identity;
  public bool CanAct;
  // True while the handle has DELETE access (a rename or delete goes through
  // it). A hold of an executable starts without it: a program that opens its
  // own file (a Dart executable reads its snapshot from itself) shares READ and
  // WRITE only, and a handle with DELETE access makes that open fail.
  public bool Acting;
  public bool IsFolder;
  public bool IsDisposed;
  public string LastHash;
  public SafeFileHandle Handle;
  public FileStream Stream;

  public long Length { get { return Stream == null ? 0 : Stream.Length; } }

  public string Hash() {
    Stream.Position = 0;
    byte[] h;
    using (SHA256 sha = SHA256.Create()) { h = sha.ComputeHash(Stream); }
    Stream.Position = 0;
    LastHash = BitConverter.ToString(h).Replace("-", "");
    return LastHash;
  }

  public byte[] ReadAll() {
    Stream.Position = 0;
    MemoryStream ms = new MemoryStream();
    Stream.CopyTo(ms);
    Stream.Position = 0;
    return ms.ToArray();
  }

  public void Dispose() {
    if (IsDisposed) return;
    IsDisposed = true;
    if (Stream != null) Stream.Dispose();
    else if (Handle != null) Handle.Dispose();
  }
}

public static class NotedHeldFile {
  // Tests only: use the classic delete (the name lingers while another handle is open).
  public static bool ForceClassicDelete;

  const uint GENERIC_READ = 0x80000000;
  const uint GENERIC_WRITE = 0x40000000;
  const uint DELETE = 0x00010000;
  const uint FILE_LIST_DIRECTORY = 0x1;
  const uint FILE_READ_ATTRIBUTES = 0x80;
  const uint SHARE_READ = 1;
  const uint SHARE_WRITE = 2;
  const uint SHARE_DELETE = 4;
  const uint CREATE_NEW = 1;
  const uint OPEN_EXISTING = 3;
  const uint OPEN_ALWAYS = 4;
  const uint FLAG_BACKUP = 0x02000000;
  const uint FLAG_REPARSE = 0x00200000;
  const uint ATTR_NORMAL = 0x80;
  const uint ATTR_DIR = 0x10;
  const uint ATTR_REPARSE = 0x400;

  [StructLayout(LayoutKind.Sequential)]
  struct ByHandleInfo {
    public uint Attributes;
    public System.Runtime.InteropServices.ComTypes.FILETIME Created;
    public System.Runtime.InteropServices.ComTypes.FILETIME Accessed;
    public System.Runtime.InteropServices.ComTypes.FILETIME Written;
    public uint Volume;
    public uint SizeHigh;
    public uint SizeLow;
    public uint Links;
    public uint IndexHigh;
    public uint IndexLow;
  }

  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool GetFileInformationByHandle(SafeFileHandle handle, out ByHandleInfo info);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern uint GetFinalPathNameByHandleW(SafeFileHandle handle, StringBuilder buffer, uint length, uint flags);
  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool SetFileInformationByHandle(SafeFileHandle handle, int infoClass, IntPtr buffer, uint size);

  static Win32Exception Last() { return new Win32Exception(Marshal.GetLastWin32Error()); }

  static ByHandleInfo Info(SafeFileHandle h) {
    ByHandleInfo info;
    if (!GetFileInformationByHandle(h, out info)) throw Last();
    return info;
  }

  static string Id(ByHandleInfo i) {
    return i.Volume.ToString("x8") + ":" + i.IndexHigh.ToString("x8") + i.IndexLow.ToString("x8");
  }

  static string FinalPath(SafeFileHandle h) {
    StringBuilder sb = new StringBuilder(1024);
    uint n = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0);
    if (n == 0) throw Last();
    if (n > sb.Capacity) {
      sb = new StringBuilder((int)n + 1);
      n = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0);
      if (n == 0) throw Last();
    }
    string p = sb.ToString();
    if (p.StartsWith(@"\\?\UNC\")) return @"\\" + p.Substring(8);
    if (p.StartsWith(@"\\?\")) return p.Substring(4);
    return p;
  }

  static void CheckName(string name) {
    if (string.IsNullOrEmpty(name) || name == "." || name == ".." || name.IndexOfAny(new char[] { '\\', '/', ':' }) >= 0)
      throw new NotedRefusedException("'" + name + "' is not a name inside the held folder");
  }

  static NotedHold Wrap(SafeFileHandle h, string folder, string name, string path, bool canAct, ByHandleInfo info) {
    NotedHold r = new NotedHold();
    r.Handle = h;
    r.Folder = folder;
    r.Name = name;
    r.Path = path;
    r.CanAct = canAct;
    r.Identity = Id(info);
    r.Stream = new FileStream(h, FileAccess.Read, 4096, false);
    return r;
  }

  // The kind and boundary checks of every hold-to-act (H4).
  static void CheckAct(SafeFileHandle h, ByHandleInfo info, string folderPath, string name, out string finalPath) {
    if ((info.Attributes & ATTR_REPARSE) != 0) throw new NotedRefusedException(name + " is a link (reparse point)");
    if ((info.Attributes & ATTR_DIR) != 0) throw new NotedRefusedException(name + " is a directory");
    if (info.Links != 1) throw new NotedRefusedException(name + " has " + info.Links + " links");
    finalPath = FinalPath(h);
    string parent = System.IO.Path.GetDirectoryName(finalPath);
    if (!string.Equals(parent, folderPath, StringComparison.OrdinalIgnoreCase))
      throw new NotedRefusedException(name + " is not directly inside " + folderPath + " (it resolves to " + finalPath + ")");
  }

  // Reopens the held file by name with $access (share READ), after closing the
  // current handle, and requires the same file (identity) with the same bytes
  // (the hash this hold took). Nothing can write to it meanwhile (the old handle
  // shared READ only); the identity and hash close the gap in which another
  // program could rename it away or put other bytes in its place. On a failure
  // to open, the file is reopened as it was held, if it can be, and the error is
  // thrown; a hold that cannot be recovered is closed (IsDisposed).
  // Tests only: called after the handle was closed and before the file is
  // opened again, with the path and whether DELETE access is asked for.
  public static Action<string, bool> ReopenHook;
  static void Reopen(NotedHold h, bool acting) {
    string want = h.LastHash != null ? h.LastHash : h.Hash();
    string path = h.Folder + "\\" + h.Name;
    h.Stream.Dispose();
    h.Stream = null;
    h.Handle = null;
    if (ReopenHook != null) ReopenHook(path, acting);
    SafeFileHandle n = CreateFileW(path, acting ? (GENERIC_READ | DELETE) : GENERIC_READ, SHARE_READ, IntPtr.Zero, OPEN_EXISTING, FLAG_REPARSE, IntPtr.Zero);
    int err = 0;
    bool fell = false;
    if (n.IsInvalid) {
      // Not opened with DELETE access (another program has the file open
      // meanwhile): hold it as it was held, and report the error.
      err = Marshal.GetLastWin32Error();
      n = CreateFileW(path, GENERIC_READ, SHARE_READ, IntPtr.Zero, OPEN_EXISTING, FLAG_REPARSE, IntPtr.Zero);
      fell = true;
    }
    bool ok = false;
    try {
      if (n.IsInvalid) throw new NotedRefusedException(h.Name + " could not be held again after it was released");
      h.Handle = n;
      ByHandleInfo info = Info(n);
      string fp;
      CheckAct(n, info, h.Folder, h.Name, out fp);
      if (Id(info) != h.Identity) throw new NotedRefusedException(h.Name + " is no longer the file that was held");
      h.Stream = new FileStream(n, FileAccess.Read, 4096, false);
      string got = h.Hash();
      if (got != want) throw new NotedRefusedException(h.Name + " has other bytes than the ones that were checked");
      h.Acting = acting && !fell;
      ok = true;
    } finally {
      if (!ok) h.Dispose();
    }
    if (fell) throw new Win32Exception(err);
  }

  // Gives the hold DELETE access (a rename or delete goes through it).
  static void EnsureActing(NotedHold h) {
    if (!h.CanAct) throw new NotedRefusedException("not held to act");
    if (!h.Acting) Reopen(h, true);
  }

  // Takes DELETE access away again (the hold keeps the file from being
  // renamed, deleted or written, and the file can be started).
  public static void ReleaseDelete(NotedHold h) {
    if (h.Acting) Reopen(h, false);
  }

  // The folder, held so it cannot be renamed or removed; its final path is the
  // boundary every other hold is checked against. Refuses a reparse point.
  public static NotedHold HoldFolder(string dir) { return Folder(dir, 0); }

  // The same, with DELETE access, so RemoveFolder can remove it through the hold.
  public static NotedHold HoldFolderToRemove(string dir) { return Folder(dir, DELETE); }

  static NotedHold Folder(string dir, uint more) {
    SafeFileHandle h = CreateFileW(dir, FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES | more, SHARE_READ | SHARE_WRITE, IntPtr.Zero, OPEN_EXISTING, FLAG_BACKUP | FLAG_REPARSE, IntPtr.Zero);
    if (h.IsInvalid) throw Last();
    try {
      ByHandleInfo info = Info(h);
      if ((info.Attributes & ATTR_REPARSE) != 0) throw new NotedRefusedException(dir + " is a link (reparse point)");
      if ((info.Attributes & ATTR_DIR) == 0) throw new NotedRefusedException(dir + " is not a folder");
      NotedHold r = new NotedHold();
      r.Handle = h;
      r.Path = FinalPath(h);
      r.Folder = r.Path;
      r.Name = "";
      r.IsFolder = true;
      r.Identity = Id(info);
      return r;
    } catch {
      h.Dispose();
      throw;
    }
  }

  public static NotedHold HoldToAct(NotedHold folder, string name, bool exe) {
    CheckName(name);
    string path = folder.Path + "\\" + name;
    // An executable is held without DELETE access (share READ), so it can be
    // started while held; the first rename or delete through the hold gives it
    // DELETE access (EnsureActing), checked to be the same file with the same
    // bytes. Any other file is held with DELETE access at once, sharing nothing.
    SafeFileHandle h = CreateFileW(path, exe ? GENERIC_READ : (GENERIC_READ | DELETE), exe ? SHARE_READ : 0, IntPtr.Zero, OPEN_EXISTING, FLAG_REPARSE, IntPtr.Zero);
    if (h.IsInvalid) throw Last();
    try {
      ByHandleInfo info = Info(h);
      string fp;
      CheckAct(h, info, folder.Path, name, out fp);
      NotedHold r = Wrap(h, folder.Path, name, fp, true, info);
      r.Acting = !exe;
      return r;
    } catch {
      h.Dispose();
      throw;
    }
  }

  public static NotedHold HoldToRead(string path) {
    SafeFileHandle h = CreateFileW(path, GENERIC_READ, SHARE_READ, IntPtr.Zero, OPEN_EXISTING, ATTR_NORMAL, IntPtr.Zero);
    if (h.IsInvalid) throw Last();
    try {
      ByHandleInfo info = Info(h);
      if ((info.Attributes & ATTR_DIR) != 0) throw new NotedRefusedException(path + " is a directory");
      return Wrap(h, System.IO.Path.GetDirectoryName(path), System.IO.Path.GetFileName(path), path, false, info);
    } catch {
      h.Dispose();
      throw;
    }
  }

  // A program, held for writing with no sharing, so this fails while it runs (a
  // running program can be opened to delete). Held to act from the start.
  public static NotedHold HoldProgram(NotedHold folder, string name) {
    CheckName(name);
    string path = folder.Path + "\\" + name;
    SafeFileHandle h = CreateFileW(path, GENERIC_READ | GENERIC_WRITE | DELETE, 0, IntPtr.Zero, OPEN_EXISTING, FLAG_REPARSE, IntPtr.Zero);
    if (h.IsInvalid) throw Last();
    try {
      ByHandleInfo info = Info(h);
      string fp;
      CheckAct(h, info, folder.Path, name, out fp);
      NotedHold r = Wrap(h, folder.Path, name, fp, true, info);
      r.Acting = true;
      return r;
    } catch {
      h.Dispose();
      throw;
    }
  }

  // The install lock: an empty file, held with no sharing.
  public static NotedHold OpenLock(NotedHold folder) {
    string name = "noted_mcp.install.lock";
    string path = folder.Path + "\\" + name;
    SafeFileHandle h = CreateFileW(path, GENERIC_READ | GENERIC_WRITE | DELETE, 0, IntPtr.Zero, OPEN_ALWAYS, FLAG_REPARSE, IntPtr.Zero);
    if (h.IsInvalid) throw Last();
    try {
      ByHandleInfo info = Info(h);
      string fp;
      CheckAct(h, info, folder.Path, name, out fp);
      NotedHold r = Wrap(h, folder.Path, name, fp, true, info);
      r.Acting = true;
      if (r.Stream.Length != 0) throw new NotedRefusedException(name + " is not empty");
      return r;
    } catch {
      h.Dispose();
      throw;
    }
  }

  static string Write(NotedHold folder, string name, byte[] bytes, NotedHold src) {
    CheckName(name);
    string path = folder.Path + "\\" + name;
    SafeFileHandle h = CreateFileW(path, GENERIC_WRITE, 0, IntPtr.Zero, CREATE_NEW, ATTR_NORMAL, IntPtr.Zero);
    if (h.IsInvalid) throw Last();
    using (FileStream fs = new FileStream(h, FileAccess.Write, 4096, false)) {
      if (bytes != null) fs.Write(bytes, 0, bytes.Length);
      else {
        src.Stream.Position = 0;
        src.Stream.CopyTo(fs);
        src.Stream.Position = 0;
      }
      fs.Flush(true);
      return Id(Info(h));
    }
  }

  // Creates a new file (it must not exist), writes and flushes it through its
  // own write handle, closes that handle and returns the file's identity. The
  // write handle is never the hold; the caller takes HoldToAct and requires
  // this identity.
  public static string CreateBytes(NotedHold folder, string name, byte[] bytes) { return Write(folder, name, bytes, null); }
  public static string CreateFromHold(NotedHold folder, string name, NotedHold src) { return Write(folder, name, null, src); }

  // Attributes of the file at $path without following a link, or -1 when it is missing.
  public static int Inspect(string path) {
    SafeFileHandle h = CreateFileW(path, FILE_READ_ATTRIBUTES, SHARE_READ | SHARE_WRITE | SHARE_DELETE, IntPtr.Zero, OPEN_EXISTING, FLAG_BACKUP | FLAG_REPARSE, IntPtr.Zero);
    if (h.IsInvalid) {
      int e = Marshal.GetLastWin32Error();
      if (e == 2 || e == 3) return -1;
      throw new Win32Exception(e);
    }
    using (h) { return (int)Info(h).Attributes; }
  }

  // Reads the file sharing everything (a read only); null when missing.
  public static NotedRead ReadShared(string path) {
    SafeFileHandle h = CreateFileW(path, GENERIC_READ, SHARE_READ | SHARE_WRITE | SHARE_DELETE, IntPtr.Zero, OPEN_EXISTING, ATTR_NORMAL, IntPtr.Zero);
    if (h.IsInvalid) {
      int e = Marshal.GetLastWin32Error();
      if (e == 2 || e == 3) return null;
      throw new Win32Exception(e);
    }
    using (FileStream fs = new FileStream(h, FileAccess.Read, 4096, false)) {
      NotedRead r = new NotedRead();
      r.Identity = Id(Info(h));
      MemoryStream ms = new MemoryStream();
      fs.CopyTo(ms);
      r.Bytes = ms.ToArray();
      return r;
    }
  }

  // Renames the held file inside its own folder through its handle; never
  // replaces (error 183 means the target exists). The new name must match
  // $pattern and contain no separator.
  public static void Rename(NotedHold h, string newName, string pattern) {
    if (!h.CanAct) throw new NotedRefusedException("not held to act");
    CheckName(newName);
    if (!Regex.IsMatch(newName, pattern, RegexOptions.CultureInvariant)) throw new NotedRefusedException("'" + newName + "' is not a name this installer owns");
    string target = h.Folder + "\\" + newName;
    if (!string.Equals(System.IO.Path.GetDirectoryName(target), h.Folder, StringComparison.OrdinalIgnoreCase))
      throw new NotedRefusedException(target + " is not directly inside " + h.Folder);
    EnsureActing(h);
    int nameBytes = target.Length * 2;
    int offset = 2 * IntPtr.Size + 4;
    int size = offset + nameBytes + 2;
    IntPtr buf = Marshal.AllocHGlobal(size);
    try {
      for (int i = 0; i < size; i++) Marshal.WriteByte(buf, i, 0);
      Marshal.WriteInt32(buf, 0, 0);
      Marshal.WriteIntPtr(buf, IntPtr.Size, IntPtr.Zero);
      Marshal.WriteInt32(buf, 2 * IntPtr.Size, nameBytes);
      Marshal.Copy(target.ToCharArray(), 0, new IntPtr(buf.ToInt64() + offset), target.Length);
      if (!SetFileInformationByHandle(h.Handle, 3, buf, (uint)size)) throw Last();
    } finally {
      Marshal.FreeHGlobal(buf);
    }
    h.Name = newName;
    h.Path = target;
  }

  // Deletes the held file through its handle (POSIX semantics, so the name goes
  // at once; the classic delete when that is not supported), then closes it.
  public static void Delete(NotedHold h) {
    EnsureActing(h);
    Unlink(h);
  }

  // Removes a folder held by HoldFolderToRemove, only if it is empty (else
  // error 145), then closes it.
  public static void RemoveFolder(NotedHold h) {
    if (!h.IsFolder) throw new NotedRefusedException("not a held folder");
    Unlink(h);
  }

  static void Unlink(NotedHold h) {
    int err = 0;
    bool ok = false;
    IntPtr buf = Marshal.AllocHGlobal(4);
    try {
      if (!ForceClassicDelete) {
        Marshal.WriteInt32(buf, 0, 3);
        ok = SetFileInformationByHandle(h.Handle, 21, buf, 4);
        if (!ok) err = Marshal.GetLastWin32Error();
      }
      if (!ok && (ForceClassicDelete || err == 87 || err == 50)) {
        Marshal.WriteInt32(buf, 0, 1);
        ok = SetFileInformationByHandle(h.Handle, 4, buf, 1);
        if (!ok) err = Marshal.GetLastWin32Error();
      }
    } finally {
      Marshal.FreeHGlobal(buf);
    }
    if (!ok) throw new Win32Exception(err);
    h.Dispose();
  }
}
'@
}

# Compiles the held-file type once. Fails (before anything is changed) where
# Add-Type is not allowed, as in Constrained Language Mode: the installer never
# falls back to acting by path.
function Initialize-NotedHeldFile {
  if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    throw "this PowerShell session is in $($ExecutionContext.SessionState.LanguageMode) mode, which does not allow the file handles the installer works through"
  }
  if ('NotedHeldFile' -as [type]) { return }
  Add-Type -TypeDefinition (Get-NotedHeldFileSource)
}

# The Win32 error of an exception from NotedHeldFile (0 for none known), or -1
# when the hold refused the file (a link, a directory, more links, outside the folder).
function Get-HoldErrorCode($Exception) {
  $e = $Exception
  while ($e) {
    if ($e -is [ComponentModel.Win32Exception]) { return $e.NativeErrorCode }
    if ($e.GetType().Name -eq 'NotedRefusedException') { return -1 }
    $e = $e.InnerException
  }
  0
}

function Get-HoldErrorText($Exception) {
  $e = $Exception
  while ($e.InnerException) { $e = $e.InnerException }
  $e.Message
}

# Holds a file in the held folder to act, trying again (five times, 200 ms
# apart) while another program has it open (an antivirus scan, an indexer).
# Returns @{ Hold; Code; Message }: Code is 0 (held), 2 (no such file), -1
# (refused: a link, a directory, more links, outside the folder) or the Win32
# error (5 and 32: in use).
function Request-McpHold($Folder, [string]$Name, [bool]$Exe = $false, [int]$Tries = 5) {
  $code = 0
  $msg = ''
  for ($i = 1; $i -le $Tries; $i++) {
    try {
      return @{ Hold = [NotedHeldFile]::HoldToAct($Folder, $Name, $Exe); Code = 0; Message = '' }
    } catch {
      $code = Get-HoldErrorCode $_.Exception
      $msg = Get-HoldErrorText $_.Exception
      if (($code -ne 5 -and $code -ne 32 -and $code -ne 33) -or $i -ge $Tries) { break }
      Start-Sleep -Milliseconds 200
    }
  }
  @{ Hold = $null; Code = $code; Message = $msg }
}

# Renames the held file through its hold (never replacing). Returns 0, or the
# error (183: the target exists).
function Rename-McpHold($Hold, [string]$NewName, [string]$Pattern) {
  # Tests only: $script:RenameHook, when set, is called with the hold and the new
  # name, and returns an error code (not 0) to make the rename fail.
  $hook = $script:RenameHook
  if ($hook) { $fail = & $hook $Hold $NewName; if ($fail) { return [int]$fail } }
  try { [NotedHeldFile]::Rename($Hold, $NewName, $Pattern); 0 } catch {
    $c = Get-HoldErrorCode $_.Exception
    if ($c -eq 0) { -2 } else { $c }
  }
}

# Deletes the held file through its hold, which is then closed. Returns 0, or
# the error (5: a running exe cannot be deleted); the hold stays open then.
function Remove-McpHold($Hold) {
  try { [NotedHeldFile]::Delete($Hold); 0 } catch {
    $c = Get-HoldErrorCode $_.Exception
    if ($c -eq 0) { -2 } else { $c }
  }
}

# --- The version a server must report (V) --------------------------------
# $E, from the version file beside $Exe (held to read, and read through that
# hold), else -Expect, else the first `version:` line of -Pubspec; it throws
# when there is none, when the version file is empty or malformed, or when it
# differs from -Expect. Nothing is installed, registered or reported as
# current without one. A hold on the version file is added to $Holds (the
# caller releases it after it registered); without $Holds it is released here.
function Get-McpExpectedVersion([string]$Exe, [string]$Expect, [string]$Pubspec, $Holds) {
  Initialize-NotedHeldFile
  $re = '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$'
  if ($Expect -and $Expect -cnotmatch $re) { throw "-Expect '$Expect' is not a server version (major.minor.patch)." }
  function Read-VersionText($Hold) {
    $b = $Hold.ReadAll()
    $s = if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) { 3 } else { 0 }
    (New-Object Text.UTF8Encoding($false)).GetString($b, $s, $b.Length - $s)
  }
  if ($Exe) {
    $vf = Join-Path (Split-Path -Parent $Exe) 'noted_mcp.version'
    $h = $null
    try { $h = [NotedHeldFile]::HoldToRead($vf) } catch {
      $c = Get-HoldErrorCode $_.Exception
      if ($c -ne 2 -and $c -ne 3) { throw "$vf could not be held to read ($(Get-HoldErrorText $_.Exception)), so there is no version to check $Exe against." }
    }
    if ($h) {
      $keep = $false
      try {
        $v = (Read-VersionText $h).Trim()
        if (-not $v) { throw "$vf is empty, so there is no version to check $Exe against; build the package again." }
        if ($v -cnotmatch $re) { throw "$vf does not hold a server version (major.minor.patch), so there is nothing to check $Exe against; build the package again." }
        if ($Expect -and $Expect -cne $v) { throw "-Expect $Expect differs from $vf ($v); nothing is registered." }
        if ($null -ne $Holds) { [void]$Holds.Add($h); $keep = $true }
        return $v
      } finally { if (-not $keep) { $h.Dispose() } }
    }
  }
  if ($Expect) { return $Expect }
  if ($Pubspec) {
    $h = $null
    try { $h = [NotedHeldFile]::HoldToRead($Pubspec) } catch { $h = $null }
    if ($h) {
      try {
        $m = [regex]::Match((Read-VersionText $h), '(?m)^version:\s*(\S+)')
        if ($m.Success) {
          $v = $m.Groups[1].Value
          if ($v -cnotmatch $re) { throw "$Pubspec declares '$v', which is not a server version (major.minor.patch)." }
          return $v
        }
      } finally { $h.Dispose() }
    }
  }
  if ($Exe) { throw "$Exe has no noted_mcp.version beside it and no -Expect was given, so there is nothing to check it against and it is not used. Pass -Expect <version> (the version the server reports) or build the package (app\scripts\package-windows.ps1)." }
  throw 'no server version is known: there is no noted_mcp.version, no -Expect and no version: line in the server pubspec.yaml, so nothing can be checked.'
}

# --- The installer ------------------------------------------------------
# -1, 0 or 1: how server version $A compares with $B by semver's precedence
# (major.minor.patch, a pre-release before its release, build metadata
# ignored). A pre-release goes field by field: numbers as numbers, a number
# before text, text by its characters, and fewer fields before more.
function Compare-McpVersion([string]$A, [string]$B) {
  # Digits of any length: the longer number is higher.
  function Compare-Digits([string]$M, [string]$N) {
    $M = $M.TrimStart('0')
    $N = $N.TrimStart('0')
    if ($M.Length -ne $N.Length) { return [Math]::Sign($M.Length - $N.Length) }
    [Math]::Sign([string]::CompareOrdinal($M, $N))
  }
  $x = ($A -split '\+')[0] -split '-', 2
  $y = ($B -split '\+')[0] -split '-', 2
  $p = $x[0] -split '\.'
  $q = $y[0] -split '\.'
  for ($i = 0; $i -lt 3; $i++) {
    $c = Compare-Digits $p[$i] $q[$i]
    if ($c) { return $c }
  }
  if ($x.Count -ne $y.Count) { return $(if ($x.Count -gt $y.Count) { -1 } else { 1 }) }
  if ($x.Count -eq 1) { return 0 }
  $p = @($x[1] -split '\.')
  $q = @($y[1] -split '\.')
  for ($i = 0; $i -lt [Math]::Min($p.Count, $q.Count); $i++) {
    $m = $p[$i] -cmatch '^[0-9]+$'
    $n = $q[$i] -cmatch '^[0-9]+$'
    $c = if ($m -and $n) { Compare-Digits $p[$i] $q[$i] } elseif ($m) { -1 } elseif ($n) { 1 } else { [Math]::Sign([string]::CompareOrdinal($p[$i], $q[$i])) }
    if ($c) { return $c }
  }
  [Math]::Sign($p.Count - $q.Count)
}

# Installs the MCP server $Source as $Root\Noted\mcp\noted_mcp.exe, which is
# what Claude sessions run (a self-contained `dart compile exe` output;
# nothing else is needed beside it), even while sessions run it: Windows
# refuses to overwrite or delete a running exe but lets it be renamed, so the
# old copy is renamed aside (noted_mcp.old-<guid>.exe, deleted by a later
# install once nothing runs it) and the new one renamed in. Every file is held
# before it is decided about, and renamed or deleted through that hold (see
# Held files); a rename never replaces. Returns the path of a copy that was
# checked (probed while held as the Noted server with exactly
# $ExpectVersion), or $null when there is none. Sets $Status.Ran when there
# is a root, so a caller can tell "no root" from "ran and failed or skipped";
# with $Status.Hold the copy's hold comes back in $Status.Guard, and the caller
# releases it after it registered the path.
# $SourceHold is the caller's hold-to-read on $Source (kept by the caller);
# $SourceError is why the caller found none: the install then only repairs a
# missing copy from an aside and returns nothing.
# With -UpgradeOnly (old-copies.ps1) only an installed copy that answers as the
# server with a version below $ExpectVersion is replaced; none is made, but a
# missing copy is first restored from an aside, as in every install. When
# nothing is replaced for that reason, $Status.Result says why: 'none',
# 'current' (that version or a higher one) or 'left' (it doesn't answer,
# something else is in its place, or another install runs).
# Never throws. $script:InstallHook, when set (tests only), is called with the
# name of each step after it ran.
function Install-McpServer([string]$Source, [string]$Root = $env:LOCALAPPDATA, [string]$ExpectVersion, [int]$LockWait = 60, [string]$ProbeRoot = [IO.Path]::GetTempPath(), [int]$ProbeTimeout = 10, [hashtable]$Status, $SourceHold, [string]$SourceError, [switch]$UpgradeOnly) {
  if (-not $Root) { return $null }
  # A root was given: a caller that gets no path back must not register
  # anything in its place (no lock, a failed check, a lost race).
  if ($Status) { $Status.Ran = $true }
  $dir = Join-Path $Root 'Noted\mcp'
  $stable = Join-Path $dir 'noted_mcp.exe'
  $hook = $script:InstallHook
  try { Initialize-NotedHeldFile } catch {
    Write-Host "The MCP server was NOT installed: $($_.Exception.Message). Nothing was changed. To install it by hand, rename a copy in use aside, copy noted_mcp.exe to $stable, and register that path."
    return $null
  }
  # Only these names are ever touched, by exact name (H4).
  $reNew = '^noted_mcp\.new-[0-9a-f]{32}\.exe$'
  $reOld = '^noted_mcp\.old-[0-9a-f]{32}\.exe$'
  $reGone = '^noted_mcp\.gone-[0-9a-f]{32}\.exe$'
  $reLegacy = '^noted_mcp\.exe\.tmp$|^noted_mcp\.exe~RF[0-9a-f]+\.TMP$'
  $reOwn = '^noted_mcp\.(exe|(new|old|unexpected)-[0-9a-f]{32}\.exe)$'
  $reVersion = '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$'
  $eOk = [bool]($ExpectVersion -and $ExpectVersion -cmatch $reVersion)

  # G, the hold on the copy at the name, lives in $ctx so nested functions can set it.
  $ctx = @{ G = $null; HOld = $null; Verified = $false }
  $folder = $null
  $lock = $null
  $n = $null
  $ownSource = $null

  function Step([string]$Name) { if ($hook) { & $hook $Name | Out-Null } }
  function Probe([string]$Exe) {
    Get-McpServerVersion $Exe (Join-Path $ProbeRoot "noted-mcp-probe-$([guid]::NewGuid().ToString('N'))") $ProbeTimeout
  }
  # A path as a single-quoted PowerShell string's content.
  function Quote([string]$Path) { $Path.Replace("'", "''") }
  function NewName([string]$Kind) { "noted_mcp.$Kind-$([guid]::NewGuid().ToString('N')).exe" }
  function Get-Entries([string]$Pattern) {
    @((New-Object IO.DirectoryInfo $folder.Path).GetFiles('noted_mcp.*') | Where-Object { $_.Name -cmatch $Pattern })
  }
  # G is the installed copy now: sessions may start it, so it is held without
  # DELETE access from here on. Returns $false when the file at the name is no
  # longer the one that was held (the hold is closed then): the install stops,
  # and nothing is deleted or registered.
  function Release-G {
    try { [NotedHeldFile]::ReleaseDelete($ctx.G); $true } catch {
      $why = Get-HoldErrorText $_.Exception
      if ($ctx.G) { $ctx.G.Dispose(); $ctx.G = $null }
      $left = @(Get-Entries $reOld | ForEach-Object { $_.FullName })
      Write-Host "The MCP server was NOT installed: the file at $stable could not be held again after it was put there ($why), so it may not be the copy that was checked. Nothing was deleted or registered; the file at that name is kept as it is.$(if ($left) { ' Previous copies kept: ' + ($left -join ', ') + '.' }) Run package-windows.ps1 or register-mcp.ps1 again."
      $false
    }
  }
  # The old copy G, now under an aside name, may be suggested as a restore only
  # if it answers as the Noted server (probed while held, without DELETE access).
  function Test-GAnswers {
    try {
      [NotedHeldFile]::ReleaseDelete($ctx.G)
      $p = Probe (Join-Path $dir $ctx.G.Name)
      [bool]($p.Ok -and $p.Name -ceq 'noted')
    } catch { $false }
  }
  # An aside is suggested only after it was held and answered as the Noted
  # server.
  function Find-VerifiedAside {
    foreach ($e in @(Get-Entries $reOld | Sort-Object LastWriteTimeUtc -Descending)) {
      $r = Request-McpHold $folder $e.Name $true 1
      if (-not $r.Hold) { continue }
      try {
        [void]$r.Hold.Hash()
        [NotedHeldFile]::ReleaseDelete($r.Hold)
        $p = Probe $e.FullName
        if ($p.Ok -and $p.Name -ceq 'noted') { return $e }
      } catch { } finally { $r.Hold.Dispose() }
    }
    $null
  }
  function Write-NoCopy {
    $a = Find-VerifiedAside
    if ($a) {
      Write-Host "There is no MCP copy at $stable. The previous copy is kept; put it back with:"
      Write-Host "  Move-Item -LiteralPath '$(Quote $a.FullName)' -Destination '$(Quote $stable)'"
      Write-Host 'or run package-windows.ps1 or register-mcp.ps1 again.'
    } else {
      Write-Host "There is no MCP copy at $stable and no previous copy that answers as the server to restore. Run package-windows.ps1 or register-mcp.ps1 again with a built noted_mcp.exe."
    }
  }
  # Deletes the staged copy through its hold, only if its bytes equal the held
  # source's (H3); otherwise it is kept and named.
  function Remove-Staged($Hold, [string]$SourceHash) {
    if (-not $Hold -or $Hold.IsDisposed) { return }
    $same = $false
    try { $same = ($Hold.Hash() -ceq $SourceHash) } catch { }
    if ($same -and (Remove-McpHold $Hold) -eq 0) { return }
    $p = $Hold.Path
    $Hold.Dispose()
    Write-Host "Kept ${p}: it could not be deleted (or is not the checked copy); remove it yourself."
  }
  # K: the kept copy. A path comes back only through a hold on the copy at the
  # name whose hash this run took and whose probe, while held, answered as the
  # Noted server with exactly $ExpectVersion.
  function Get-Kept {
    # A hold that was closed (a failed reopen found other bytes) is no hold.
    if ($ctx.G -and $ctx.G.IsDisposed) { $ctx.G = $null }
    if (-not $ctx.G) {
      $r = Request-McpHold $folder 'noted_mcp.exe' $true
      if ($r.Hold) {
        try { [void]$r.Hold.Hash(); $ctx.G = $r.Hold } catch { $r.Hold.Dispose() }
      } elseif ($r.Code -ne 2) {
        Write-Host "The existing copy at $stable could not be held open to check it ($($r.Message)); another program may hold it open without sharing, so it is not used."
        return $null
      }
    }
    if (-not $ctx.G) { return $null }
    if ($ctx.G.Name -cne 'noted_mcp.exe') { return $null }
    if (-not $eOk) {
      Write-Host "The existing copy at $stable is not used: no expected version is known to check it against."
      $ctx.G.Dispose(); $ctx.G = $null
      return $null
    }
    if (-not $ctx.G.LastHash) { try { [void]$ctx.G.Hash() } catch { $ctx.G.Dispose(); $ctx.G = $null; return $null } }
    if (-not $ctx.Verified) {
      # The probe starts the file, which needs the hold without DELETE access.
      try { [NotedHeldFile]::ReleaseDelete($ctx.G) } catch {
        Write-Host "The existing copy at $stable could not be held again to check it ($(Get-HoldErrorText $_.Exception)), so it is not used."
        if ($ctx.G.IsDisposed) { $ctx.G = $null }
        return $null
      }
      $u = Probe $stable
      if (-not ($u.Ok -and $u.Name -ceq 'noted')) {
        $ctx.G.Dispose(); $ctx.G = $null
        Write-Host "The existing copy at $stable does not answer as the Noted server ($($u.Error)); another program may hold it open without sharing, so it is not used."
        return $null
      }
      if ($u.Version -cne $ExpectVersion) {
        $ctx.G.Dispose(); $ctx.G = $null
        Write-Host "The existing copy at $stable is version $($u.Version), not the expected $ExpectVersion, so it is not used."
        return $null
      }
    }
    $stable
  }
  # The caller registers the path, so the copy stays held until it says so.
  function Hand-Over {
    if ($Status -and $Status.Hold) {
      # The copy is held without DELETE access while the clients register, so a
      # session can start it (a Dart server opens its own file) and nobody can
      # rename, replace or delete it. Returns $false when it cannot be held so.
      try { [NotedHeldFile]::ReleaseDelete($ctx.G) } catch {
        Write-Host "The MCP copy at $stable could not be held again to register it ($(Get-HoldErrorText $_.Exception)); nothing is registered. Run this again."
        return $false
      }
      if ($Status.Guard) { $Status.Guard.Dispose() }
      $Status.Guard = $ctx.G
      $ctx.G = $null
    }
    $true
  }
  # The kept copy for an early return: handed over like any other.
  function Get-KeptHanded {
    $k = Get-Kept
    if (-not $k) { return $null }
    if (-not (Hand-Over)) { return $null }
    $k
  }
  # I6: under G, the installer's own old files go: a file is deleted through
  # its hold when its bytes equal the checked source's or G's, or when it
  # answers as the Noted server while held (an older build, which can be
  # rebuilt). Anything else is kept and named.
  function Invoke-Sweep([string]$SourceHash) {
    Step 'sweep'
    foreach ($pattern in $reNew, $reOld, $reGone, $reLegacy) {
      foreach ($f in @(Get-Entries $pattern)) {
        $r = Request-McpHold $folder $f.Name $true 3
        if (-not $r.Hold) { continue }
        $h = $r.Hold
        $hash = $null
        try { $hash = $h.Hash() } catch { $h.Dispose(); continue }
        $del = ($hash -ceq $SourceHash) -or ($ctx.G.LastHash -and $hash -ceq $ctx.G.LastHash)
        if (-not $del) {
          $p = Probe $f.FullName
          $del = [bool]($p.Ok -and $p.Name -ceq 'noted')
        }
        if (-not $del) {
          $h.Dispose()
          Write-Host "Kept $($f.FullName): it does not answer as the Noted server, so it is not deleted."
          continue
        }
        Step 'probed'
        # A running aside cannot be deleted: it is kept under its name.
        if ((Remove-McpHold $h) -ne 0) { $h.Dispose() }
      }
    }
    Step '6'
  }

  try {
    if ($UpgradeOnly -and -not [IO.Directory]::Exists($dir)) { if ($Status) { $Status.Result = 'none' }; return $null }
    [void][IO.Directory]::CreateDirectory($dir)
    try { $folder = [NotedHeldFile]::HoldFolder($dir) } catch {
      Write-Host "The MCP server was NOT installed: the folder $dir could not be held ($(Get-HoldErrorText $_.Exception)); nothing was changed."
      return $null
    }

    # I0. Lock: one install at a time, an empty file held with no sharing and
    # deleted through its handle at the end. A kill leaves an empty file, which
    # is reused.
    $until = [DateTime]::UtcNow.AddSeconds($LockWait)
    while (-not $lock) {
      try { $lock = [NotedHeldFile]::OpenLock($folder) } catch {
        $c = Get-HoldErrorCode $_.Exception
        if ($c -eq -1) {
          Write-Host "The MCP server was NOT installed: the install lock in $dir was refused ($(Get-HoldErrorText $_.Exception)); nothing was changed."
          return $null
        }
        if ([DateTime]::UtcNow -ge $until) { break }
        Start-Sleep -Milliseconds 250
      }
    }
    if (-not $lock) {
      if ($UpgradeOnly -and $Status) { $Status.Result = 'left'; return $null }
      Write-Host "Another install of the MCP server is running; this one was skipped (the MCP copy was not changed): $stable"
      return (Get-KeptHanded)
    }
    Step '0'

    # I2. A missing copy with a previous copy aside (a kill or a failed step
    # left it) is put back first, before any source or version is needed.
    if (-not [IO.File]::Exists($stable)) {
      foreach ($a in @(Get-Entries $reOld | Sort-Object LastWriteTimeUtc -Descending)) {
        $r = Request-McpHold $folder $a.Name $true 1
        if (-not $r.Hold) { continue }
        $h = $r.Hold
        $hash = $null
        try { $hash = $h.Hash() } catch { $h.Dispose(); continue }
        $p = Probe $a.FullName
        Step 'restore-probed'
        if (-not ($p.Ok -and $p.Name -ceq 'noted')) { $h.Dispose(); continue }
        $c = Rename-McpHold $h 'noted_mcp.exe' $reOwn
        if ($c -ne 0) { $h.Dispose(); if ($c -eq 183) { break }; continue }
        $ctx.G = $h
        $ctx.HOld = $hash
        if (-not (Release-G)) { return $null }
        Step 'restored'
        Write-Host "Restored the previous MCP copy: $stable"
        break
      }
    }

    # -UpgradeOnly: whether there is a copy (a restored one counts), and its
    # version, are settled here, under the lock, and the copy stays held. A
    # missing copy is not made.
    if ($UpgradeOnly) {
      if (-not [IO.File]::Exists($stable)) { if ($Status) { $Status.Result = 'none' }; return $null }
      if (-not $eOk) { return $null }
      if ($Status) { $Status.Result = 'left' }
      if (-not $ctx.G) {
        $r = Request-McpHold $folder 'noted_mcp.exe' $true
        if (-not $r.Hold) { return $null }
        $ctx.G = $r.Hold
        $ctx.HOld = $ctx.G.Hash()
      }
      $u = Probe $stable
      if (-not ($u.Ok -and $u.Name -ceq 'noted' -and $u.Version -cmatch $reVersion)) { return $null }
      if ((Compare-McpVersion $u.Version $ExpectVersion) -ge 0) { if ($Status) { $Status.Result = 'current' }; return $null }
      if ($Status) { $Status.Result = $null }
    }
    if ($SourceError) {
      Write-Host "The MCP server was NOT installed ($SourceError)."
      if (-not [IO.File]::Exists($stable)) { Write-NoCopy }
      return $null
    }
    if (-not $eOk) {
      Write-Host "The MCP server was NOT installed: no expected server version is known ('$ExpectVersion' is not a version), so nothing can be checked. Nothing was changed except what is printed above."
      if (-not [IO.File]::Exists($stable)) { Write-NoCopy }
      return $null
    }

    # I3. Stage: a copy of the held source, written through its own handle,
    # then held; it must be the file that was written and must answer as the
    # server of the expected version.
    $problem = $null
    $hSrc = $null
    $version = $null
    try {
      $S = $SourceHold
      if (-not $S) {
        if (-not $Source) { throw 'no noted_mcp.exe to install was found' }
        try { $ownSource = [NotedHeldFile]::HoldToRead($Source) } catch { throw "$Source could not be held to read: $(Get-HoldErrorText $_.Exception)" }
        $S = $ownSource
      }
      $hSrc = $S.Hash()
      $nName = NewName 'new'
      $id = [NotedHeldFile]::CreateFromHold($folder, $nName, $S)
      Step 'copied'
      $r = Request-McpHold $folder $nName $true
      if (-not $r.Hold) { throw "the new copy could not be held ($($r.Message))" }
      $n = $r.Hold
      if ($n.Identity -cne $id -or $n.Hash() -cne $hSrc) {
        $other = NewName 'unexpected'
        $c = Rename-McpHold $n $other $reOwn
        $where = if ($c -eq 0) { $other } else { $nName }
        $n.Dispose(); $n = $null
        throw "the new copy is not the file that was written (another program replaced it); it is kept as $where and was not used"
      }
      Step '1'
      $r = Probe (Join-Path $dir $nName)
      if (-not $r.Ok) { throw "the server did not answer: $($r.Error)" }
      if ($r.Name -cne 'noted') { throw "the program answers as '$($r.Name)', not as the Noted server" }
      if ($r.Version -cne $ExpectVersion) { throw "the server is version $($r.Version), expected $ExpectVersion" }
      $version = $r.Version
      Step '2'
    } catch {
      $problem = $_.Exception.Message
      Remove-Staged $n $hSrc
      $n = $null
    }
    if ($problem) {
      if ($ctx.G -or [IO.File]::Exists($stable)) {
        # The existing copy is returned only if it answers as the server, with
        # the version the source was held to (a copy of another version is not
        # a fallback).
        $kept = Get-Kept
        if ($kept) {
          Write-Host "The MCP copy was NOT refreshed ($problem); the existing copy is untouched: $stable"
          if (-not (Hand-Over)) { return $null }
          return $kept
        }
        Write-Host "The MCP copy was NOT refreshed ($problem), and the existing copy at $stable is not used."
        return $null
      }
      Write-Host "The MCP server was NOT installed ($problem); there is no copy at $stable."
      Write-NoCopy
      return $null
    }

    # I4. Compare with the copy at the name, held to act as G.
    $state = 'installed'
    if (-not $ctx.G -and [IO.File]::Exists($stable)) {
      $r = Request-McpHold $folder 'noted_mcp.exe' $true
      $held = $null
      if ($r.Hold) { try { $ctx.HOld = $r.Hold.Hash(); $held = $r.Hold } catch { $r.Hold.Dispose() } }
      if (-not $held) {
        Remove-Staged $n $hSrc
        $n = $null
        Write-Host "The MCP copy was NOT refreshed (it cannot be held: $($r.Message)); the old copy is kept: $stable"
        return $null
      }
      $ctx.G = $held
    }
    if ($ctx.G) {
      if ($ctx.HOld -ceq $hSrc) {
        Remove-Staged $n $hSrc
        $n = $null
        $state = 'unchanged'
      } else {
        Step '3'
        Step '5a'
        Step '5a2'
        # I5a. The old copy goes aside, through its hold.
        $aside = NewName 'old'
        $c = Rename-McpHold $ctx.G $aside $reOwn
        if ($c -ne 0) {
          Remove-Staged $n $hSrc
          $n = $null
          Write-Host "The MCP copy was NOT refreshed (the old copy cannot be renamed: error $c); it is kept: $stable"
          return (Get-KeptHanded)
        }
        Step '5b'
        # I5b. The new copy takes the name, through its hold.
        $c = Rename-McpHold $n 'noted_mcp.exe' $reOwn
        if ($c -ne 0) {
          if ($c -eq 183) {
            Remove-Staged $n $hSrc
            $n = $null
            if (Test-GAnswers) {
              Write-Host "The MCP copy was NOT refreshed (another program put a file at $stable first; it was kept, not checked as the server, and the old copy is beside it as $dir\$aside). Existing registrations point at that file. To put the old copy back, move the file at $stable away, then:"
              Write-Host "  Move-Item -LiteralPath '$(Quote (Join-Path $dir $aside))' -Destination '$(Quote $stable)'"
              Write-Host 'or run package-windows.ps1 or register-mcp.ps1 again.'
            } else {
              Write-Host "The MCP copy was NOT refreshed (another program put a file at $stable first; it was kept, not checked as the server). The old copy is beside it as $dir\$aside, but it does not answer as the Noted server, so it is not suggested as a restore. Run package-windows.ps1 or register-mcp.ps1 again with a built noted_mcp.exe."
            }
            return $null
          }
          # I5c. Anything else: the old copy goes back, without replacing.
          $back = Rename-McpHold $ctx.G 'noted_mcp.exe' $reOwn
          Remove-Staged $n $hSrc
          $n = $null
          if ($back -eq 0) {
            Write-Host "The MCP copy was NOT refreshed (the new copy could not be renamed: error $c); the old copy was put back: $stable"
          } elseif (Test-GAnswers) {
            Write-Host "The MCP copy could NOT be put back after a failed refresh (error $c). The old copy is kept as $(Join-Path $dir $aside). Restore it with:"
            Write-Host "  Move-Item -LiteralPath '$(Quote (Join-Path $dir $aside))' -Destination '$(Quote $stable)'"
            Write-Host 'or run package-windows.ps1 or register-mcp.ps1 again.'
          } else {
            Write-Host "The MCP copy could NOT be put back after a failed refresh (error $c). The old copy is kept as $(Join-Path $dir $aside), but it does not answer as the Noted server, so it is not suggested as a restore. Run package-windows.ps1 or register-mcp.ps1 again with a built noted_mcp.exe."
          }
          return (Get-KeptHanded)
        }
        Step '5c'
        # The old copy's hold is released; the new one, never released since it
        # was hashed and probed, is the copy at the name.
        $ctx.G.Dispose()
        $ctx.G = $n
        $n = $null
        $ctx.Verified = $true
        if (-not (Release-G)) { return $null }
        Step '5d'
      }
    } else {
      # No copy at all: the new one takes the name. If another program took it
      # first, that file was not checked, so no path comes back.
      Step '4'
      $c = Rename-McpHold $n 'noted_mcp.exe' $reOwn
      if ($c -ne 0) {
        Remove-Staged $n $hSrc
        $n = $null
        Write-Host "The MCP copy could NOT be made at ${stable}: error $c"
        return $null
      }
      $ctx.G = $n
      $n = $null
      $ctx.Verified = $true
      if (-not (Release-G)) { return $null }
      Step '5c'
    }

    # K for an unchanged copy (a probe, while held), then the sweep, which
    # runs in every case that reached here (I6 under G).
    $kept = Get-Kept
    if (-not $kept) { return $null }
    Invoke-Sweep $hSrc
    if ($state -eq 'unchanged') { Write-Host "MCP server $version is up to date: $stable" }
    else { Write-Host "Installed MCP server ${version}: $stable" }
    if (-not (Hand-Over)) { return $null }
    return $kept
  } catch {
    Write-Host "The MCP server was NOT installed: $($_.Exception.Message)"
    return $null
  } finally {
    # I7. The lock is deleted through its handle; every hold the caller does
    # not keep is released.
    if ($n) { $n.Dispose() }
    if ($ctx.G) { $ctx.G.Dispose() }
    if ($ownSource) { $ownSource.Dispose() }
    if ($lock) { if ((Remove-McpHold $lock) -ne 0) { $lock.Dispose() } }
    if ($folder) { $folder.Dispose() }
  }
}
