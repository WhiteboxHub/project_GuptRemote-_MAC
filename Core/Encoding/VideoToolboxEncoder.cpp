// Core/Encoding/VideoToolboxEncoder.cpp
// ─────────────────────────────────────────────────────────────────────────────
// H264 hardware encoding via VTCompressionSession.
//
// Design:
//   • Session configured for real-time, hardware-accelerated H264.
//   • Output NAL units are in AVCC format (4-byte length prefix per unit).
//   • The encoded callback is invoked from VT's internal thread.
// ─────────────────────────────────────────────────────────────────────────────

#include "VideoToolboxEncoder.h"
#include <cstring>
#include <iostream>
#include <vector>


// ─── Ctor / Dtor ─────────────────────────────────────────────────────────────

VideoToolboxEncoder::VideoToolboxEncoder() = default;

VideoToolboxEncoder::~VideoToolboxEncoder() { shutdown(); }

// ─── init
// ─────────────────────────────────────────────────────────────────────

bool VideoToolboxEncoder::init(uint32_t width, uint32_t height, uint32_t fps,
                               uint32_t bitrate_bps) {
  m_fps = fps;

  // Pixel format: BGRA (matches ScreenCaptureKit output)
  OSType pixFmt = kCVPixelFormatType_32BGRA;

  OSStatus status = VTCompressionSessionCreate(
      /*allocator*/ kCFAllocatorDefault,
      /*width*/ static_cast<int32_t>(width),
      /*height*/ static_cast<int32_t>(height),
      /*codecType*/ kCMVideoCodecType_H264,
      /*encoderSpecification*/ nullptr,
      /*sourceImageAttr*/ nullptr,
      /*compressedDataAllocator*/ nullptr,
      /*outputCallback*/ &VideoToolboxEncoder::compressionOutputCallback,
      /*outputCallbackRefCon*/ this, &m_session);

  if (status != noErr || !m_session) {
    std::cerr << "[VideoToolboxEncoder] VTCompressionSessionCreate failed: "
              << status << "\n";
    return false;
  }

  // ── Session Properties ────────────────────────────────────────────────────

  // Real-time encoding (critical for streaming)
  VTSessionSetProperty(m_session, kVTCompressionPropertyKey_RealTime,
                       kCFBooleanTrue);

  // H264 Baseline profile for maximum compatibility
  VTSessionSetProperty(m_session, kVTCompressionPropertyKey_ProfileLevel,
                       kVTProfileLevel_H264_High_AutoLevel);

  // Hardware acceleration
  VTSessionSetProperty(m_session,
                       kVTCompressionPropertyKey_AllowFrameReordering,
                       kCFBooleanFalse);

  // Target bitrate
  CFNumberRef bitrateRef =
      CFNumberCreate(nullptr, kCFNumberIntType, &bitrate_bps);
  VTSessionSetProperty(m_session, kVTCompressionPropertyKey_AverageBitRate,
                       bitrateRef);
  CFRelease(bitrateRef);

  // Expected frame rate
  CFNumberRef fpsRef = CFNumberCreate(nullptr, kCFNumberIntType, &fps);
  VTSessionSetProperty(m_session, kVTCompressionPropertyKey_ExpectedFrameRate,
                       fpsRef);
  CFRelease(fpsRef);

  // Max key-frame interval (IDR every 2 seconds)
  int32_t keyInterval = static_cast<int32_t>(fps * 2);
  CFNumberRef keyRef =
      CFNumberCreate(nullptr, kCFNumberInt32Type, &keyInterval);
  VTSessionSetProperty(m_session, kVTCompressionPropertyKey_MaxKeyFrameInterval,
                       keyRef);
  CFRelease(keyRef);

  // Prepare encoder
  status = VTCompressionSessionPrepareToEncodeFrames(m_session);
  if (status != noErr) {
    std::cerr << "[VideoToolboxEncoder] PrepareToEncodeFrames failed: "
              << status << "\n";
    shutdown();
    return false;
  }

  std::cout << "[VideoToolboxEncoder] H264 session ready (" << width << "×"
            << height << " @ " << fps << " fps, " << bitrate_bps / 1000
            << " kbps)\n";
  return true;
}

// ─── encodeFrame ─────────────────────────────────────────────────────────────

bool VideoToolboxEncoder::encodeFrame(CVPixelBufferRef pixelBuffer,
                                      uint64_t pts_ms) {
  if (!m_session || !pixelBuffer)
    return false;

  // Build CMTime for PTS and duration
  CMTime pts = CMTimeMake(static_cast<int64_t>(pts_ms), 1000);
  CMTime duration = CMTimeMake(1, static_cast<int32_t>(m_fps));

  // Optionally force IDR
  CFDictionaryRef frameProps = nullptr;
  if (m_forceKey.exchange(false)) {
    const void *keys[] = {kVTEncodeFrameOptionKey_ForceKeyFrame};
    const void *values[] = {kCFBooleanTrue};
    frameProps = CFDictionaryCreate(nullptr, keys, values, 1,
                                    &kCFTypeDictionaryKeyCallBacks,
                                    &kCFTypeDictionaryValueCallBacks);
  }

  // Source frame ref — carry frame number through callback
  uintptr_t frameNum = m_frameNum++;

  OSStatus status = VTCompressionSessionEncodeFrame(
      m_session, pixelBuffer, pts, duration, frameProps,
      reinterpret_cast<void *>(frameNum), nullptr);

  if (frameProps)
    CFRelease(frameProps);

  if (status != noErr) {
    std::cerr << "[VideoToolboxEncoder] EncodeFrame failed: " << status << "\n";
    return false;
  }
  return true;
}

