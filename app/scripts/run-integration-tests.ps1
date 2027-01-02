# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Runs the Windows integration suite (app/integration_test, decision 0088),
  one test file per `flutter test` run, with a scratch APPDATA and
  LOCALAPPDATA.

.DESCRIPTION
  Run it from app/. Without arguments it runs every *_test.dart directly in
  integration_test. integration_test/android is for the Android emulator and is
  never passed on Windows. Each file runs alone, one after another, in its own
  `flutter test <file> -d windows`, never as a folder. The exit code is 0 only
  when every file's verdict is PASS, else 1 (the others still run).

  Arguments: test files and folders (a folder is expanded to its *_test.dart
  files, without any android folder) and `--long` options, which are passed to
  every run. An argument is never the value of the option before it: write
  `--plain-name=<value>` (a bare option that needs a value, a bare `--`,
  --device-id, --help and --version are refused, exit 2). So are --machine and
  any --reporter but `expanded`, whose lines the verdicts are read from: add
  `--file-reporter=<name>:<file>` for another format. integration_test/android,
  in any spelling (slashes, case, `.` and `..` parts), is refused by name
  (exit 2). Any other argument that starts with a single dash is refused
  (exit 2): PowerShell would take `-d` for an abbreviation of -DryRun and the
  run would do nothing, so the script reads its arguments itself and knows only
  -DryRun. The device is always windows.

  APPDATA and LOCALAPPDATA are always new scratch folders, whether or not
  another Noted is running: the test app takes its data folder from APPDATA
  (the Windows runner's single-instance mutex is keyed on it, so with the real
  one a running Noted would take over the launch) and writes under
  LOCALAPPDATA (the MCP alias store), and a test app must never touch the real
  ones. The pub cache lives under LOCALAPPDATA by default, so PUB_CACHE is
  pointed at the real one (LOCALAPPDATA\Pub\Cache) unless it is already set.
  FLUTTER_SUPPRESS_ANALYTICS=true is set for the run, since a scratch APPDATA
  loses the user's analytics opt-out. Windows known-folder APIs and Credential
  Manager ignore these variables, so a test that calls main() is not isolated
  from secure storage. The variables are restored afterwards, also on failure, and only the
  scratch folders the script made are removed. The tests keep their own data in
  temp folders either way (Env.assertIsolated).

  Before the build, a build/windows/x64/CMakeCache.txt that names a C or C++
  compiler or a linker that no longer exists (a Visual Studio update moves
  them) is deleted, with the CMakeFiles folder beside it, so CMake configures
  again. Nothing else is deleted.

  Nothing of the Flutter tool's own state is copied into the scratch APPDATA.
  `.flutter_tool_state` there holds the bot check, the last used versions and
  notices already shown, all made again when missing. `.dart-tool` there is
  analytics only (id, settings, log), and analytics are off for the run. A
  `flutter config` setting (`.flutter_settings`) is not copied either: Windows
  desktop is on by default.

  Every run keeps a log folder (its path is printed at the start and at the
  end) with one file per test file: the whole output and the exit code. It is
  never removed. It is made under the temp folder, or under
  NOTED_IT_LOG_DIR when that is set. `--reporter=expanded` is always passed, so the
  output names each test as it starts.

  While flutter runs, a watcher (a background thread of this process, so it
  ends with it) records every noted.exe of this app's build folder in
  <file>.app.log, in UTC: its start, its end with its own exit code, its main
  window appearing, going or no longer answering, and each change of the
  foreground window (process name and id, never a title). It only opens the
  process to query it. If it can't start, the run goes on and the app's exit
  code is unknown.

  The verdict of a file (Get-RunVerdict):
    PASS             flutter gave 0, "All tests passed!" was printed, every
                     test completed, and the app did not end by itself before
                     that line, nor after it with a code other than 0
    CRASH            the app ended with an NTSTATUS error, or by itself with
                     any code but 0 after the results, or Windows logged an
                     Application Error for it
    APP CLOSED       the app ended by itself with another code, 0 included,
                     before the tests were done, or was asked to close its
                     window by then
    CONNECTION LOST  tests did not complete, and the app was still running or
                     ended with 0xFFFFFFFF: flutter ends it with that code,
                     after a full pass too
    TEST FAILED      every test completed and one failed
    NOT STARTED      no test started
    UNKNOWN          anything else, such as flutter's 0 with no test read,
                     or a pass when neither the app's end nor the Windows
                     Application log could be read
  The summary gives each file's verdict, the last test started, noted.exe's
  exit code and flutter's.

  For every other verdict than PASS the script also prints the Windows
  "Application Error" and "Windows Error Reporting" events for noted.exe since
  the file started, or that the event log couldn't be read, and hints from the
  output: the tests that did not complete (the first was the one running), a
  suite that never loaded and a request to close the app's window. Restart
  Manager and process exit monitor events of that time are in every log.

.PARAMETER DryRun
  Print the `flutter test` runs that would happen, then "scratch", and stop.

