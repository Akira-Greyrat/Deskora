#include "flutter_window.h"
#include "resource.h"

#include <shlobj.h>

#include <filesystem>
#include <memory>
#include <optional>
#include <string>
#include <vector>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr wchar_t kPreferences[] = L"Software\\Akira-Greyrat\\Deskora";
constexpr wchar_t kIconValue[] = L"AppIcon";

// Deskora stores assets together. Select every distinct role in one Explorer
// window, even when the path contains spaces, commas or non-ASCII characters.
bool RevealFiles(const flutter::EncodableList& files) {
  if (files.empty()) return false;
  struct FreeItem {
    using pointer = PIDLIST_ABSOLUTE;
    void operator()(pointer item) const { ILFree(item); }
  };
  using Item = std::unique_ptr<ITEMIDLIST, FreeItem>;
  std::filesystem::path parent;
  std::vector<Item> items;
  std::vector<PCUITEMID_CHILD> children;
  for (const auto& value : files) {
    const auto* text = std::get_if<std::string>(&value);
    if (!text) return false;
    const auto path = std::filesystem::u8path(*text);
    if (!path.is_absolute()) return false;
    if (parent.empty()) parent = path.parent_path();
    if (path.parent_path() != parent) return false;
    items.emplace_back(ILCreateFromPathW(path.c_str()));
    if (!items.back()) return false;
    children.push_back(ILFindLastID(items.back().get()));
  }
  Item folder(ILCreateFromPathW(parent.c_str()));
  return folder && SUCCEEDED(SHOpenFolderAndSelectItems(
      folder.get(), static_cast<UINT>(children.size()), children.data(), 0));
}

std::wstring PortableIconPath() {
  std::wstring path(32768, L'\0');
  const DWORD size = GetModuleFileNameW(
      nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!size || size >= path.size()) return {};
  path.resize(size);
  path.resize(path.find_last_of(L"\\/") + 1);
  const DWORD flags = GetFileAttributesW((path + L"portable.flag").c_str());
  if (flags == INVALID_FILE_ATTRIBUTES || (flags & FILE_ATTRIBUTE_DIRECTORY)) {
    return {};
  }
  return path + L"UserData\\icon.ini";
}

// Keep the selected mode for the lifetime of the process.
const std::wstring kPortableIconPath = PortableIconPath();

bool SaveIcon(DWORD value) {
  if (!kPortableIconPath.empty()) {
    return WritePrivateProfileStringW(L"Deskora", kIconValue,
                                      std::to_wstring(value).c_str(),
                                      kPortableIconPath.c_str()) != FALSE;
  }
  return RegSetKeyValueW(HKEY_CURRENT_USER, kPreferences, kIconValue,
                         REG_DWORD, &value, sizeof(value)) == ERROR_SUCCESS;
}
}  // namespace

bool FlutterWindow::SetAppIcon(int choice, bool persist) {
  int resource;
  switch (choice) {
    case 1: resource = IDI_APP_GRAPHITE; break;
    case 3: resource = IDI_APP_COBALT; break;
    case 7: resource = IDI_APP_ICON; break;
    default: return false;
  }
  const HWND hwnd = GetHandle();
  const UINT dpi = GetDpiForWindow(hwnd);
  const auto load = [resource, dpi](int metric) {
    const int size = GetSystemMetricsForDpi(metric, dpi);
    return static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr),
        MAKEINTRESOURCEW(resource), IMAGE_ICON, size, size, LR_DEFAULTCOLOR));
  };
  HICON small_handle = load(SM_CXSMICON);
  HICON large_handle = load(SM_CXICON);
  if (!small_handle || !large_handle ||
      (persist && !SaveIcon(static_cast<DWORD>(choice)))) {
    if (small_handle) DestroyIcon(small_handle);
    if (large_handle) DestroyIcon(large_handle);
    return false;
  }

  SendMessageW(hwnd, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(small_handle));
  SendMessageW(hwnd, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(large_handle));
  // The class icon is shared. Only release handles allocated by this window.
  if (small_icon_) DestroyIcon(small_icon_);
  if (large_icon_) DestroyIcon(large_icon_);
  small_icon_ = small_handle;
  large_icon_ = large_handle;
  app_icon_ = choice;
  return true;
}

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  DWORD saved = 7;
  DWORD bytes = sizeof(saved);
  if (!kPortableIconPath.empty()) {
    saved = GetPrivateProfileIntW(L"Deskora", kIconValue, 7,
                                  kPortableIconPath.c_str());
  } else if (RegGetValueW(HKEY_CURRENT_USER, kPreferences, kIconValue,
                          RRF_RT_REG_DWORD, nullptr, &saved, &bytes) != ERROR_SUCCESS) {
    saved = 7;
  }
  if (!SetAppIcon(static_cast<int>(saved), false)) {
    SetAppIcon(7, false);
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
  caption_ = std::make_unique<flutter::MethodChannel<>>(
      flutter_controller_->engine()->messenger(), "deskora/window",
      &flutter::StandardMethodCodec::GetInstance());
  caption_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto& method = call.method_name();
    const HWND hwnd = GetHandle();
    if (method == "getAppIcon") {
      result->Success(flutter::EncodableValue(app_icon_));
      return;
    } else if (method == "setAppIcon") {
      const auto* choice = std::get_if<int32_t>(call.arguments());
      if (!choice || !SetAppIcon(*choice, true)) {
        result->Error("icon_unavailable", "Cannot update the app icon");
        return;
      }
    } else if (method == "revealFiles") {
      const auto* files = std::get_if<flutter::EncodableList>(call.arguments());
      if (!files || !RevealFiles(*files)) {
        result->Error("reveal_failed", "Cannot locate the selected files");
        return;
      }
    } else if (method == "drag") {
      ReleaseCapture();
      PostMessage(hwnd, WM_NCLBUTTONDOWN, HTCAPTION, GetMessagePos());
    } else if (method == "toggle") {
      PostMessage(hwnd, WM_SYSCOMMAND, IsZoomed(hwnd) ? SC_RESTORE : SC_MAXIMIZE, 0);
    } else if (method == "minimize") {
      PostMessage(hwnd, WM_SYSCOMMAND, SC_MINIMIZE, 0);
    } else if (method == "close") {
      // Go through Flutter's normal exit request and unsaved draft checks.
      PostMessage(hwnd, WM_CLOSE, 0, 0);
    } else {
      result->NotImplemented();
      return;
    }
    result->Success();
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  caption_.reset();
  if (small_icon_) DestroyIcon(small_icon_);
  if (large_icon_) DestroyIcon(large_icon_);
  small_icon_ = large_icon_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
    case WM_DPICHANGED:
      if (large_icon_) SetAppIcon(app_icon_, false);
      break;
    case WM_SIZE:
      if (caption_ && wparam != SIZE_MINIMIZED &&
          maximized_ != (wparam == SIZE_MAXIMIZED)) {
        maximized_ = wparam == SIZE_MAXIMIZED;
        caption_->InvokeMethod("maximized",
          std::make_unique<flutter::EncodableValue>(maximized_));
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
