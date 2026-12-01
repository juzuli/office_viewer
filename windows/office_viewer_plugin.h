#ifndef FLUTTER_PLUGIN_OFFICE_VIEWER_PLUGIN_H_
#define FLUTTER_PLUGIN_OFFICE_VIEWER_PLUGIN_H_

#include <flutter/plugin_registrar_windows.h>

#include <functional>
#include <memory>
#include <mutex>
#include <queue>

#include "win_pdf_backend.h"

namespace office_viewer {

// Runs functions on the thread that created it (the platform thread) by
// posting a message to a hidden message-only window.
class PlatformThreadDispatcher {
 public:
  PlatformThreadDispatcher();
  ~PlatformThreadDispatcher();

  PlatformThreadDispatcher(const PlatformThreadDispatcher&) = delete;
  PlatformThreadDispatcher& operator=(const PlatformThreadDispatcher&) = delete;

  // Safe to call from any thread.
  void Post(std::function<void()> fn);

 private:
  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam);
  void Drain();

  HWND hwnd_ = nullptr;
  std::mutex mutex_;
  std::queue<std::function<void()>> pending_;
};

// Registers the Windows.Data.Pdf render backend on the Pigeon channel
// (pigeons/pdf_api.dart).
class OfficeViewerPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  explicit OfficeViewerPlugin(flutter::PluginRegistrarWindows* registrar);
  ~OfficeViewerPlugin() override;

  // Disallow copy and assign.
  OfficeViewerPlugin(const OfficeViewerPlugin&) = delete;
  OfficeViewerPlugin& operator=(const OfficeViewerPlugin&) = delete;

 private:
  flutter::PluginRegistrarWindows* registrar_;
  // Declared before the backend: the backend's threads post through it, so it
  // must be destroyed last.
  std::unique_ptr<PlatformThreadDispatcher> dispatcher_;
  std::unique_ptr<WinPdfBackend> backend_;
};

}  // namespace office_viewer

#endif  // FLUTTER_PLUGIN_OFFICE_VIEWER_PLUGIN_H_