.EXAMPLE
  powershell -File scripts\run-integration-tests.ps1 integration_test\checklist_test.dart
#>
# No param block: with one, PowerShell binds `-d` to -DryRun by prefix.
$DryRun = $false
$TestArgs = @()
foreach ($a in $args) {
  # An unquoted comma makes an array (`--plain-name=a,b`): joined with a space it would change the value.
  if ($a -is [array]) { $a = $a -join ',' }
  if ("$a" -ieq '-DryRun') { $DryRun = $true }
  elseif ("$a" -match '^-[^-]') {
    [Console]::Error.WriteLine("Unknown argument '$a'. The only option is -DryRun; other arguments are test files or --long flutter options (the device is always windows).")
    exit 2
  }
  else { $TestArgs += "$a" }
}

# The path's segments, lower-cased, with `.`, empty parts and trailing dots and
# spaces dropped and `..` resolved: how Windows reads the name.
function Get-PathSegments([string]$Path) {
  $out = New-Object Collections.Generic.List[string]
  foreach ($p in ($Path -split '[\\/]')) {
    if ($p -ne '..') { $p = $p.TrimEnd('.', ' ').ToLowerInvariant() }
    if ($p -eq '') { continue }
    if ($p -eq '..') { if ($out.Count -gt 0) { $out.RemoveAt($out.Count - 1) }; continue }
    $out.Add($p)
  }
  , $out.ToArray()
}

# True when the path names integration_test/android or something inside it.
function Test-AndroidPath([string]$Path) {
  $seg = Get-PathSegments $Path
  for ($i = 0; $i -lt $seg.Count - 1; $i++) {
    if ($seg[$i] -eq 'integration_test' -and $seg[$i + 1] -eq 'android') { return $true }
  }
  $false
}

# Deletes build/windows/x64/CMakeCache.txt (and CMakeFiles beside it) when it
# names a C or C++ compiler or a linker by a path that doesn't exist any more.
# Returns $true when it deleted.
function Remove-StaleCmakeCache([string]$AppDir) {
  $dir = Join-Path $AppDir 'build\windows\x64'
  $cache = Join-Path $dir 'CMakeCache.txt'
  if (-not (Test-Path -LiteralPath $cache -PathType Leaf)) { return $false }
  $stale = $null
  foreach ($line in @(Get-Content -LiteralPath $cache -Encoding UTF8)) {
    if ($line -match '^(CMAKE_C_COMPILER|CMAKE_CXX_COMPILER|CMAKE_LINKER):[A-Z]+=(.+)$') {
      $path = $Matches[2].Trim().Trim('"')
      # Only a full path can be checked (not NOTFOUND or a bare name).
      if ([IO.Path]::IsPathRooted($path) -and -not (Test-Path -LiteralPath $path)) { $stale = "$($Matches[1]) $path"; break }
    }
  }
  if (-not $stale) { return $false }
  Remove-Item -LiteralPath $cache -Force -ErrorAction Stop
  $files = Join-Path $dir 'CMakeFiles'
  if (Test-Path -LiteralPath $files -PathType Container) { Remove-Item -LiteralPath $files -Recurse -Force }
  Write-Host "Deleted the stale $cache (and CMakeFiles): $stale no longer exists."
  $true
}


# The meaning of an exit code, or '' when not known.
function Get-ExitMeaning([int]$Code) {
  switch ('{0:X8}' -f $Code) {
    '00000001' { 'a test failed, or the tool stopped with an error' }
    '0000004F' { 'no tests ran' }
    '000000FF' { 'an unhandled Dart error in the tool' }
    '40010004' { 'ended by a debugger' }
    '80000003' { 'breakpoint' }
    'C0000005' { 'access violation' }
    'C00000FD' { 'stack overflow' }
    'C0000135' { 'a DLL was not found' }
    'C0000142' { 'a DLL failed to start' }
    'C000013A' { 'stopped by Ctrl+C or by closing the console' }
    'C0000374' { 'heap corruption' }
    'C0000409' { 'fail fast (stack buffer overrun or abort)' }
    'C000041D' { 'an unhandled exception in a window callback' }
    'FFFFFFFF' { 'the process was ended from outside (for example Stop-Process)' }
    default { '' }
  }
}

