// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "flutter_window.h"

#include <commctrl.h>
// For the SHA-256 of the clipboard's text (the secure clipboard's native check).
#include <bcrypt.h>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

#pragma comment(lib, "bcrypt.lib")

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr UINT_PTR kViewSubclassId = 1;

// Windows 10 2004 and later; older SDK headers don't name it.
#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

// |text| (UTF-8) as UTF-16.
std::wstring Utf16FromUtf8(const std::string& text) {
  if (text.empty()) {
    return std::wstring();
  }
  int length = MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                   static_cast<int>(text.size()), nullptr, 0);
  if (length <= 0) {
    return std::wstring();
  }
  std::wstring out(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      out.data(), length);
  return out;
}

// Puts |size| bytes from |data| on the open clipboard as |format|.
bool SetClipboardBytes(UINT format, const void* data, size_t size) {
  HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, size == 0 ? 1 : size);
  if (memory == nullptr) {
    return false;
  }
  void* target = GlobalLock(memory);
  if (target == nullptr) {
    GlobalFree(memory);
    return false;
  }
  if (size > 0) {
    memcpy(target, data, size);
  }
  GlobalUnlock(memory);
  if (SetClipboardData(format, memory) == nullptr) {
    GlobalFree(memory);
    return false;
  }
  return true;
}

// Puts the formats that keep the open clipboard's content out of clipboard
// monitors, Win+V history and the cloud clipboard. False when one of them could
// not be registered or set: nothing secret may go on the clipboard then.
bool SetClipboardExclusions() {
  const wchar_t* const names[] = {
      L"ExcludeClipboardContentFromMonitorProcessing",
      L"CanIncludeInClipboardHistory",
      L"CanUploadToCloudClipboard",
  };
  const DWORD zero = 0;
  for (const wchar_t* name : names) {
    const UINT format = RegisterClipboardFormatW(name);
    if (format == 0 || !SetClipboardBytes(format, &zero, sizeof(zero))) {
      return false;
    }
  }
  return true;
}

// Writes |text| as a secure copy: the exclusion formats first, then the text.
// Without all of them no text is put there and the copy fails.
// |sequence| receives the clipboard sequence number after the write. Closing
// the clipboard adds the synthesized text formats (CF_TEXT, CF_OEMTEXT,
// CF_LOCALE), each raising the number, so it is read after the close, from a
// reopen (which changes nothing), and only while |owner| still owns the
// clipboard. 0 means the copy was already replaced (or the reopen failed).
bool WriteSecureClipboard(HWND owner, const std::string& text,
                          DWORD* sequence) {
  if (!OpenClipboard(owner)) {
    return false;
  }
  bool ok = EmptyClipboard() != 0 && SetClipboardExclusions();
  if (ok) {
    std::wstring wide = Utf16FromUtf8(text);
    ok = SetClipboardBytes(CF_UNICODETEXT, wide.c_str(),
                           (wide.size() + 1) * sizeof(wchar_t));
  }
  if (!ok) {
    // A failed write leaves nothing of ours behind: the clipboard is still
    // open and ours, so what was put on it before the failure is emptied.
    EmptyClipboard();
  }
  CloseClipboard();
  *sequence = 0;
  for (int attempt = 0; ok && attempt < 5; ++attempt) {
    if (OpenClipboard(owner)) {
      if (GetClipboardOwner() == owner) {
        *sequence = GetClipboardSequenceNumber();
      }
      CloseClipboard();
      break;
    }
    Sleep(10);
  }
  return ok;
}

enum class ClearResult { kBusy, kNotOurs, kCleared };

// SHA-256 of |data|; false when the hash can't be made.
bool Sha256(const std::string& data, std::vector<uint8_t>* out) {
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(
          &algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0))) {
    return false;
  }
  out->assign(32, 0);
  const NTSTATUS status = BCryptHash(
      algorithm, nullptr, 0,
      reinterpret_cast<PUCHAR>(const_cast<char*>(data.data())),
      static_cast<ULONG>(data.size()), out->data(),
      static_cast<ULONG>(out->size()));
  BCryptCloseAlgorithmProvider(algorithm, 0);
  return BCRYPT_SUCCESS(status);
}

