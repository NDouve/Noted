// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Temporary: clicks Edit and, right after, Pages in a narrow window, and
// counts the accessibility updates the engine refuses.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows;
using System.Windows.Automation;

public static class Drawer {
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] static extern void mouse_event(uint f, int x, int y, int d, IntPtr e);
  [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint f, IntPtr x);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr a, int x, int y, int w, int ht, uint f);
  static int refused; static string first;
  static void Say(string s) { Console.WriteLine(DateTime.UtcNow.ToString("HH:mm:ss.fff") + " " + s); }
  static void Key(byte vk) { keybd_event(vk, 0, 0, IntPtr.Zero); keybd_event(vk, 0, 2, IntPtr.Zero); }
  static Dictionary<string, Rect> All(IntPtr h) {
    var r = new Dictionary<string, Rect>();
    var q = new Queue<AutomationElement>(); q.Enqueue(AutomationElement.FromHandle(h));
    while (q.Count > 0) {
      var e = q.Dequeue();
      try {
        string n = (e.Current.Name ?? "").Split('\n')[0]; var b = e.Current.BoundingRectangle;
        if (n != "" && !b.IsEmpty && b.Width < 400 && !r.ContainsKey(n)) r[n] = b;
        for (var k = TreeWalker.RawViewWalker.GetFirstChild(e); k != null; k = TreeWalker.RawViewWalker.GetNextSibling(k)) q.Enqueue(k);
      } catch (Exception) { }
    }
    return r;
  }
  static void Go(Rect b) { SetCursorPos((int)(b.Left + b.Width / 2), (int)(b.Top + b.Height / 2)); }
  static void Down() { mouse_event(2, 0, 0, 0, IntPtr.Zero); mouse_event(4, 0, 0, 0, IntPtr.Zero); }
  public static int Main(string[] a) {
    SetProcessDPIAware();
    string data = a[1]; Directory.CreateDirectory(data + "\\r"); Directory.CreateDirectory(data + "\\l");
    var psi = new ProcessStartInfo(a[0]) { UseShellExecute = false, RedirectStandardError = true, RedirectStandardOutput = true, WorkingDirectory = Path.GetDirectoryName(a[0]) };
    psi.EnvironmentVariables["APPDATA"] = data + "\\r"; psi.EnvironmentVariables["LOCALAPPDATA"] = data + "\\l";
    var p = Process.Start(psi);
    DataReceivedEventHandler line = delegate(object s, DataReceivedEventArgs e) { if (e.Data != null && e.Data.Contains("AXTree")) { refused++; if (first == null) first = e.Data; } };
    p.ErrorDataReceived += line; p.OutputDataReceived += line; p.BeginErrorReadLine(); p.BeginOutputReadLine();
    IntPtr h = IntPtr.Zero;
    for (int i = 0; i < 300 && h == IntPtr.Zero && !p.HasExited; i++) { Thread.Sleep(100); p.Refresh(); h = p.HasExited ? IntPtr.Zero : p.MainWindowHandle; }
    if (h == IntPtr.Zero) { Say("no window"); return 4; }
    Thread.Sleep(4000); SetForegroundWindow(h);
    SetWindowPos(h, IntPtr.Zero, 20, 20, 640, 700, 4); Thread.Sleep(1000);
    All(h); Thread.Sleep(1500);
    int both = 0, drawers = 0, menus = 0, rounds = 0;
    foreach (int gap in new[] { 0, 0, 0, 5, 5, 10, 10, 20, 20, 40, 40, 80, 80, 150, 0, 0, 5, 10, 20, 40 }) {
      if (p.HasExited) break;
      var c = All(h); Rect e = Rect.Empty, g = Rect.Empty;
      foreach (var k in c) { if (k.Key == "Edit") e = k.Value; if (k.Key.StartsWith("Pages") && k.Value.Width < 80) g = k.Value; }
      if (e.IsEmpty || g.IsEmpty) { Say("missing Edit " + e + " Pages " + g + " in: " + string.Join("|", new List<string>(c.Keys).ToArray())); Key(0x1B); Thread.Sleep(600); continue; }
      rounds++; int was = refused;
      Go(e); Thread.Sleep(300); Down(); if (gap > 0) Thread.Sleep(gap); Go(g); Down();
      Thread.Sleep(900); Key(0x28); Thread.Sleep(400); Key(0x28); Thread.Sleep(400);
      var d = All(h); bool menu = false; foreach (var k in d.Keys) if (k.StartsWith("Undo") || k.StartsWith("Select all")) menu = true;
      bool drawer = d.ContainsKey("New page") || !d.ContainsKey("Edit");
      if (menu) menus++; if (drawer) drawers++; if (menu && drawer) both++;
      Say("gap " + gap + ": refused " + (refused - was) + " menu " + menu + " drawer " + drawer);
      Key(0x1B); Thread.Sleep(400); Key(0x1B); Thread.Sleep(400);
      SetCursorPos(20 + 600, 20 + 500); Down(); Thread.Sleep(700);
    }
    bool gone = p.HasExited; if (gone) p.WaitForExit();
    Say("RESULT rounds " + rounds + ", refused " + refused + ", " + (gone ? "ENDED 0x" + p.ExitCode.ToString("X8") : "lived") + ", menu seen " + menus + ", drawer seen " + drawers + ", first: " + first);
    if (!gone) p.Kill(); return 0;
  }
}