# What a run's output says: the last test started, the tests the reporter says
# did not complete (test_core prints them in the order they began, so the
# first is the one that was running), whether a test failed, whether all
# passed, when the last line of the results came ($Times has each line's UTC
# time), why a suite never loaded, and whether the app was asked to close its
# window.
function Get-RunEnd([string[]]$Lines, [datetime[]]$Times = @()) {
  $last = $null; $load = $null; $closed = $false; $failed = $false; $passed = $false; $done = $false; $doneAt = $null
  $unfinished = New-Object Collections.Generic.List[string]
  $i = -1
  foreach ($line in $Lines) {
    $i++
    # main.dart's words.
    if ($line -match 'Noted: window close requested') { $closed = $true }
    # test_core's platform_helpers.dart; flutter_tools' integration_test_device.dart and desktop_device.dart.
    if ($line -match '(Connection closed before test suite loaded\.|Unable to start the app on the device\.|The VM Service is not available on the test device\.|Error waiting for a debug connection)') { $load = $Matches[1] }
    if ($line -notmatch '^\s*(?:\d+:)?\d+:\d\d \+\d+(?: ~\d+)?(?: -\d+)?: (.*)$') { continue }
    $name = $Matches[1]
    # test_core's reporter/expanded.dart.
    if ($name -match '^(.*) - did not complete \[E\]\s*$') { $unfinished.Add($Matches[1]); continue }
    if ($name -match '\[E\]\s*$') { if ($name -notmatch '^loading ') { $failed = $true }; continue }
    if ($name -match '^(All tests passed!|Some tests failed\.|All tests skipped\.)') {
      $done = $true
      if ($i -lt $Times.Count) { $doneAt = $Times[$i] }
      if ($name -match '^All tests passed!') { $passed = $true }
      continue
    }
    if ($name -notmatch '^loading |\((setUpAll|tearDownAll)\)$') { $last = $name }
  }
  [pscustomobject]@{ LastTest = $last; Unfinished = $unfinished.ToArray(); Failed = $failed; Passed = $passed; Done = $done; DoneAt = $doneAt; LoadFailure = $load; CloseRequested = $closed }
}

# The Windows Application log since $Since: the error events for noted.exe,
# the Restart Manager's and the process exit monitor's events, and why the log
# couldn't be read ($null when it could). The providers are matched here: a
# filter that names one this Windows doesn't have fails as a whole.
function Get-RunEvents([datetime]$Since) {
  $errors = @(); $ends = @(); $problem = $null
  try {
    $all = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $Since } -ErrorAction Stop)
    $errors = @($all | Where-Object { $_.ProviderName -in 'Application Error', 'Windows Error Reporting' -and "$($_.Message)" -match '(?i)\bnoted\.exe\b' })
    $ends = @($all | Where-Object { $_.ProviderName -match 'RestartManager|Process-?Exit-?Monitor' })
  } catch {
    # Get-WinEvent's error for a log it read that has no such event.
    if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { $problem = "$($_.Exception.Message)" }
  }
  [pscustomobject]@{ Errors = $errors; Ends = $ends; Problem = $problem }
}

# An event as log lines.
function Format-RunEvent($Event) {
  "  Windows event: $($Event.ProviderName) $($Event.Id) at $($Event.TimeCreated)"
  foreach ($m in @("$($Event.Message)" -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 12)) { "    $m" }
}