enum class ReadResult { kRead, kNoText, kFailed };

// The text on the open clipboard (CF_UNICODETEXT) as UTF-8. kNoText: the
// clipboard holds no such format (evidence that it was replaced). kFailed: the
// text is there but couldn't be read (the answer can't be told).
ReadResult ReadClipboardText(std::string* out) {
  if (!IsClipboardFormatAvailable(CF_UNICODETEXT)) {
    return ReadResult::kNoText;
  }
  HANDLE handle = GetClipboardData(CF_UNICODETEXT);
  if (handle == nullptr) {
    return ReadResult::kFailed;
  }
  const wchar_t* wide = static_cast<const wchar_t*>(GlobalLock(handle));
  if (wide == nullptr) {
    return ReadResult::kFailed;
  }
  const int length =
      WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0, nullptr, nullptr);
  bool ok = length > 0;
  if (ok) {
    std::string buffer(static_cast<size_t>(length), '\0');
    ok = WideCharToMultiByte(CP_UTF8, 0, wide, -1, buffer.data(), length,
                             nullptr, nullptr) > 0;
    if (ok) {
      buffer.resize(static_cast<size_t>(length) - 1);
      *out = std::move(buffer);
    }
  }
  GlobalUnlock(handle);
  return ok ? ReadResult::kRead : ReadResult::kFailed;
}

// Empties the clipboard only while |owner| still owns it, its sequence number
// is still |expected| (Noted's own write) and the SHA-256 of its text is
// |digest| (R6), all checked and cleared under the same clipboard lock. The
// text never leaves this function. With |expected| 0, ownership and the digest
// decide; an app that writes the same text without EmptyClipboard is then a
// known limit. kNotOurs only on evidence of replacement (another owner, another
// sequence number, no text, another digest); a check that can't be made
// (a failed read, lock or hash) is kBusy, an error that Dart retries (R-4).
ClearResult ClearClipboardIfOurs(HWND owner, DWORD expected,
                                 const std::vector<uint8_t>& digest) {
  if (!OpenClipboard(owner)) {
    return ClearResult::kBusy;
  }
  ClearResult result = ClearResult::kNotOurs;
  // 0: the copy couldn't record its number (a busy reopen); ownership and the
  // digest decide then, as any other app's copy changes the owner.
  if (GetClipboardOwner() == owner &&
      (expected == 0 || GetClipboardSequenceNumber() == expected)) {
    std::string text;
    std::vector<uint8_t> actual;
    const ReadResult read = ReadClipboardText(&text);
    if (read == ReadResult::kFailed) {
      result = ClearResult::kBusy;
    } else if (read == ReadResult::kRead) {
      if (!Sha256(text, &actual)) {
        result = ClearResult::kBusy;
      } else if (actual == digest) {
        result =
            EmptyClipboard() != 0 ? ClearResult::kCleared : ClearResult::kBusy;
      }
    }
    std::fill(text.begin(), text.end(), '\0');
  }
  CloseClipboard();
  return result;
}

// The Flutter view is a child covering the client area, so it would answer
// every hit test itself. Where the frame (the parent) answers anything but
// HTCLIENT (caption, caption buttons, top resize band) it is transparent, so
// the parent's answer applies. Does nothing while the custom frame is off.
LRESULT CALLBACK ViewSubclassProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam, UINT_PTR, DWORD_PTR ref) {
  auto* window = reinterpret_cast<Win32Window*>(ref);
  if (message == WM_NCHITTEST && window != nullptr &&
      window->custom_frame()) {
    HWND parent = GetParent(hwnd);
    if (parent != nullptr) {
      LRESULT hit = SendMessage(parent, WM_NCHITTEST, 0, lparam);
      if (hit != HTCLIENT) {
        return HTTRANSPARENT;
      }
    }
  }
  return DefSubclassProc(hwnd, message, wparam, lparam);
}

