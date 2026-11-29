// Windows PDF render backend on Windows.Data.Pdf (C++/WinRT). All WinRT use
// in the plugin is in this file.
//
//  * Documents open from an in-memory stream (or a file) with
//    PdfDocument::LoadFromStreamAsync(stream, password).
//  * A tile is rendered with PdfPage::RenderToStreamAsync into a BMP stream
//    (PdfPageRenderOptions: SourceRect, DestinationWidth/Height), then decoded
//    through Windows.Graphics.Imaging (WIC) to premultiplied BGRA.
//  * Rendering runs on worker threads (multi-threaded apartment); replies are
//    posted back to the platform thread. Queued tiles can be cancelled; a
//    running one finishes but its reply is the `cancelled` error, like the
//    Apple backend.
//
// NOTE: written without a Windows toolchain at hand; it is built by CI
// (.github/workflows/ci.yml, job "windows") and exercised by the example_app
// smoke test on a Windows machine.

#include "win_pdf_backend.h"

// clang-format off
#include <windows.h>
#include <unknwn.h>
#include <winrt/base.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Data.Pdf.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.UI.h>
// clang-format on

#include <algorithm>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <system_error>
#include <thread>
#include <vector>

namespace office_viewer {

namespace wf = winrt::Windows::Foundation;
namespace wp = winrt::Windows::Data::Pdf;
namespace wi = winrt::Windows::Graphics::Imaging;
namespace ws = winrt::Windows::Storage;
namespace wss = winrt::Windows::Storage::Streams;

namespace {

constexpr int64_t kMaxConcurrentRenders = 2;
constexpr int kWorkerThreads = 3;  // two renders plus one for opens
constexpr int64_t kMaxTileSide = 4096;
// Windows.Data.Pdf sizes pages in DIPs (1/96 inch); the Dart side uses points.
constexpr double kDipsPerPoint = 96.0 / 72.0;

constexpr HRESULT kWrongPassword = HRESULT_FROM_WIN32(ERROR_WRONG_PASSWORD);

std::wstring Widen(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  const int n = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                    static_cast<int>(utf8.size()), nullptr, 0);
  std::wstring out(static_cast<size_t>(n), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), n);
  return out;
}

FlutterError Error(const char* code, const std::string& message) {
  return FlutterError(code, message);
}

struct DocState {
  wp::PdfDocument document{nullptr};
  // Page sizes in points after rotation, and each page's own rotation.
  std::vector<double> widths;
  std::vector<double> heights;
  std::vector<int64_t> rotations;
  std::atomic<bool> closed{false};
};

struct Job {
  int64_t request_id = 0;
  int64_t doc_id = 0;
  PdfTileRequest request{0, 0, 0, 0, 0, 0, 1, 0};
  std::function<void(ErrorOr<PdfTileResult>)> reply;
  std::atomic<bool> replied{false};
};

// A unit of work for the worker threads. `job` is set for tile renders so a
// queued one can be found and cancelled.
struct Task {
  std::shared_ptr<Job> job;
  std::function<void()> run;
};

int64_t RotationDegrees(wp::PdfPageRotation r) {
  switch (r) {
    case wp::PdfPageRotation::Rotate90:
      return 90;
    case wp::PdfPageRotation::Rotate180:
      return 180;
    case wp::PdfPageRotation::Rotate270:
      return 270;
    default:
      return 0;
  }
}

// Maps a WinRT failure while opening to the Pigeon error codes.
FlutterError OpenError(const winrt::hresult_error& e, bool had_password) {
  const HRESULT code = e.code();
  if (code == kWrongPassword || code == E_ACCESSDENIED) {
    return had_password
               ? Error("incorrect_password", "The password is incorrect.")
               : Error("password_required", "The PDF is password protected.");
  }
  if (code == E_OUTOFMEMORY) {
    return Error("out_of_memory", "Out of memory opening the PDF.");
  }
  if (code == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND) ||
      code == HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND)) {
    return Error("not_found", winrt::to_string(e.message()));
  }
  return Error("corrupt", "Not a valid PDF: " + winrt::to_string(e.message()));
}

}  // namespace

class WinPdfBackend::Impl {
 public:
  explicit Impl(PlatformThreadPost post) : post_(std::move(post)) {
    for (int i = 0; i < kWorkerThreads; ++i) {
      workers_.emplace_back([this] { WorkerLoop(); });
    }
  }