# The watcher's C#, in C# 5: Windows PowerShell compiles it. It asks for query
# and wait rights only, so it can't end or change a process. An end is read
# from the handle opened at the start, which stays valid after it. A read that
# fails (a process can end between two reads) is logged and tried again in the
# next look. Tests replace the reads.
function Get-AppWatchSource {
  @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public sealed class NotedAppWatch {
  public sealed class App {
    public int Id; public bool Ended; public int Code; public DateTime EndedAt;
    internal IntPtr Handle, Window; internal bool Hung;
  }

  // What is read from Windows.
  public class Reads {
    delegate bool WindowCallback(IntPtr window, IntPtr data);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int id);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetExitCodeProcess(IntPtr h, out int code);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetProcessTimes(IntPtr h, out long start, out long end, out long kernel, out long user);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool QueryFullProcessImageName(IntPtr h, uint flags, StringBuilder name, ref uint size);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr security, uint how, uint flags, IntPtr template);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern uint GetFinalPathNameByHandle(IntPtr h, StringBuilder name, uint size, uint flags);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out int id);
    [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr window, uint what);
    [DllImport("user32.dll")] static extern bool EnumWindows(WindowCallback callback, IntPtr data);

    static Exception Failed() { return new Win32Exception(Marshal.GetLastWin32Error()); }

    // A process's own path has no junction or subst drive in it.
    public virtual string RealPath(string dir) {
      IntPtr h = CreateFile(dir, 0, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero);
      if (h == new IntPtr(-1)) return dir;
      try {
        StringBuilder s = new StringBuilder(32768);
        uint n = GetFinalPathNameByHandle(h, s, (uint)s.Capacity, 0);
        if (n == 0 || n >= s.Capacity) return dir;
        string p = s.ToString();
        if (p.StartsWith("\\\\?\\UNC\\", StringComparison.Ordinal)) return "\\\\" + p.Substring(8);
        return p.StartsWith("\\\\?\\", StringComparison.Ordinal) ? p.Substring(4) : p;
      } finally { CloseHandle(h); }
    }
    public virtual int[] Ids() {
      List<int> ids = new List<int>();
      foreach (Process p in Process.GetProcessesByName("noted")) { ids.Add(p.Id); p.Dispose(); }
      return ids.ToArray();
    }
    // Query (limited) and synchronize.
    public virtual IntPtr Open(int id) {
      IntPtr h = OpenProcess(0x1000 | 0x100000, false, id);
      if (h == IntPtr.Zero) throw Failed();
      return h;
    }
    public virtual void Release(IntPtr h) { CloseHandle(h); }
    public virtual string ImagePath(IntPtr h) {
      StringBuilder s = new StringBuilder(32768); uint n = (uint)s.Capacity;
      if (!QueryFullProcessImageName(h, 0, s, ref n)) throw Failed();
      return s.ToString();
    }
    public virtual bool HasEnded(IntPtr h, int ms) {
      uint r = WaitForSingleObject(h, (uint)ms);
      if (r == 0xFFFFFFFF) throw Failed();
      return r == 0;
    }
    public virtual int ExitCode(IntPtr h) {
      int code;
      if (!GetExitCodeProcess(h, out code)) throw Failed();
      return code;
    }
    // FILETIMEs; 0 when there is none.
    public virtual void Times(IntPtr h, out long start, out long end) {
      long kernel, user;
      if (!GetProcessTimes(h, out start, out end, out kernel, out user)) { start = 0; end = 0; }
    }
    public virtual IntPtr MainWindow(int id) {
      IntPtr found = IntPtr.Zero;
      EnumWindows(delegate(IntPtr w, IntPtr data) {
        int owner; GetWindowThreadProcessId(w, out owner);
        if (owner != id || !IsWindowVisible(w) || GetWindow(w, 4) != IntPtr.Zero) return true;
        found = w; return false;
      }, IntPtr.Zero);
      return found;
    }
    public virtual bool Hung(IntPtr window) { return IsHungAppWindow(window); }
    public virtual IntPtr Foreground(out int owner) {
      owner = 0;
      IntPtr w = GetForegroundWindow();
      if (w != IntPtr.Zero) GetWindowThreadProcessId(w, out owner);
      return w;
    }
    public virtual string Name(int id) {
      try { using (Process p = Process.GetProcessById(id)) return p.ProcessName; } catch (Exception) { return "?"; }
    }
  }

  readonly Reads reads;
  readonly StreamWriter log;
  readonly List<string> roots = new List<string>();
  readonly Dictionary<int, App> live = new Dictionary<int, App>();
  readonly Dictionary<int, bool> others = new Dictionary<int, bool>();
  readonly List<App> apps = new List<App>();
  readonly Thread thread;
  IntPtr foreground = new IntPtr(-1);
  volatile bool stopping;
  string fault, blind, problem;

  public NotedAppWatch(string appDir, string logFile) : this(appDir, logFile, new Reads()) { }
  public NotedAppWatch(string appDir, string logFile, Reads from) {
    reads = from;
    log = new StreamWriter(logFile, false, new UTF8Encoding(false)); log.AutoFlush = true;
    try {
      roots.Add(Root(appDir));
      string real = Root(reads.RealPath(appDir));
      if (!roots.Contains(real)) roots.Add(real);
      Say("watching");
      // Once here: an app left from before is known, and what can't work fails now.
      Look(true);
      if (fault != null) throw new InvalidOperationException(fault);
      thread = new Thread(Run); thread.IsBackground = true; thread.Start();
    } catch (Exception) { Close(); throw; }
  }

  // Stops, waits for apps that are ending, and returns why an app may have
  // been missed, or null.
  public string Stop() {
    stopping = true;
    if (!thread.Join(15000)) return "the watcher did not stop";
    return problem;
  }
  public App[] Apps { get { return apps.ToArray(); } }

  static string Root(string dir) { return dir.TrimEnd('\\', '/') + "\\build\\windows\\"; }
  static string Time(DateTime t) { return t.ToString("yyyy-MM-dd HH:mm:ss.fff", CultureInfo.InvariantCulture) + "Z"; }
  void Say(string s) { log.WriteLine(Time(DateTime.UtcNow) + " " + s); }
  void Close() { foreach (App a in live.Values) reads.Release(a.Handle); live.Clear(); log.Dispose(); }

  // Runs one read; a fault is logged (once while it repeats) and returned.
  string Guard(string what, Action read) {
    try { read(); return null; } catch (Exception e) {
      string text = what + " failed: " + e.Message;
      if (text != fault) { fault = text; try { Say(text); } catch (Exception) { } }
      return text;
    }
  }

  void Run() {
    try {
      while (!stopping) { Look(false); Thread.Sleep(50); }
      Look(false);
      problem = blind;
      foreach (App each in new List<App>(live.Values)) {
        App a = each;
        string f = Guard("reading the end of pid " + a.Id, delegate { if (!CheckEnd(a, 2000)) Say("app still running pid " + a.Id); });
        if (f != null) problem = f;
      }
      Say("done");
    } catch (Exception e) { problem = e.Message; } finally { try { Close(); } catch (Exception) { } }
  }

  void Look(bool first) {
    blind = Guard("listing noted.exe", delegate {
      int[] ids = reads.Ids();
      foreach (int id in new List<int>(others.Keys)) { if (Array.IndexOf(ids, id) < 0) others.Remove(id); } // Windows uses an id again.
      foreach (int id in ids) { if (!live.ContainsKey(id) && !others.ContainsKey(id)) Open(id, first); }
    });
    foreach (App each in new List<App>(live.Values)) {
      App a = each; bool ended = false;
      Guard("reading the end of pid " + a.Id, delegate { ended = CheckEnd(a, 0); });
      if (!ended) Guard("reading the window of pid " + a.Id, delegate { CheckWindow(a); });
    }
    Guard("reading the foreground window", delegate {
      int owner; IntPtr f = reads.Foreground(out owner);
      if (f == foreground) return;
      foreground = f;
      Say(f == IntPtr.Zero ? "foreground none" : "foreground " + reads.Name(owner) + " pid " + owner);
    });
  }

  void Open(int id, bool first) {
    IntPtr h; string path;
    try { h = reads.Open(id); } catch (Win32Exception e) {
      others[id] = true; Say("a noted.exe can't be opened, pid " + id + ": " + e.Message);
      return;
    }
    try { path = reads.ImagePath(h); } catch (Win32Exception e) {
      reads.Release(h); others[id] = true; Say("a noted.exe without a readable path, pid " + id + ": " + e.Message);
      return;
    }
    if (first || !roots.Exists(delegate(string r) { return path.StartsWith(r, StringComparison.OrdinalIgnoreCase); })) {
      reads.Release(h); others[id] = true;
      Say((first ? "already running, not this run's: noted.exe pid " : "not this build's: noted.exe pid ") + id);
      return;
    }
    App a = new App(); a.Id = id; a.Handle = h;
    live[id] = a; apps.Add(a);
    long start, end; reads.Times(h, out start, out end);
    Say("app start pid " + id + (start > 0 ? " at " + Time(DateTime.FromFileTimeUtc(start)) : ""));
  }

  bool CheckEnd(App a, int ms) {
    if (!reads.HasEnded(a.Handle, ms)) return false;
    int code = reads.ExitCode(a.Handle);
    long start, end; reads.Times(a.Handle, out start, out end);
    a.EndedAt = end > 0 ? DateTime.FromFileTimeUtc(end) : DateTime.UtcNow;
    a.Code = code; a.Ended = true;
    live.Remove(a.Id); reads.Release(a.Handle);
    Say("app end pid " + a.Id + " code 0x" + code.ToString("X8") + (end > 0 ? " at " : " seen at ") + Time(a.EndedAt));
    return true;
  }

  void CheckWindow(App a) {
    IntPtr w = reads.MainWindow(a.Id);
    if (w != a.Window) {
      Say("app pid " + a.Id + " main window " + (w == IntPtr.Zero ? "gone" : a.Window == IntPtr.Zero ? "appeared" : "changed"));
      a.Window = w;
    }
    bool hung = w != IntPtr.Zero && reads.Hung(w);
    if (hung == a.Hung) return;
    a.Hung = hung;
    if (w != IntPtr.Zero) Say("app pid " + a.Id + (hung ? " stopped answering" : " answers again"));
  }
}
'@
}

