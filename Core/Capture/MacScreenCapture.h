// Core/Capture/MacScreenCapture.h
// ─────────────────────────────────────────────────────────────────────────────
// Screen capture using ScreenCaptureKit (macOS 12+).
// Outputs CVPixelBuffer frames to a thread-safe callback.
// ─────────────────────────────────────────────────────────────────────────────

#pragma once

#ifdef __OBJC__
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

#endif

#include <atomic>
#include <cstdint>
#include <functional>


// Called on the capture thread with each new BGRA pixel buffer.
// The callback MUST retain the pixelBuffer if it needs to live beyond the call.
using FrameCallback =
    std::function<void(CVPixelBufferRef pixelBuffer, uint64_t timestampNs)>;

// ─── C++ wrapper ─────────────────────────────────────────────────────────────

class MacScreenCapture {
public:
  MacScreenCapture();
  ~MacScreenCapture();

  MacScreenCapture(const MacScreenCapture &) = delete;
  MacScreenCapture &operator=(const MacScreenCapture &) = delete;

  // Check / request Screen Recording permission.
  // Returns true if already granted; false if the user must grant it
  // (the system will have opened System Settings automatically).
  static bool checkPermission();

  // Begin capture. frameCallback is invoked on each captured frame.
  // Returns false if capture could not be started.
  bool start(FrameCallback frameCallback, uint32_t targetFPS = 30);

  // Stop the stream immediately.
  void stop();

  bool isRunning() const { return m_running.load(); }

  uint32_t displayWidth() const { return m_width; }
  uint32_t displayHeight() const { return m_height; }

private:
  void *m_streamDelegate{nullptr}; // opaque Obj-C SCStreamDelegate
  std::atomic<bool> m_running{false};
  uint32_t m_width{0};
  uint32_t m_height{0};
};