  ~Impl() {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      stopping_ = true;
    }
    wake_.notify_all();
    for (auto& t : workers_) {
      if (t.joinable()) t.join();
    }
  }

  PdfBackendInfo Info() const {
    // BGRA (pixel format 1), premultiplied.
    return PdfBackendInfo(/*supports_native_password=*/true,
                          kMaxConcurrentRenders, /*pixel_format=*/1,
                          "windows-pdf");
  }

  void OpenDocument(const PdfOpenRequest& request,
                    std::function<void(ErrorOr<PdfOpenResult>)> result) {
    // Copy what the worker needs: the request is only valid during this call.
    auto path = request.path() ? std::optional<std::string>(*request.path())
                               : std::nullopt;
    auto bytes = request.bytes()
                     ? std::make_shared<std::vector<uint8_t>>(*request.bytes())
                     : nullptr;
    auto password = request.password()
                        ? std::optional<std::string>(*request.password())
                        : std::nullopt;
    auto max_bytes = request.max_bytes() ? std::optional<int64_t>(*request.max_bytes())
                                         : std::nullopt;
    Enqueue({nullptr, [this, path, bytes, password, max_bytes,
                       result = std::move(result)]() mutable {
      Reply<ErrorOr<PdfOpenResult>>(
          std::move(result), OpenBlocking(path, bytes, password, max_bytes));
    }});
  }

  void RenderTile(const PdfTileRequest& request,
                  std::function<void(ErrorOr<PdfTileResult>)> result) {
    std::shared_ptr<DocState> doc = FindDoc(request.doc_id());
    if (!doc) {
      result(Error("closed", "Unknown or closed document."));
      return;
    }
    if (request.page() < 0 ||
        static_cast<size_t>(request.page()) >= doc->widths.size()) {
      result(Error("bad_argument",
                   "Page " + std::to_string(request.page()) + " out of range."));
      return;
    }
    auto job = std::make_shared<Job>();
    job->request_id = request.request_id();
    job->doc_id = request.doc_id();
    job->request = request;
    job->reply = std::move(result);
    {
      std::lock_guard<std::mutex> lock(mutex_);
      jobs_[job->request_id] = job;
    }
    Enqueue({job, [this, job, doc] { RunRender(job, doc); }});
  }

  void Cancel(int64_t request_id) {
    std::shared_ptr<Job> queued;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      auto it = jobs_.find(request_id);
      if (it == jobs_.end()) return;
      cancel_requested_.insert(request_id);
      // Still waiting for a worker: drop it from the queue now.
      auto q = std::find_if(queue_.begin(), queue_.end(), [&](const Task& t) {
        return t.job && t.job->request_id == request_id;
      });
      if (q != queue_.end()) {
        queued = q->job;
        queue_.erase(q);
        jobs_.erase(it);
        cancel_requested_.erase(request_id);
      }
    }
    if (queued) {
      FinishJob(queued, Error("cancelled", "The tile request was cancelled."));
    }
  }

  void CloseDocument(int64_t doc_id) {
    std::shared_ptr<DocState> doc;
    std::vector<std::shared_ptr<Job>> dropped;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      auto it = docs_.find(doc_id);
      if (it == docs_.end()) return;
      doc = it->second;
      docs_.erase(it);
      // Queued tiles of this document fail with `closed`; running ones keep
      // their own reference to the document and answer `closed` when done.
      for (auto q = queue_.begin(); q != queue_.end();) {
        if (q->job && q->job->doc_id == doc_id) {
          dropped.push_back(q->job);
          jobs_.erase(q->job->request_id);
          q = queue_.erase(q);
        } else {
          ++q;
        }
      }
    }
    doc->closed = true;
    for (auto& job : dropped) {
      FinishJob(job, Error("closed", "The document was closed."));
    }
  }

  // Posts [fn] to the platform thread.
  void PostToPlatform(std::function<void()> fn) { post_(std::move(fn)); }

  // Sends [value] to [reply] on the platform thread.
  template <typename R>
  void Reply(std::function<void(R)> reply, R value) {
    auto boxed = std::make_shared<R>(std::move(value));
    post_([reply = std::move(reply), boxed]() { reply(std::move(*boxed)); });
  }

 private:
  void Enqueue(Task task) {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      queue_.push_back(std::move(task));
    }
    wake_.notify_one();
  }

  std::shared_ptr<DocState> FindDoc(int64_t id) {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = docs_.find(id);
    return it == docs_.end() ? nullptr : it->second;
  }

  void WorkerLoop() {
    // WinRT async objects are awaited with .get(), which is only allowed
    // off a single-threaded apartment.
    winrt::init_apartment(winrt::apartment_type::multi_threaded);
    for (;;) {
      Task task;
      {
        std::unique_lock<std::mutex> lock(mutex_);
        wake_.wait(lock, [this] { return stopping_ || !queue_.empty(); });
        if (stopping_) break;
        task = std::move(queue_.front());
        queue_.pop_front();
      }
      try {
        task.run();
      } catch (...) {
        // run() answers its own errors; nothing may escape the thread.
      }
    }
    winrt::uninit_apartment();
  }

  // ---- open ---------------------------------------------------------------

  ErrorOr<PdfOpenResult> OpenBlocking(
      const std::optional<std::string>& path,
      const std::shared_ptr<std::vector<uint8_t>>& bytes,
      const std::optional<std::string>& password,
      const std::optional<int64_t>& max_bytes) {
    const bool had_password = password.has_value() && !password->empty();
    try {
      wss::IRandomAccessStream stream{nullptr};
      if (path) {
        std::error_code ec;
        const std::filesystem::path fs_path(Widen(*path));
        const auto size = std::filesystem::file_size(fs_path, ec);
        if (ec) return Error("not_found", "File not found: " + *path);
        if (max_bytes && static_cast<int64_t>(size) > *max_bytes) {
          return Error("limit", "Document exceeds maxBytes (" +
                                    std::to_string(size) + " > " +
                                    std::to_string(*max_bytes) + ").");
        }
        auto file =
            ws::StorageFile::GetFileFromPathAsync(winrt::hstring(fs_path.wstring()))
                .get();
        stream = file.OpenReadAsync().get();
      } else if (bytes) {
        wss::InMemoryRandomAccessStream memory;
        wss::DataWriter writer(memory);
        writer.WriteBytes(winrt::array_view<const uint8_t>(
            bytes->data(), bytes->data() + bytes->size()));
        writer.StoreAsync().get();
        writer.DetachStream();
        memory.Seek(0);
        stream = memory;
      } else {
        return Error("bad_argument", "Neither path nor bytes given.");
      }

      wp::PdfDocument document{nullptr};
      if (had_password) {
        document = wp::PdfDocument::LoadFromStreamAsync(
                       stream, winrt::hstring(Widen(*password)))
                       .get();
      } else {
        document = wp::PdfDocument::LoadFromStreamAsync(stream).get();
      }

      const uint32_t count = document.PageCount();
      if (count == 0) return Error("corrupt", "The PDF has no pages.");
      auto state = std::make_shared<DocState>();
      state->document = document;
      state->widths.reserve(count);
      state->heights.reserve(count);
      state->rotations.reserve(count);
      for (uint32_t i = 0; i < count; ++i) {
        wp::PdfPage page = document.GetPage(i);
        const wf::Size size = page.Size();  // DIPs, after the page rotation
        state->widths.push_back(size.Width / kDipsPerPoint);
        state->heights.push_back(size.Height / kDipsPerPoint);
        state->rotations.push_back(RotationDegrees(page.Rotation()));
      }

      int64_t id;
      {
        std::lock_guard<std::mutex> lock(mutex_);
        id = next_doc_id_++;
        docs_[id] = state;
      }
      flutter::EncodableList widths, heights, rotations;
      for (size_t i = 0; i < state->widths.size(); ++i) {
        widths.emplace_back(state->widths[i]);
        heights.emplace_back(state->heights[i]);
        rotations.emplace_back(state->rotations[i]);
      }
      return PdfOpenResult(id, widths, heights, rotations);
    } catch (const winrt::hresult_error& e) {
      return OpenError(e, had_password);
    } catch (const std::bad_alloc&) {
      return Error("out_of_memory", "Out of memory opening the PDF.");
    } catch (const std::exception& e) {
      return Error("unknown", e.what());
    }
  }

  // ---- tiles --------------------------------------------------------------

  void RunRender(const std::shared_ptr<Job>& job,
                 const std::shared_ptr<DocState>& doc) {
    bool cancelled_early = false;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (cancel_requested_.erase(job->request_id) != 0) {
        // Cancelled between dequeue and start.
        jobs_.erase(job->request_id);
        cancelled_early = true;
      }
    }
    if (cancelled_early) {
      FinishJob(job, Error("cancelled", "The tile request was cancelled."));
      return;
    }
    ErrorOr<PdfTileResult> outcome = Draw(*doc, job->request);
    bool cancelled;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      cancelled = cancel_requested_.erase(job->request_id) != 0;
      jobs_.erase(job->request_id);
    }
    if (!outcome.has_error() && (cancelled || doc->closed)) {
      // A finished tile nobody wants: answer like the other backends do.
      FinishJob(job, doc->closed
                         ? Error("closed", "The document was closed.")
                         : Error("cancelled", "The tile request was cancelled."));
      return;
    }
    FinishJob(job, std::move(outcome));
  }

  ErrorOr<PdfTileResult> Draw(const DocState& doc, const PdfTileRequest& req) {
    const double scale = req.scale();
    if (!std::isfinite(scale) || scale <= 0) {
      return Error("bad_argument", "Bad scale.");
    }
    const auto width = static_cast<uint32_t>(std::min<int64_t>(
        std::max<int64_t>(static_cast<int64_t>(std::ceil(req.width() * scale)), 1),
        kMaxTileSide));
    const auto height = static_cast<uint32_t>(std::min<int64_t>(
        std::max<int64_t>(static_cast<int64_t>(std::ceil(req.height() * scale)), 1),
        kMaxTileSide));
    try {
      wp::PdfPage page = doc.document.GetPage(static_cast<uint32_t>(req.page()));

      wp::PdfPageRenderOptions options;
      // Part points -> page DIPs (top-left origin, after rotation).
      options.SourceRect(wf::Rect{static_cast<float>(req.left() * kDipsPerPoint),
                                  static_cast<float>(req.top() * kDipsPerPoint),
                                  static_cast<float>(req.width() * kDipsPerPoint),
                                  static_cast<float>(req.height() * kDipsPerPoint)});
      options.DestinationWidth(width);
      options.DestinationHeight(height);
      options.BitmapEncoderId(wi::BitmapEncoder::BmpEncoderId());
      options.IsIgnoringHighContrast(true);
      // Opaque white paper, like the other backends.
      options.BackgroundColor(winrt::Windows::UI::Color{255, 255, 255, 255});

      wss::InMemoryRandomAccessStream stream;
      page.RenderToStreamAsync(stream, options).get();
      stream.Seek(0);

      wi::BitmapDecoder decoder = wi::BitmapDecoder::CreateAsync(stream).get();
      wi::PixelDataProvider provider =
          decoder
              .GetPixelDataAsync(wi::BitmapPixelFormat::Bgra8,
                                 wi::BitmapAlphaMode::Premultiplied,
                                 wi::BitmapTransform(),
                                 wi::ExifOrientationMode::IgnoreExifOrientation,
                                 wi::ColorManagementMode::DoNotColorManage)
              .get();
      winrt::com_array<uint8_t> pixels = provider.DetachPixelData();
      const int64_t w = decoder.PixelWidth();
      const int64_t h = decoder.PixelHeight();
      return PdfTileResult(std::vector<uint8_t>(pixels.begin(), pixels.end()), w,
                           h, w * 4);
    } catch (const winrt::hresult_error& e) {
      if (e.code() == E_OUTOFMEMORY) {
        return Error("out_of_memory", "Out of memory rendering a tile.");
      }
      return Error("unknown", "Tile render failed: " + winrt::to_string(e.message()));
    } catch (const std::bad_alloc&) {
      return Error("out_of_memory", "Out of memory rendering a tile.");
    } catch (const std::exception& e) {
      return Error("unknown", e.what());
    }
  }

  // Replies once.
  void FinishJob(const std::shared_ptr<Job>& job, ErrorOr<PdfTileResult> value) {
    if (job->replied.exchange(true)) return;
    Reply<ErrorOr<PdfTileResult>>(std::move(job->reply), std::move(value));
  }

  PlatformThreadPost post_;
  std::mutex mutex_;
  std::condition_variable wake_;
  bool stopping_ = false;
  std::deque<Task> queue_;
  std::map<int64_t, std::shared_ptr<DocState>> docs_;
  std::map<int64_t, std::shared_ptr<Job>> jobs_;
  std::set<int64_t> cancel_requested_;
  int64_t next_doc_id_ = 1;
  std::vector<std::thread> workers_;
};

