// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Waits for noted.exe's window, then for some seconds, then does one thing to
// the run from outside. Logs the ends of the app and of every dart process.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Management;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class Inject {
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)] static extern int RmStartSession(out uint s, int f, StringBuilder key);
  [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)] static extern int RmRegisterResources(uint s, uint n, string[] files, uint a, IntPtr ap, uint sv, string[] svs);
  [DllImport("rstrtmgr.dll")] static extern int RmGetList(uint s, out uint need, ref uint n, IntPtr p, ref uint reasons);
  [DllImport("rstrtmgr.dll")] static extern int RmShutdown(uint s, uint flags, IntPtr cb);
  [DllImport("rstrtmgr.dll")] static extern int RmEndSession(uint s);
  static void Say(string s) { Console.WriteLine(DateTime.UtcNow.ToString("HH:mm:ss.fff") + " " + s); }
  static string Cmd(int pid) {
    using (var q = new ManagementObjectSearcher("select CommandLine from Win32_Process where ProcessId=" + pid))
      foreach (ManagementObject o in q.Get()) return "" + o["CommandLine"];
    return "";
  }
  static void Rm(string file, uint flags, bool shut) {
    uint s; Say("RmStartSession " + RmStartSession(out s, 0, new StringBuilder(64)));
    Say("RmRegisterResources " + RmRegisterResources(s, 1, new[] { file }, 0, IntPtr.Zero, 0, null));
    uint need, n = 0, why = 0; int r = RmGetList(s, out need, ref n, IntPtr.Zero, ref why); Say("RmGetList " + r + " processes " + need + " reasons " + why);
    if (shut) Say("RmShutdown " + RmShutdown(s, flags, IntPtr.Zero));
    RmEndSession(s);
  }
  public static int Main(string[] a) {
    string mode = a[0]; int wait = int.Parse(a[1]);
    Process app = null; IntPtr h = IntPtr.Zero;
    var limit = DateTime.UtcNow.AddMinutes(15);
    while (h == IntPtr.Zero && DateTime.UtcNow < limit) {
      foreach (var p in Process.GetProcessesByName("noted")) { app = p; try { h = p.MainWindowHandle; } catch (Exception) { } }
      Thread.Sleep(200);
    }
    if (h == IntPtr.Zero) { Say("no app"); return 4; }
    var keep = app.Handle; var watched = new Dictionary<int, Process>(); var names = new Dictionary<int, string>(); int dds = 0;
    foreach (var n in new[] { "dart", "dartvm", "dartaotruntime" }) foreach (var p in Process.GetProcessesByName(n)) {
      string c = Cmd(p.Id); bool isDds = c.Contains("development-service") || c.Contains("dds_aot");
      try { var k = p.Handle; } catch (Exception) { continue; }
      watched[p.Id] = p; names[p.Id] = n + (isDds ? " (DDS)" : c.Contains("flutter_tools") ? " (flutter tool)" : ""); if (isDds) dds = p.Id;
      Say(names[p.Id] + " pid " + p.Id);
    }
    string exe = app.MainModule.FileName;
    Thread.Sleep(wait * 1000);
    Say("INJECT " + mode);
    switch (mode) {
      case "dds": if (dds == 0) Say("no DDS found"); else watched[dds].Kill(); break;
      case "close": PostMessage(h, 0x10, IntPtr.Zero, IntPtr.Zero); break;
      case "rm-list": Rm(exe, 0, false); break;
      case "rm-app": Rm(exe, 0, true); break;
      case "rm-dds": Rm(watched[dds].MainModule.FileName, 0, true); break;
      case "endsession": PostMessage(h, 0x11, IntPtr.Zero, new IntPtr(1)); PostMessage(h, 0x16, new IntPtr(1), new IntPtr(1)); break;
      case "focus": {
        for (int i = 0; i < 60 && !app.HasExited; i++) { var p = Process.Start("notepad.exe"); Thread.Sleep(2500); try { SetForegroundWindow(p.MainWindowHandle); Thread.Sleep(1000); p.Kill(); } catch (Exception) { } }
        break;
      }
    }
    var end = DateTime.UtcNow.AddMinutes(9);
    while (!app.HasExited && DateTime.UtcNow < end) {
      foreach (var id in new List<int>(watched.Keys)) if (watched[id].HasExited) { Say(names[id] + " ended 0x" + watched[id].ExitCode.ToString("X8")); watched.Remove(id); }
      Thread.Sleep(5);
    }
    Say(app.HasExited ? "noted ended 0x" + app.ExitCode.ToString("X8") : "noted still runs");
    Thread.Sleep(1500);
    foreach (var id in watched.Keys) Say(names[id] + (watched[id].HasExited ? " ended 0x" + watched[id].ExitCode.ToString("X8") : " still runs"));
    return 0;
  }
}
