// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Logs, until its stop file exists: each noted.exe that starts and its exit
// code, each change of the foreground window, and each noted.exe window that
// appears, moves off or goes.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class Watch {
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr h);
  static string Name(uint pid) { try { return Process.GetProcessById((int)pid).ProcessName; } catch (Exception) { return "?"; } }
  public static int Main(string[] a) {
    var log = new StreamWriter(a[0], true, new UTF8Encoding(false)) { AutoFlush = true };
    Action<string> say = delegate(string s) { log.WriteLine(DateTime.UtcNow.ToString("HH:mm:ss.fff") + " " + s); };
    var live = new Dictionary<int, Process>(); var hung = new HashSet<int>(); var wins = new Dictionary<int, IntPtr>();
    IntPtr last = new IntPtr(-1); say("watching");
    while (!File.Exists(a[1])) {
      foreach (var p in Process.GetProcessesByName("noted")) {
        if (live.ContainsKey(p.Id)) { p.Dispose(); continue; }
        try { var keep = p.Handle; live[p.Id] = p; say("app start pid " + p.Id); } catch (Win32Exception e) { say("app pid " + p.Id + " can't be opened: " + e.Message); }
      }
      foreach (var id in new List<int>(live.Keys)) {
        var p = live[id];
        if (p.HasExited) { say("app end pid " + id + " code 0x" + p.ExitCode.ToString("X8") + " at " + p.ExitTime.ToUniversalTime().ToString("HH:mm:ss.fff")); live.Remove(id); wins.Remove(id); continue; }
        p.Refresh(); IntPtr w = p.MainWindowHandle, was; wins.TryGetValue(id, out was);
        if (w != was) { say("app pid " + id + " main window " + was + " -> " + w); wins[id] = w; }
        bool hu = w != IntPtr.Zero && IsHungAppWindow(w);
        if (hu != hung.Contains(id)) { say("app pid " + id + (hu ? " stopped answering" : " answers again")); if (hu) hung.Add(id); else hung.Remove(id); }
      }
      var f = GetForegroundWindow();
      if (f != last) {
        last = f; uint pid; GetWindowThreadProcessId(f, out pid); var t = new StringBuilder(80); GetWindowText(f, t, 80);
        say("foreground " + Name(pid) + " (" + pid + ") '" + t + "'");
      }
      Thread.Sleep(50);
    }
    say("done"); return 0;
  }
}