# Starts watching for noted.exe under $AppDir\build\windows, writing to $Log.
# Returns the watcher, for Stop-AppWatch, or the text of why there is none.
function Start-AppWatch([string]$AppDir, [string]$Log) {
  try {
    if (-not ('NotedAppWatch' -as [type])) { Add-Type -TypeDefinition (Get-AppWatchSource) -ErrorAction Stop }
    New-Object NotedAppWatch $AppDir, $Log -ErrorAction Stop
  } catch { "$($_.Exception.GetBaseException().Message)" }
}

# Stops the watcher. Returns the apps it saw (Id, Ended, Code, EndedAt in UTC)
# and why it saw nothing or not all ($null when it did).
function Stop-AppWatch($Watch) {
  if ($null -eq $Watch -or $Watch -is [string]) { return [pscustomobject]@{ Apps = @(); Problem = $(if ($Watch) { $Watch } else { 'the watcher did not start' }) } }
  $problem = $Watch.Stop()
  [pscustomobject]@{ Apps = @($Watch.Apps); Problem = $problem }
}

# True for an NTSTATUS error: 0xC0000000 and up.
function Test-CrashCode($Code) {
  $u = [int64]$Code
  if ($u -lt 0) { $u += 4294967296 }
  $u -ge 3221225472
}

