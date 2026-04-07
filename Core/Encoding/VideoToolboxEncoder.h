// Core/Encoding/VideoToolboxEncoder.h
// ─────────────────────────────────────────────────────────────────────────────
// H264 hardware encoder using VideoToolbox VTCompressionSession.
// Input:  CVPixelBuffer (BGRA or NV12)
// Output: encoded NAL unit bytes via callback
// ─────────────────────────────────────────────────────────────────────────────

#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <vector>


#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>
#include <VideoToolbox/VideoToolbox.h>


// Encoded callback — called from the VTCompressionSession output callback
// thread. data    : pointer to H264 NAL unit bytes (AVCC format with 4-byte
// length prefix) length  : number of bytes pts_ms  : presentation timestamp in
// milliseconds keyframe: true if this is an IDR frame
using EncodedCallback = std::function<void(const uint8_t *data, size_t length,
                                           uint64_t pts_ms, bool keyframe)>;

class VideoToolboxEncoder {
public:
  VideoToolboxEncoder();
  ~VideoToolboxEncoder();

  VideoToolboxEncoder(const VideoToolboxEncoder &) = delete;
  VideoToolboxEncoder &operator=(const VideoToolboxEncoder &) = delete;

  // Create compression session.
  // width/height: source pixel dimensions
  // fps         : target frames per second
  // bitrate_bps : target bitrate (e.g. 4 000 000 for 4 Mbps)
  bool init(uint32_t width, uint32_t height, uint32_t fps = 30,
            uint32_t bitrate_bps = 4'000'000);

  // Encode one frame. pixelBuffer must be BGRA or NV12.
  // pts_ms: presentation timestamp (ms from session start).
  bool encodeFrame(CVPixelBufferRef pixelBuffer, uint64_t pts_ms);

  // Request an immediate IDR (keyframe) on the next encode call.
  void forceKeyframe();

  void setEncodedCallback(EncodedCallback cb) { m_callback = std::move(cb); }

  void shutdown();

  bool isReady() const { return m_session != nullptr; }

private:
  // VTCompressionSession output callback (static trampoline)
  static void compressionOutputCallback(void *outputCallbackRefCon,
                                        void *sourceFrameRefCon,
                                        OSStatus status,
                                        VTEncodeInfoFlags infoFlags,
                                        CMSampleBufferRef sampleBuffer);

  VTCompressionSessionRef m_session{nullptr};
  EncodedCallback m_callback;
  std::atomic<bool> m_forceKey{false};
  uint32_t m_frameNum{0};
  uint32_t m_fps{30};
};
