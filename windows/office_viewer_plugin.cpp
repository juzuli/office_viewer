#include "office_viewer_plugin.h"

#include <windows.h>

#include <utility>

namespace office_viewer {

namespace {

constexpr wchar_t kWindowClass[] = L"OfficeViewerPlatformThreadDispatcher";
constexpr UINT kDispatchMessage = WM_APP + 0x4F56;

}  // namespace

PlatformThreadDispatcher::PlatformThreadDispatcher() {
  WNDCLASSW wc = {};
  wc.lpfnWndProc = &PlatformThreadDispatcher::WndProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.lpszClassName = kWindowClass;
  // Registering twice (a second engine) fails harmlessly with
  // ERROR_CLASS_ALREADY_EXISTS.
  RegisterClassW(&wc);
  hwnd_ = CreateWindowExW(0, kWindowClass, L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
                          nullptr, wc.hInstance, this);
  if (hwnd_) {
    SetWindowLongPtrW(hwnd_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
  }
}

PlatformThreadDispatcher::~PlatformThreadDispatcher() {
  if (hwnd_) {
    SetWindowLongPtrW(hwnd_, GWLP_USERDATA, 0);
    DestroyWindow(hwnd_);
  }
}

void PlatformThreadDispatcher::Post(std::function<void()> fn) {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    pending_.push(std::move(fn));
  }
  if (hwnd_) PostMessageW(hwnd_, kDispatchMessage, 0, 0);
}

void PlatformThreadDispatcher::Drain() {
  for (;;) {
    std::function<void()> fn;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (pending_.empty()) return;
      fn = std::move(pending_.front());
      pending_.pop();
    }
    fn();
  }
}

LRESULT CALLBACK PlatformThreadDispatcher::WndProc(HWND hwnd, UINT message,
                                                   WPARAM wparam,
                                                   LPARAM lparam) {
  if (message == kDispatchMessage) {
    auto* self = reinterpret_cast<PlatformThreadDispatcher*>(
        GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self) self->Drain();
    return 0;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

// static
void OfficeViewerPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto plugin = std::make_unique<OfficeViewerPlugin>(registrar);
  registrar->AddPlugin(std::move(plugin));
}

OfficeViewerPlugin::OfficeViewerPlugin(
    flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar),
      dispatcher_(std::make_unique<PlatformThreadDispatcher>()) {
  PlatformThreadDispatcher* dispatcher = dispatcher_.get();
  backend_ = std::make_unique<WinPdfBackend>(
      [dispatcher](std::function<void()> fn) {
        dispatcher->Post(std::move(fn));
      });
  PdfHostApi::SetUp(registrar_->messenger(), backend_.get());
}

OfficeViewerPlugin::~OfficeViewerPlugin() {
  PdfHostApi::SetUp(registrar_->messenger(), nullptr);
  // Joins the render threads, then the dispatcher goes.
  backend_.reset();
}

}  // namespace office_viewer