# The verdict of one file, from flutter's exit code, its output (Get-RunEnd),
# what the watcher saw (Stop-AppWatch) and the error events for noted.exe. The
# meanings are at the top of this file.
function Get-RunVerdict($Code, $End, $Watch, $Errors, $LogProblem) {
  $ended = @($Watch.Apps | Where-Object { $_.Ended })
  # flutter ends the app with 0xFFFFFFFF.
  $byItself = @($ended | Where-Object { [int64]$_.Code -notin -1, 4294967295 })
  # Another Noted can crash meanwhile: an event is the app's when it has its
  # process id. With no app seen, every noted.exe event counts.
  $crashes = @($Errors | Where-Object {
      $m = "$($_.Message)"
      $_.ProviderName -eq 'Application Error' -and (@($Watch.Apps).Count -eq 0 -or @($Watch.Apps | Where-Object { $m -match ('(?i)\b0x{0:x}\b' -f $_.Id) }).Count -gt 0)
    })
  if ($crashes.Count -gt 0 -or @($byItself | Where-Object { Test-CrashCode $_.Code }).Count -gt 0) { return 'CRASH' }
  $complete = $End.Done -and $End.Unfinished.Count -eq 0
  if (@($byItself | Where-Object { -not $complete -or $null -eq $End.DoneAt -or $_.EndedAt -lt $End.DoneAt }).Count -gt 0) { return 'APP CLOSED' }
  # The connection ends as the app closes, and flutter may end the app before it
  # is done closing.
  if (-not $complete -and $End.CloseRequested) { return 'APP CLOSED' }
  # What is left ended after the results: only a normal end is no crash.
  if (@($byItself | Where-Object { $_.Code -ne 0 }).Count -gt 0) { return 'CRASH' }
  # A pass without a test in the output can't be read.
  if ($Code -eq 0 -and $null -ne $Code -and -not $End.LastTest) { return 'UNKNOWN' }
  if ($Code -eq 0 -and $null -ne $Code -and $End.Passed -and $complete -and -not $End.Failed) {
    # Nobody saw how the app ended: a crash as it closed would look like a pass.
    if ($LogProblem -and $ended.Count -eq 0) { return 'UNKNOWN' }
    return 'PASS'
  }
  if ($End.Failed -and $complete) { return 'TEST FAILED' }
  if (-not $End.LastTest) { return 'NOT STARTED' }
  if ($End.Unfinished.Count -gt 0) {
    $alive = -not $Watch.Problem -and @($Watch.Apps | Where-Object { -not $_.Ended }).Count -gt 0
    if ($alive -or $ended.Count -gt 0) { return 'CONNECTION LOST' }
  }
  'UNKNOWN'
}

# noted.exe's exit code in words.
function Get-AppEndText($Watch) {
  $parts = @(foreach ($a in $Watch.Apps) {
      if ($a.Ended) {
        $meaning = $(if ($a.Code -eq -1) { 'ended from outside, as flutter does' } elseif (Test-CrashCode $a.Code) { Get-ExitMeaning $a.Code })
        '0x{0:X8}{1}' -f $a.Code, $(if ($meaning) { " ($meaning)" })
      }
      elseif (-not $Watch.Problem) { 'none, still running' }
    })
  if ($Watch.Problem) { $parts += "unknown ($($Watch.Problem))" }
  elseif ($parts.Count -eq 0) { $parts += 'none, no noted.exe was seen' }
  $parts -join '; '
}

# The lines printed for a file that did not pass. $Code is $null when there is
# no exit code, and $RunError then says why flutter could not be run.
function Get-FailureReport([string]$File, [string]$Verdict, $Code, [string]$RunError, $End, $Watch, $Events) {
  "${File}: $Verdict"
  "  Last test started: $(if ($End.LastTest) { $End.LastTest } else { 'none' })"
  "  noted.exe's exit code: $(Get-AppEndText $Watch)"
  if ($RunError) { "  No exit code: flutter could not be run: $RunError" }
  elseif ($null -eq $Code) { '  No exit code: flutter gave none.' }
  else {
    $meaning = Get-ExitMeaning $Code
    "  flutter's exit code: {0} (0x{1:X8}){2}" -f $Code, $Code, $(if ($meaning) { ": $meaning" })
  }
  if ($End.Unfinished.Count -gt 0) { "  Did not complete: $($End.Unfinished.Count) tests, the first (running when they stopped): $($End.Unfinished[0])" }
  if ($End.LoadFailure) { "  The suite did not load: $($End.LoadFailure)" }
  if ($End.CloseRequested) { '  The app was asked to close its window (the close button, Alt+F4 or WM_CLOSE).' }
  if ($Events.Problem) { "  The Windows Application log couldn't be read: $($Events.Problem)" }
  elseif ($Events.Errors.Count -eq 0) { '  No Windows error events for noted.exe since the file started.' }
  foreach ($e in $Events.Errors) { Format-RunEvent $e }
}