// ─── forceKeyframe
// ────────────────────────────────────────────────────────────

void VideoToolboxEncoder::forceKeyframe() { m_forceKey = true; }

// ─── shutdown
// ─────────────────────────────────────────────────────────────────

void VideoToolboxEncoder::shutdown() {
  if (m_session) {
    VTCompressionSessionCompleteFrames(m_session, kCMTimeInvalid);
    VTCompressionSessionInvalidate(m_session);
    CFRelease(m_session);
    m_session = nullptr;
  }
}

// ─── compressionOutputCallback
// ────────────────────────────────────────────────

void VideoToolboxEncoder::compressionOutputCallback(
    void *outputCallbackRefCon, void * /*sourceFrameRefCon*/, OSStatus status,
    VTEncodeInfoFlags /*infoFlags*/, CMSampleBufferRef sampleBuffer) {
  if (status != noErr || !sampleBuffer)
    return;

  auto *enc = static_cast<VideoToolboxEncoder *>(outputCallbackRefCon);
  if (!enc->m_callback)
    return;

  // Check for keyframe
  bool isKeyframe = false;
  CFArrayRef attachments =
      CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, false);
  if (attachments && CFArrayGetCount(attachments) > 0) {
    CFDictionaryRef dict =
        static_cast<CFDictionaryRef>(CFArrayGetValueAtIndex(attachments, 0));
    CFBooleanRef notSync = static_cast<CFBooleanRef>(
        CFDictionaryGetValue(dict, kCMSampleAttachmentKey_NotSync));
    isKeyframe = (notSync == nullptr || !CFBooleanGetValue(notSync));
  }

  // PTS in milliseconds
  CMTime pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer);
  uint64_t pts_ms = static_cast<uint64_t>(CMTimeGetSeconds(pts) * 1000.0);

  // ── Extract NAL units (AVCC format) ───────────────────────────────────────
  // If IDR: prepend SPS+PPS from format description first.

  CMFormatDescriptionRef fmt = CMSampleBufferGetFormatDescription(sampleBuffer);

  std::vector<uint8_t> outputData;

  if (isKeyframe && fmt) {
    // Append SPS
    size_t spsSize = 0;
    const uint8_t *spsData = nullptr;
    size_t ppsSize = 0;
    const uint8_t *ppsData = nullptr;
    size_t paramCount = 0;

    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        fmt, 0, &spsData, &spsSize, &paramCount, nullptr);
    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        fmt, 1, &ppsData, &ppsSize, nullptr, nullptr);

    // Annex-B start codes (0x00 0x00 0x00 0x01)
    uint8_t startCode[4] = {0x00, 0x00, 0x00, 0x01};

    if (spsData && spsSize > 0) {
      outputData.insert(outputData.end(), startCode, startCode + 4);
      outputData.insert(outputData.end(), spsData, spsData + spsSize);
    }
    if (ppsData && ppsSize > 0) {
      outputData.insert(outputData.end(), startCode, startCode + 4);
      outputData.insert(outputData.end(), ppsData, ppsData + ppsSize);
    }
  }

  // Iterate block buffer (convert AVCC 4-byte length to Annex-B start codes)
  CMBlockBufferRef blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer);
  if (!blockBuffer)
    return;

  size_t totalLen = 0;
  char *dataPtr = nullptr;
  CMBlockBufferGetDataPointer(blockBuffer, 0, nullptr, &totalLen, &dataPtr);

  uint8_t *startCode4 = new uint8_t[4]{0x00, 0x00, 0x00, 0x01};
  size_t offset = 0;
  while (offset < totalLen) {
    if (offset + 4 > totalLen)
      break;

    // First 4 bytes: NAL unit length (big-endian)
    uint32_t nalLen = 0;
    std::memcpy(&nalLen, dataPtr + offset, 4);
    nalLen = ntohl(nalLen);
    offset += 4;

    if (offset + nalLen > totalLen)
      break;

    // Replace length prefix with Annex-B start code
    outputData.insert(outputData.end(), startCode4, startCode4 + 4);
    outputData.insert(outputData.end(),
                      reinterpret_cast<uint8_t *>(dataPtr) + offset,
                      reinterpret_cast<uint8_t *>(dataPtr) + offset + nalLen);
    offset += nalLen;
  }
  delete[] startCode4;

  if (!outputData.empty()) {
    enc->m_callback(outputData.data(), outputData.size(), pts_ms, isKeyframe);
  }
}
