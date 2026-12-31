// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A UI Automation client that starts the app, walks its accessibility tree on
// several threads without a pause and operates it at random from a seed.
// Exit: 0 the app lived, 3 the app ended, 4 no window or no tree.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;

public static class Monkey {
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint f, int dx, int dy, int d, IntPtr e);
  [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint f, IntPtr e);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr a, int x, int y, int w, int ht, uint f);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);

  static StreamWriter log;
  static readonly object gate = new object();
  static volatile bool stop;
  static long visited, walks, errors;
  static readonly List<AutomationElement> found = new List<AutomationElement>();

  static void Log(string s) {
    lock (gate) { log.WriteLine(DateTime.UtcNow.ToString("HH:mm:ss.fff") + " " + s); log.Flush(); }
  }

  static void Walk(IntPtr h, int seed) {
    var rnd = new Random(seed);
    var w = TreeWalker.RawViewWalker;
    while (!stop) {
      try {
        var stack = new Stack<AutomationElement>();
        stack.Push(AutomationElement.FromHandle(h));
        var seen = new List<AutomationElement>();
        while (stack.Count > 0 && !stop) {
          var e = stack.Pop();
          Interlocked.Increment(ref visited);
          try {
            var c = e.Current;
            string n = c.Name; var t = c.ControlType;
            if (t != ControlType.Pane && t != ControlType.Window && t != ControlType.Text) seen.Add(e);
            // Forwards or backwards, as screen readers do both.
            bool back = rnd.Next(2) == 0;
            var k = back ? w.GetLastChild(e) : w.GetFirstChild(e);
            while (k != null && !stop) { stack.Push(k); k = back ? w.GetPreviousSibling(k) : w.GetNextSibling(k); }
          } catch (Exception) { Interlocked.Increment(ref errors); }
        }
        Interlocked.Increment(ref walks);
        lock (found) { found.Clear(); found.AddRange(seen); }
      } catch (Exception) { Interlocked.Increment(ref errors); Thread.Sleep(20); }
    }
  }

  static void Key(byte vk, bool ctrl, bool shift) {
    if (ctrl) keybd_event(0x11, 0, 0, IntPtr.Zero);
    if (shift) keybd_event(0x10, 0, 0, IntPtr.Zero);
    keybd_event(vk, 0, 0, IntPtr.Zero); keybd_event(vk, 0, 2, IntPtr.Zero);
    if (shift) keybd_event(0x10, 0, 2, IntPtr.Zero);
    if (ctrl) keybd_event(0x11, 0, 2, IntPtr.Zero);
  }

  static void Click(int x, int y, bool right, int times) {
    SetCursorPos(x, y);
    for (int i = 0; i < times; i++) {
      mouse_event(right ? 8u : 2u, 0, 0, 0, IntPtr.Zero); mouse_event(right ? 16u : 4u, 0, 0, 0, IntPtr.Zero);
    }
  }

  // Other windows of the app (file pickers) are closed, so the app isn't left waiting.
  static void CloseOthers(int pid, IntPtr main) {
    EnumWindows(delegate(IntPtr h, IntPtr l) {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid && h != main && IsWindowVisible(h)) {
        var s = new StringBuilder(64); GetClassName(h, s, 64);
        if (s.ToString() == "#32770") { Log("close dialog window"); PostMessage(h, 0x10, IntPtr.Zero, IntPtr.Zero); }
      }
      return true;
    }, IntPtr.Zero);
  }

  // Walks every noted.exe that another program starts, until the stop file exists.
  static int Attach(string stopFile, string logPath, int walkers) {
    log = new StreamWriter(logPath, false, new UTF8Encoding(false));
    while (!File.Exists(stopFile)) {
      Process p = null;
      foreach (var q in Process.GetProcessesByName("noted")) p = q;
      if (p == null) { Thread.Sleep(200); continue; }
      try {
        var keep = p.Handle; IntPtr h = IntPtr.Zero;
        while (!p.HasExited && h == IntPtr.Zero) { Thread.Sleep(100); p.Refresh(); h = p.MainWindowHandle; }
        if (p.HasExited) continue;
        stop = false; visited = walks = errors = 0; Log("walking pid " + p.Id);
        for (int i = 0; i < walkers; i++) { int s = i; var t = new Thread(delegate() { Walk(h, s); }); t.IsBackground = true; t.SetApartmentState(ApartmentState.MTA); t.Start(); }
        while (!p.HasExited && !File.Exists(stopFile)) Thread.Sleep(100);
        stop = true; Log("walks " + walks + " nodes " + visited + " errors " + errors + (p.HasExited ? " ended 0x" + p.ExitCode.ToString("X8") : ""));
        Thread.Sleep(1000);
      } catch (Exception e) { Log(e.GetType().Name + " " + e.Message); Thread.Sleep(500); }
    }
    return 0;
  }

  public static int Main(string[] a) {
    if (a[0] == "attach") return Attach(a[1], a[2], int.Parse(a[3]));
    string exe = a[0], logPath = a[1]; int seed = int.Parse(a[2]), seconds = int.Parse(a[3]), walkers = int.Parse(a[4]);
    SetProcessDPIAware();
    log = new StreamWriter(logPath, false, new UTF8Encoding(false));
    var psi = new ProcessStartInfo(exe) { UseShellExecute = false, RedirectStandardError = true, RedirectStandardOutput = true, WorkingDirectory = Path.GetDirectoryName(exe) };
    var p = Process.Start(psi);
    DataReceivedEventHandler line = delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) Log("app: " + e.Data); };
    p.ErrorDataReceived += line; p.OutputDataReceived += line; p.BeginErrorReadLine(); p.BeginOutputReadLine();
    Log("started pid " + p.Id + " seed " + seed + " walkers " + walkers);
    IntPtr h = IntPtr.Zero;
    for (int i = 0; i < 300 && h == IntPtr.Zero && !p.HasExited; i++) { Thread.Sleep(100); p.Refresh(); h = p.HasExited ? IntPtr.Zero : p.MainWindowHandle; }
    if (h == IntPtr.Zero) { Log("no window"); return 4; }
    Thread.Sleep(3000);
    var threads = new List<Thread>();
    for (int i = 0; i < walkers; i++) {
      int s = seed * 100 + i;
      var t = new Thread(delegate() { Walk(h, s); }); t.IsBackground = true; t.SetApartmentState(ApartmentState.MTA); t.Start(); threads.Add(t);
    }
    var rnd = new Random(seed);
    var end = DateTime.UtcNow.AddSeconds(seconds); var report = DateTime.UtcNow; int acts = 0; long peak = 0;
    while (DateTime.UtcNow < end && !p.HasExited) {
      Thread.Sleep(rnd.Next(60, 350));
      if (p.HasExited) break;
      CloseOthers(p.Id, h);
      if (GetForegroundWindow() != h) { ShowWindow(h, 9); SetForegroundWindow(h); }
      if ((DateTime.UtcNow - report).TotalSeconds > 5) {
        report = DateTime.UtcNow; int n; lock (found) n = found.Count; peak = Math.Max(peak, n);
        Log("walks " + walks + " nodes " + visited + " errors " + errors + " controls " + n + " acts " + acts);
      }
      acts++;
      int r = rnd.Next(100);
      if (r < 62) {
        AutomationElement e = null; lock (found) if (found.Count > 0) e = found[rnd.Next(found.Count)];
        if (rnd.Next(2) == 0) lock (found) for (int k = 0; k < 40 && found.Count > 0; k++) {
          var q = found[rnd.Next(found.Count)]; string nm = ""; try { nm = q.Current.Name ?? ""; } catch (Exception) { }
          if (nm == "File" || nm == "Edit" || nm == "View" || nm == "Help" || nm.StartsWith("Pages") || nm == "Insert") { e = q; break; }
        }
        if (e == null) continue;
        try {
          var c = e.Current; var b = c.BoundingRectangle; string name = c.Name ?? "";
          if (name.IndexOf("Close", StringComparison.Ordinal) == 0 || name == "Minimize" || b.IsEmpty) continue;
          bool right = rnd.Next(6) == 0;
          Log((right ? "right-click " : "click ") + c.ControlType.ProgrammaticName + " '" + name.Replace('\n', ' ').Substring(0, Math.Min(40, name.Length)) + "'");
          Click((int)(b.Left + b.Width / 2), (int)(b.Top + b.Height / 2), right, rnd.Next(5) == 0 ? 2 : 1);
        } catch (Exception) { }
      } else if (r < 72) { Log("esc"); Key(0x1B, false, false); }
      else if (r < 78) { Log("ctrl+n"); Key(0x4E, true, false); }
      else if (r < 81) { Log("ctrl+f"); Key(0x46, true, rnd.Next(2) == 0); }
      else if (r < 84) { Log("ctrl+z"); Key(0x5A, true, false); }
      else if (r < 88) { Log("tab"); Key(9, false, rnd.Next(2) == 0); }
      else if (r < 91) { Log("enter"); Key(13, false, false); }
      else if (r < 98) { Log("type"); for (int i = 0; i < 5; i++) Key((byte)(0x41 + rnd.Next(26)), false, false); }
      else { int w = rnd.Next(500, 950), ht = rnd.Next(400, 900); Log("size " + w + "x" + ht); SetWindowPos(h, IntPtr.Zero, 5, 5, w, ht, 4); }
    }
    bool gone = p.HasExited; stop = true;
    Log("walks " + walks + " nodes " + visited + " errors " + errors + " peak controls " + peak + " acts " + acts);
    if (gone) { p.WaitForExit(); Log("APP ENDED code 0x" + p.ExitCode.ToString("X8")); return 3; }
    Log("app lived"); p.Kill(); return peak < 3 ? 4 : 0;
  }
}