# Runs `flutter test` for one file, showing its output and writing all of it
# and the exit code to $Log. Returns the file, its verdict, the last test
# started, noted.exe's end in words and flutter's code, $null when there is
# none.
function Invoke-TestFile([string]$File, [string[]]$Options, [string]$Log) {
  $ErrorActionPreference = 'Continue'
  $since = Get-Date
  $code = $null
  $runError = ''
  $lines = New-Object Collections.Generic.List[string]
  $times = New-Object Collections.Generic.List[datetime]
  $watch = $null; $seen = $null
  $writer = New-Object IO.StreamWriter($Log, $false, (New-Object Text.UTF8Encoding($false)))
  $writer.AutoFlush = $true
  try {
    $report = @($Options | Where-Object { $_ -match '^(?i)--reporter=' })
    $extra = @(if ($report.Count -eq 0) { '--reporter=expanded' })
    $watch = Start-AppWatch (Get-Location).ProviderPath ($Log -replace '\.log$', '.app.log')
    $global:LASTEXITCODE = $null
    try {
      # Write-Host keeps flutter's output out of this function's return value.
      & flutter test $File @Options -d windows @extra 2>&1 | ForEach-Object { $t = "$_"; $times.Add([datetime]::UtcNow); $lines.Add($t); $writer.WriteLine($t); Write-Host $t }
      $code = $LASTEXITCODE
    } catch {
      $runError = "$_"
      [Console]::Error.WriteLine("flutter could not be run: $_")
    }
    if ($null -eq $code) { $writer.WriteLine('exit code: none') }
    else { $writer.WriteLine(('exit code: {0} (0x{1:X8})' -f $code, $code)) }
    $seen = Stop-AppWatch $watch
    $end = Get-RunEnd $lines.ToArray() $times.ToArray()
    $events = Get-RunEvents $since
    $verdict = Get-RunVerdict $code $end $seen $events.Errors $events.Problem
    $app = Get-AppEndText $seen
    if ($verdict -eq 'PASS') {
      $writer.WriteLine("noted.exe's exit code: $app")
      if ($events.Problem) { $writer.WriteLine("The Windows Application log couldn't be read: $($events.Problem)") }
    }
    else { foreach ($r in @(Get-FailureReport $File $verdict $code $runError $end $seen $events)) { $writer.WriteLine($r); Write-Host $r } }
    foreach ($e in $events.Ends) { foreach ($r in @(Format-RunEvent $e)) { $writer.WriteLine($r) } }
  } finally {
    # Also on Ctrl+C.
    if ($null -eq $seen) { Stop-AppWatch $watch | Out-Null }
    $writer.Dispose()
  }
  [pscustomobject]@{ File = $File; Verdict = $verdict; LastTest = $end.LastTest; App = $app; Exit = $code }
}

