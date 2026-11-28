// The Windows PDF render backend: Windows.Data.Pdf (the OS renderer) behind
// the Pigeon channel defined in pigeons/pdf_api.dart.
//
// This header has no WinRT types: everything that touches C++/WinRT lives in
// win_pdf_backend.cpp (one file), behind the pimpl below.
#ifndef OFFICE_VIEWER_WIN_PDF_BACKEND_H_
#define OFFICE_VIEWER_WIN_PDF_BACKEND_H_

#include <functional>
#include <memory>

#include "pdf_api.g.h"

namespace office_viewer {

// Runs a function on the platform (UI) thread. Flutter's channel replies must
// be sent from there; the backend renders on its own worker threads.
using PlatformThreadPost = std::function<void(std::function<void()>)>;

class WinPdfBackend : public PdfHostApi {
 public:
  explicit WinPdfBackend(PlatformThreadPost post_to_platform_thread);
  ~WinPdfBackend() override;

  WinPdfBackend(const WinPdfBackend&) = delete;
  WinPdfBackend& operator=(const WinPdfBackend&) = delete;

  // PdfHostApi. Called on the platform thread; they only queue work.
  ErrorOr<PdfBackendInfo> Info() override;
  void OpenDocument(
      const PdfOpenRequest& request,
      std::function<void(ErrorOr<PdfOpenResult> reply)> result) override;
  void RenderTile(
      const PdfTileRequest& request,
      std::function<void(ErrorOr<PdfTileResult> reply)> result) override;
  void Cancel(
      int64_t request_id,
      std::function<void(std::optional<FlutterError> reply)> result) override;
  void CloseDocument(
      int64_t doc_id,
      std::function<void(std::optional<FlutterError> reply)> result) override;
  void TrimMemory(
      std::function<void(std::optional<FlutterError> reply)> result) override;

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace office_viewer

#endif  // OFFICE_VIEWER_WIN_PDF_BACKEND_H_
