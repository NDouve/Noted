// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Closes the app as its X does and says whether it saved first.
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;

public static class CloseApp {
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumThreadWindows(uint t, EnumProc f, IntPtr l);
  [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint f, IntPtr x);
  static void Say(string s) { Console.WriteLine(DateTime.UtcNow.ToString("HH:mm:ss.fff") + " " + s); }
  static void Key(byte vk, bool ctrl) {
    if (ctrl) keybd_event(0x11, 0, 0, IntPtr.Zero);
    keybd_event(vk, 0, 0, IntPtr.Zero); keybd_event(vk, 0, 2, IntPtr.Zero);
    if (ctrl) keybd_event(0x11, 0, 2, IntPtr.Zero);
  }
  static int Tops(Process p) {
    int n = 0; p.Refresh();
    foreach (ProcessThread t in p.Threads) EnumThreadWindows((uint)t.Id, delegate(IntPtr h, IntPtr l) {
      if (GetParent(h) == IntPtr.Zero) { n++; var s = new StringBuilder(128); GetClassName(h, s, 128); Say("   top window '" + s + "' visible " + IsWindowVisible(h)); }
      return true;
    }, IntPtr.Zero);
    return n;
  }
  static int Walk(AutomationElement e, int depth) {
    int n = 1; if (depth > 40) return n;
    try { for (var k = TreeWalker.RawViewWalker.GetFirstChild(e); k != null; k = TreeWalker.RawViewWalker.GetNextSibling(k)) n += Walk(k, depth + 1); } catch (Exception) { }
    return n;
  }
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint f, uint x, uint y, uint d, IntPtr e);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  static bool ClickNamed(IntPtr h, string start) {
    for (int i = 0; i < 20; i++) {
      var q = new System.Collections.Generic.Queue<AutomationElement>(); q.Enqueue(AutomationElement.FromHandle(h));
      while (q.Count > 0) {
        var e = q.Dequeue();
        try {
          if ((e.Current.Name ?? "").StartsWith(start, StringComparison.Ordinal) && e.Current.BoundingRectangle.Width > 0 && e.Current.BoundingRectangle.Width < 700) {
            var b = e.Current.BoundingRectangle; Say("   click '" + e.Current.Name + "'");
            SetCursorPos((int)(b.Left + b.Width / 2), (int)(b.Top + b.Height / 2)); Thread.Sleep(250); mouse_event(1, 1, 0, 0, IntPtr.Zero); Thread.Sleep(250); mouse_event(2, 0, 0, 0, IntPtr.Zero); Thread.Sleep(60); mouse_event(4, 0, 0, 0, IntPtr.Zero); Thread.Sleep(900); return true;
          }
          for (var k = TreeWalker.RawViewWalker.GetFirstChild(e); k != null; k = TreeWalker.RawViewWalker.GetNextSibling(k)) q.Enqueue(k);
        } catch (Exception) { }
      }
      Thread.Sleep(300);
    }
    Say("   nothing named " + start); return false;
  }
  static void ClosePicker(int pid) {
    for (int i = 0; i < 40; i++) {
      bool found = false;
      EnumWindows(delegate(IntPtr h, IntPtr l) {
        uint q; GetWindowThreadProcessId(h, out q); var s = new StringBuilder(64); GetClassName(h, s, 64);
        if (q == pid && IsWindowVisible(h) && s.ToString() == "#32770") { found = true; PostMessage(h, 0x10, IntPtr.Zero, IntPtr.Zero); }
        return true;
      }, IntPtr.Zero);
      if (found) { Say("   file dialog closed"); Thread.Sleep(1500); return; }
      Thread.Sleep(250);
    }
    Say("   no file dialog; the process's windows:");
    EnumWindows(delegate(IntPtr h, IntPtr l) {
      uint q; GetWindowThreadProcessId(h, out q); if (q != pid) return true;
      var s = new StringBuilder(128); GetClassName(h, s, 128); Say("   window '" + s + "' visible " + IsWindowVisible(h) + " parent " + GetParent(h)); return true;
    }, IntPtr.Zero);
  }
  public static int Main(string[] a) {
    string exe = a[0], data = a[1], mode = a[2];
    Directory.CreateDirectory(data + "\\r"); Directory.CreateDirectory(data + "\\l");
    var psi = new ProcessStartInfo(exe) { UseShellExecute = false, RedirectStandardError = true, RedirectStandardOutput = true, WorkingDirectory = Path.GetDirectoryName(exe) };
    psi.EnvironmentVariables["APPDATA"] = data + "\\r"; psi.EnvironmentVariables["LOCALAPPDATA"] = data + "\\l";
    bool asked = false; var p = Process.Start(psi);
    DataReceivedEventHandler line = delegate(object s, DataReceivedEventArgs e) { if (e.Data == null) return; if (e.Data.Contains("close requested")) asked = true; Say("app: " + e.Data); };
    p.ErrorDataReceived += line; p.OutputDataReceived += line; p.BeginErrorReadLine(); p.BeginOutputReadLine();
    IntPtr h = IntPtr.Zero;
    for (int i = 0; i < 300 && h == IntPtr.Zero && !p.HasExited; i++) { Thread.Sleep(100); p.Refresh(); h = p.HasExited ? IntPtr.Zero : p.MainWindowHandle; }
    if (h == IntPtr.Zero) { Say("RESULT " + mode + ": no window"); return 4; }
    Thread.Sleep(4000);
    if (mode.Contains("uia")) Say("walked " + Walk(AutomationElement.FromHandle(h), 0));
    SetForegroundWindow(h); Thread.Sleep(300);
    if (mode.Contains("picker")) { foreach (var item in a[3].Split('|')) { ClickNamed(h, "File"); if (ClickNamed(h, item)) ClosePicker(p.Id); SetForegroundWindow(h); keybd_event(0x1B, 0, 0, IntPtr.Zero); keybd_event(0x1B, 0, 2, IntPtr.Zero); Thread.Sleep(400); } SetForegroundWindow(h); Thread.Sleep(300); }
    if (mode.Contains("menu")) { Key(0x12, false); Thread.Sleep(600); Key(0x1B, false); Thread.Sleep(300); }
    Key(0x4E, true); Thread.Sleep(2500);
    foreach (char c in "QZXWVK") { Key((byte)c, false); Thread.Sleep(15); }
    Thread.Sleep(60);
    int tops = Tops(p);
    PostMessage(h, 0x10, IntPtr.Zero, IntPtr.Zero);
    bool ended = p.WaitForExit(20000); if (ended) p.WaitForExit(); else p.Kill();
    bool saved = false;
    var all = new System.Collections.Generic.List<string>(Directory.GetFiles(data, "*", SearchOption.AllDirectories));
    string docs = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
    if (Directory.Exists(docs + "\\Noted")) all.AddRange(Directory.GetFiles(docs + "\\Noted", "*", SearchOption.AllDirectories));
    foreach (var f in all) try { if (File.ReadAllText(f).IndexOf("qzxwvk", StringComparison.OrdinalIgnoreCase) >= 0) { saved = true; Say("   text in " + Path.GetExtension(f)); File.Delete(f); } } catch (IOException) { }
    Say("RESULT " + mode + ": top windows " + tops + ", app asked to save " + asked + ", ended " + ended + (ended ? " code 0x" + p.ExitCode.ToString("X8") : "") + ", typed text on disk " + saved);
    return 0;
  }
}