// ---- WinPdfBackend: the Pigeon interface ---------------------------------

WinPdfBackend::WinPdfBackend(PlatformThreadPost post_to_platform_thread)
    : impl_(std::make_unique<Impl>(std::move(post_to_platform_thread))) {}

WinPdfBackend::~WinPdfBackend() = default;

ErrorOr<PdfBackendInfo> WinPdfBackend::Info() { return impl_->Info(); }

void WinPdfBackend::OpenDocument(
    const PdfOpenRequest& request,
    std::function<void(ErrorOr<PdfOpenResult> reply)> result) {
  impl_->OpenDocument(request, std::move(result));
}

void WinPdfBackend::RenderTile(
    const PdfTileRequest& request,
    std::function<void(ErrorOr<PdfTileResult> reply)> result) {
  impl_->RenderTile(request, std::move(result));
}

void WinPdfBackend::Cancel(
    int64_t request_id,
    std::function<void(std::optional<FlutterError> reply)> result) {
  impl_->Cancel(request_id);
  result(std::nullopt);
}

void WinPdfBackend::CloseDocument(
    int64_t doc_id,
    std::function<void(std::optional<FlutterError> reply)> result) {
  impl_->CloseDocument(doc_id);
  result(std::nullopt);
}

void WinPdfBackend::TrimMemory(
    std::function<void(std::optional<FlutterError> reply)> result) {
  // Nothing is pooled: every tile is a fresh buffer handed to Flutter.
  result(std::nullopt);
}

}  // namespace office_viewer
