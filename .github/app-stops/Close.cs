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
    if (mode.Contains("menu")) { Key(0x12, false); Thread.Sleep(600); Key(0x1B, false); Thread.Sleep(300); }
    Key(0x4E, true); Thread.Sleep(2500);
    foreach (char c in "QZXWVK") { Key((byte)c, false); Thread.Sleep(15); }
    Thread.Sleep(60);
    int tops = Tops(p);
    PostMessage(h, 0x10, IntPtr.Zero, IntPtr.Zero);
    bool ended = p.WaitForExit(20000); if (ended) p.WaitForExit(); else p.Kill();
    bool saved = false;
    foreach (var f in Directory.GetFiles(data, "*", SearchOption.AllDirectories)) try { if (File.ReadAllText(f).IndexOf("qzxwvk", StringComparison.OrdinalIgnoreCase) >= 0) { saved = true; Say("   text in " + Path.GetExtension(f)); } } catch (IOException) { }
    Say("RESULT " + mode + ": top windows " + tops + ", app asked to save " + asked + ", ended " + ended + (ended ? " code 0x" + p.ExitCode.ToString("X8") : "") + ", typed text on disk " + saved);
    return 0;
  }
}