# Runs every test file alone and returns the exit code: 0, 1 when a file
# failed or flutter could not be run, 2 for a refused argument or nothing to run.
function Invoke-IntegrationRun([string[]]$TestArgs, [bool]$DryRun) {
  $files = New-Object Collections.Generic.List[string]
  $options = New-Object Collections.Generic.List[string]
  $given = $false
  $valueOptions = 'name', 'plain-name', 'tags', 'exclude-tags', 'dart-define', 'dart-define-from-file', 'reporter', 'file-reporter', 'timeout', 'concurrency', 'flavor', 'device-user', 'shard-index', 'total-shards', 'test-randomize-ordering-seed', 'coverage-path', 'coverage-package', 'dds-port', 'debug-logs-dir', 'enable-experiment', 'packages', 'platform', 'wrap-column', 'frontend-server-starter-path'
  $here = (Get-Location).ProviderPath
  # The android check by text and by full path (the current folder may be inside android).
  $isAndroid = {
    param([string]$p)
    if (Test-AndroidPath $p) { return $true }
    try {
      $full = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $here $p }))
      return (Test-AndroidPath $full)
    } catch { return $false }
  }
  $refuseAndroid = { param([string]$a) [Console]::Error.WriteLine("Refused '$a': integration_test/android is for the Android emulator and is never run on Windows.") }
  foreach ($a in $TestArgs) {
    if ($a -match '^-') {
      $eq = $a.IndexOf('=')
      $name = $(if ($eq -ge 0) { $a.Substring(0, $eq) } else { $a }).ToLowerInvariant()
      $val = if ($eq -ge 0) { $a.Substring($eq + 1) } else { $null }
      $bare = $name -replace '^--', ''
      $msg = $null
      if ($a -eq '--') { $msg = "a bare '--' is not accepted" }
      elseif ($bare -eq 'device-id') { $msg = 'the device is always windows' }
      elseif ($bare -eq 'help' -or $bare -eq 'version') { $msg = "'$a' would be passed to every run and no test would run; use Get-Help for this script" }
      elseif ($null -eq $val -and ($valueOptions -contains $bare -or $bare -match '^local-(engine|web-sdk)')) { $msg = "an option's value is part of it: write $name=<value>" }
      elseif ($bare -eq 'machine' -or ($bare -eq 'reporter' -and $val -cne 'expanded')) { $msg = 'the verdicts are read from the expanded reporter; for another format add --file-reporter=<name>:<file>' }
      if ($a.Contains('"')) { $msg = 'a double quote cannot be passed on safely; leave it out (a value with a space needs no quotes inside the argument)' }
      if ($msg) { [Console]::Error.WriteLine("Refused '$a': $msg."); return 2 }
      if ($val -and (& $isAndroid $val)) { & $refuseAndroid $a; return 2 }
      $options.Add($a)
      continue
    }
    if ([string]::IsNullOrWhiteSpace($a) -or $a.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) {
      [Console]::Error.WriteLine("Refused '$a': not a usable file or folder name.")
      return 2
    }
    if (& $isAndroid $a) { & $refuseAndroid $a; return 2 }
    if (Test-Path -LiteralPath $a -PathType Container) {
      $given = $true
      $base = $a.TrimEnd('\', '/')
      $root = (Resolve-Path -LiteralPath $a).Path.TrimEnd('\')
      foreach ($f in @(Get-ChildItem -LiteralPath $a -Recurse -File -Filter '*_test.dart' | Sort-Object FullName)) {
        $rel = $f.FullName.Substring($root.Length).TrimStart('\')
        if (@((Get-PathSegments $rel) | Select-Object -SkipLast 1) -contains 'android') { continue }
        if (Test-AndroidPath $f.FullName) { continue }
        $files.Add($base + '\' + $rel)
      }
    }
    elseif (($a -match '(?i)\.dart$') -and (Test-Path -LiteralPath $a -PathType Leaf)) { $given = $true; $files.Add($a) }
    else {
      [Console]::Error.WriteLine("Refused '$a': not an existing .dart file or folder (options start with --).")
      return 2
    }
  }
  if (-not $given -and (Test-Path -LiteralPath 'integration_test' -PathType Container)) {
    foreach ($f in @(Get-ChildItem -LiteralPath 'integration_test' -File -Filter '*_test.dart' | Sort-Object Name)) { $files.Add('integration_test\' + $f.Name) }
  }
  $files = @($files | Select-Object -Unique)
  if ($files.Count -eq 0) {
    [Console]::Error.WriteLine('No integration test files found (run it from app/).')
    return 2
  }
  if ($DryRun) {
    foreach ($f in $files) { "flutter test $f $($options -join ' ') -d windows" | Out-Host }
    'scratch' | Out-Host
    return 0
  }
  if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine('flutter was not found on PATH: nothing was run.')
    return 1
  }

  Remove-StaleCmakeCache (Get-Location).Path | Out-Null

  $names = 'APPDATA', 'LOCALAPPDATA', 'PUB_CACHE', 'FLUTTER_SUPPRESS_ANALYTICS'
  $old = @{}
  foreach ($n in $names) { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
  $tmp = [IO.Path]::GetTempPath()
  $scratchApp = Join-Path $tmp ('noted_it_appdata_' + [guid]::NewGuid().ToString('N'))
  $scratchLocal = Join-Path $tmp ('noted_it_localappdata_' + [guid]::NewGuid().ToString('N'))
  $made = @()
  $results = @()
  $logDir = Join-Path $(if ($env:NOTED_IT_LOG_DIR) { $env:NOTED_IT_LOG_DIR } else { $tmp }) ('noted_it_log_{0}_{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N').Substring(0, 8))
  # The log writer takes a relative path from the process's folder, not from this one.
  $logDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($logDir)
  New-Item -ItemType Directory -Force $logDir | Out-Null
  Write-Host "Logs: $logDir"
  $encoding = $null
  try {
    # flutter writes UTF-8; Windows PowerShell would read it in the console's code page.
    try { $encoding = [Console]::OutputEncoding; [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false) } catch { }
    if (-not $old['PUB_CACHE'] -and $old['LOCALAPPDATA']) { $env:PUB_CACHE = Join-Path $old['LOCALAPPDATA'] 'Pub\Cache' }
    # A scratch APPDATA has no analytics opt-out of the user's: keep the tool quiet.
    $env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
    foreach ($d in $scratchApp, $scratchLocal) { New-Item -ItemType Directory -Force $d | Out-Null; $made += $d }
    $env:APPDATA = $scratchApp
    $env:LOCALAPPDATA = $scratchLocal
    $n = 0
    foreach ($f in $files) {
      $n++
      $log = Join-Path $logDir ('{0:d2}-{1}.log' -f $n, ($f -split '[\\/]')[-1])
      $results += Invoke-TestFile $f $options.ToArray() $log
    }
  } finally {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
    if ($encoding) { try { [Console]::OutputEncoding = $encoding } catch { } }
    foreach ($d in $made) { if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue } }
  }
  Write-Host 'Integration test summary:'
  foreach ($r in $results) {
    Write-Host ('  {0}  {1}' -f $r.Verdict, $r.File)
    Write-Host ('    last test started: {0}; noted.exe: {1}; flutter: {2}' -f $(if ($r.LastTest) { $r.LastTest } else { 'none' }), $r.App, $(if ($null -eq $r.Exit) { 'no exit code' } else { $r.Exit }))
  }
  Write-Host "Logs: $logDir"
  if ($results.Count -lt $files.Count -or @($results | Where-Object { $_.Verdict -ne 'PASS' }).Count -gt 0) { return 1 }
  0
}

if ($MyInvocation.InvocationName -eq '.') { return }

exit (Invoke-IntegrationRun $TestArgs $DryRun)