bool ToDouble(const EncodableValue& v, double* out) {
  if (const auto* d = std::get_if<double>(&v)) {
    *out = *d;
    return true;
  }
  if (const auto* i = std::get_if<int32_t>(&v)) {
    *out = *i;
    return true;
  }
  if (const auto* l = std::get_if<int64_t>(&v)) {
    *out = static_cast<double>(*l);
    return true;
  }
  return false;
}

// [left, top, right, bottom] in logical pixels.
bool ToRect(const EncodableValue& v, Win32Window::DipRect* out) {
  const auto* list = std::get_if<EncodableList>(&v);
  if (list == nullptr || list->size() != 4) {
    return false;
  }
  double n[4];
  for (int i = 0; i < 4; ++i) {
    if (!ToDouble((*list)[i], &n[i])) {
      return false;
    }
  }
  *out = {n[0], n[1], n[2], n[3]};
  return true;
}

const char* ButtonName(int button) {
  switch (button) {
    case Win32Window::kMinimize:
      return "minimize";
    case Win32Window::kMaximize:
      return "maximize";
    case Win32Window::kClose:
      return "close";
  }
  return "none";
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  open_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "noted/open_files",
          &flutter::StandardMethodCodec::GetInstance());
  open_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "ready") {
          dart_ready_ = true;
          flutter::EncodableList list;
          for (const auto& p : pending_paths_) {
            list.push_back(flutter::EncodableValue(p));
          }
          pending_paths_.clear();
          result->Success(flutter::EncodableValue(list));
        } else {
          result->NotImplemented();
        }
      });
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "noted/window",
          &flutter::StandardMethodCodec::GetInstance());
  pdf_render_ = std::make_unique<PdfRender>(
      flutter_controller_->engine()->messenger(), GetHandle());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleWindowCall(call, std::move(result)); });
  secure_clipboard_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "noted/secure_clipboard",
          &flutter::StandardMethodCodec::GetInstance());
  secure_clipboard_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleSecureClipboardCall(call, std::move(result));
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  view_hwnd_ = flutter_controller_->view()->GetNativeWindow();
  SetWindowSubclass(view_hwnd_, ViewSubclassProc, kViewSubclassId,
                   reinterpret_cast<DWORD_PTR>(this));

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::HandleWindowCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    result->Error("no_window", "The window is gone.");
    return;
  }
  if (method == "enable") {
    // {enabled: bool}, default true. Off is a normal captioned window.
    bool enabled = true;
    if (const auto* args = std::get_if<EncodableMap>(call.arguments())) {
      auto it = args->find(EncodableValue("enabled"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) enabled = *b;
      }
    }
    SetCustomFrame(enabled);
    result->Success();
  } else if (method == "setCaptionRects") {
    // {buttons: {minimize, maximize, close: [l, t, r, b]},
    //  interactive: [[l, t, r, b], ...]}, logical px in the client area.
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    if (args == nullptr) {
      result->Error("bad_args", "Expected a map.");
      return;
    }
    DipRect buttons[4];
    auto bit = args->find(EncodableValue("buttons"));
    if (bit != args->end()) {
      if (const auto* map = std::get_if<EncodableMap>(&bit->second)) {
        for (int b = kMinimize; b <= kClose; ++b) {
          auto rit = map->find(EncodableValue(ButtonName(b)));
          if (rit != map->end() && !ToRect(rit->second, &buttons[b])) {
            result->Error("bad_args", "A button rect is not [l, t, r, b].");
            return;
          }
        }
      }
    }
    std::vector<DipRect> interactive;
    auto iit = args->find(EncodableValue("interactive"));
    if (iit != args->end()) {
      if (const auto* list = std::get_if<EncodableList>(&iit->second)) {
        for (const auto& v : *list) {
          DipRect r;
          if (!ToRect(v, &r)) {
            result->Error("bad_args", "A rect is not [l, t, r, b].");
            return;
          }
          interactive.push_back(r);
        }
      }
    }
    SetCaptionRects(buttons, std::move(interactive));
    result->Success();
  } else if (method == "minimize") {
    PostMessage(hwnd, WM_SYSCOMMAND, SC_MINIMIZE, 0);
    result->Success();
  } else if (method == "toggleMaximize") {
    PostMessage(hwnd, WM_SYSCOMMAND, IsZoomed(hwnd) ? SC_RESTORE : SC_MAXIMIZE,
                0);
    result->Success();
  } else if (method == "takeClose") {
    dart_takes_close_ = true;
    result->Success();
  } else if (method == "close") {
    // WM_CLOSE, so the exit checks run as for Alt+F4.
    PostMessage(hwnd, WM_CLOSE, 0, 0);
    result->Success();
  } else if (method == "setCaptureExcluded") {
    // {excluded: bool}: keeps the window out of screenshots, recordings and
    // screen sharing while an encrypted box is unlocked (0009).
    bool excluded = false;
    if (const auto* args = std::get_if<EncodableMap>(call.arguments())) {
      auto it = args->find(EncodableValue("excluded"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) excluded = *b;
      }
    }
    BOOL ok = SetWindowDisplayAffinity(
        hwnd, excluded ? WDA_EXCLUDEFROMCAPTURE : WDA_NONE);
    if (!ok && excluded) {
      // Before Windows 10 2004: captured as black instead.
      ok = SetWindowDisplayAffinity(hwnd, WDA_MONITOR);
    }
    if (ok) {
      result->Success();
    } else {
      result->Error("affinity_failed", "SetWindowDisplayAffinity failed.");
    }
  } else if (method == "flash") {
    // {on: bool}: flashes the taskbar button while an AI question waits and
    // Noted is behind other windows (task 6). It never activates or focuses
    // the window. FLASHW_TIMERNOFG flashes until Noted comes to the front,
    // and does nothing while it already is.
    bool on = false;
    if (const auto* args = std::get_if<EncodableMap>(call.arguments())) {
      auto it = args->find(EncodableValue("on"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) on = *b;
      }
    }
    FLASHWINFO info = {};
    info.cbSize = sizeof(info);
    info.hwnd = hwnd;
    info.dwFlags = on ? (FLASHW_TRAY | FLASHW_TIMERNOFG) : FLASHW_STOP;
    info.uCount = 0;
    info.dwTimeout = 0;
    FlashWindowEx(&info);
    result->Success();
  } else if (method == "getState") {
    FrameState s = GetFrameState();
    EncodableMap map;
    map[EncodableValue("maximized")] = EncodableValue(s.maximized);
    map[EncodableValue("active")] = EncodableValue(s.active);
    map[EncodableValue("hovered")] = EncodableValue(ButtonName(s.hovered));
    map[EncodableValue("pressed")] = EncodableValue(ButtonName(s.pressed));
    map[EncodableValue("dpi")] = EncodableValue(static_cast<int32_t>(s.dpi));
    result->Success(EncodableValue(map));
  } else {
    result->NotImplemented();
  }
}

void FlutterWindow::HandleSecureClipboardCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  HWND hwnd = GetHandle();
  if (method == "copy") {
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    const std::string* text = nullptr;
    if (args != nullptr) {
      auto it = args->find(EncodableValue("text"));
      if (it != args->end()) text = std::get_if<std::string>(&it->second);
    }
    if (text == nullptr) {
      result->Error("bad_args", "Expected {text}.");
      return;
    }
    DWORD sequence = 0;
    if (WriteSecureClipboard(hwnd, *text, &sequence)) {
      result->Success(EncodableValue(static_cast<int64_t>(sequence)));
    } else {
      result->Error("clipboard_busy", "The clipboard could not be opened.");
    }
  } else if (method == "clearIfOurs") {
    // {digest: bytes (SHA-256 of the copied text), sequence: int}, the number
    // returned by "copy" (0: none). Answers a code, never text: 0 cleared, 1
    // not ours.
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    double sequence = 0;
    bool has_sequence = false;
    const std::vector<uint8_t>* digest = nullptr;
    if (args != nullptr) {
      auto it = args->find(EncodableValue("sequence"));
      // The codec sends a value as int32 when it fits, else int64.
      if (it != args->end()) has_sequence = ToDouble(it->second, &sequence);
      auto d = args->find(EncodableValue("digest"));
      if (d != args->end()) digest = std::get_if<std::vector<uint8_t>>(&d->second);
    }
    if (!has_sequence || digest == nullptr || digest->size() != 32) {
      result->Error("bad_args", "Expected {digest, sequence}.");
      return;
    }
    switch (ClearClipboardIfOurs(hwnd, static_cast<DWORD>(sequence), *digest)) {
      case ClearResult::kCleared:
        result->Success(EncodableValue(0));
        break;
      case ClearResult::kNotOurs:
        result->Success(EncodableValue(1));
        break;
      default:
        result->Error("clipboard_busy", "The clipboard could not be opened or read.");
    }
  } else if (call.method_name() == "changeCount") {
    // The sequence number, only while this process owns the clipboard: read
    // again after the owner, so both are of the same contents.
    const DWORD sequence = GetClipboardSequenceNumber();
    DWORD owner = 0;
    GetWindowThreadProcessId(GetClipboardOwner(), &owner);
    if (sequence != 0 && owner == GetCurrentProcessId() &&
        GetClipboardSequenceNumber() == sequence) {
      result->Success(EncodableValue(static_cast<int64_t>(sequence)));
    } else {
      result->Success();
    }
  } else {
    result->NotImplemented();
  }
}

void FlutterWindow::OnFrameStateChanged() {
  if (!window_channel_ || !custom_frame()) {
    return;
  }
  FrameState s = GetFrameState();
  EncodableMap map;
  map[EncodableValue("maximized")] = EncodableValue(s.maximized);
  map[EncodableValue("active")] = EncodableValue(s.active);
  map[EncodableValue("hovered")] = EncodableValue(ButtonName(s.hovered));
  map[EncodableValue("pressed")] = EncodableValue(ButtonName(s.pressed));
  map[EncodableValue("dpi")] = EncodableValue(static_cast<int32_t>(s.dpi));
  window_channel_->InvokeMethod(
      "state", std::make_unique<EncodableValue>(std::move(map)));
}

void FlutterWindow::OnNcPointerDown() {
  if (window_channel_) {
    window_channel_->InvokeMethod("ncPointerDown", nullptr);
  }
}

void FlutterWindow::OnDestroy() {
  if (view_hwnd_ != nullptr) {
    RemoveWindowSubclass(view_hwnd_, ViewSubclassProc, kViewSubclassId);
    view_hwnd_ = nullptr;
  }
  pdf_render_ = nullptr;
  secure_clipboard_channel_ = nullptr;
  window_channel_ = nullptr;
  open_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_CLOSE && dart_takes_close_ && window_channel_) {
    window_channel_->InvokeMethod("closeRequested", nullptr);
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_COPYDATA: {
      // A second launch handing over a file to open. Dart checks the path.
      const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (data != nullptr && data->dwData == kOpenFileCopyData &&
          data->lpData != nullptr && data->cbData >= sizeof(wchar_t) &&
          data->cbData <= 65536 && open_channel_) {
        const auto* w = static_cast<const wchar_t*>(data->lpData);
        std::wstring path(w, data->cbData / sizeof(wchar_t));
        while (!path.empty() && path.back() == L'\0') path.pop_back();
        std::string utf8 = Utf8FromUtf16(path.c_str());
        if (!utf8.empty()) {
          if (dart_ready_) {
            open_channel_->InvokeMethod(
                "open", std::make_unique<flutter::EncodableValue>(utf8));
          } else {
            pending_paths_.push_back(utf8);
          }
        }
        return TRUE;
      }
      break;
    }
    case PdfRender::kReplyMessage:
      if (pdf_render_) pdf_render_->DrainReplies();
      return 0;
    case WM_SYSCOMMAND:
      // F10, a lone Alt and Alt+letter with no native menu send SC_KEYMENU.
      // Without this, DefWindowProc enters system-menu mode (keys go to the
      // invisible window menu) or beeps. Flutter has already seen the key
      // events, so the in-window menu bar works as it should. Alt+Space
      // (lParam is the space character) still opens the window menu.
      if ((wparam & 0xFFF0) == SC_KEYMENU && lparam != ' ') {
        return 0;
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
