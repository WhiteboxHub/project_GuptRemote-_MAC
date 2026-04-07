// Core/Capture/MacScreenCapture.mm
// ─────────────────────────────────────────────────────────────────────────────
// ScreenCaptureKit-based screen capture implementation (macOS 12+).
//
// Architecture:
//   • SCDisplay is captured via SCStream with a delegate that receives
//     CMSampleBuffer each frame on a background queue.
//   • The CVPixelBuffer is extracted and forwarded to the FrameCallback.
//   • Retina displays naturally provide the full resolution pixel buffer.
// ─────────────────────────────────────────────────────────────────────────────

#include "MacScreenCapture.h"
#import <CoreGraphics/CoreGraphics.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <iostream>


// ─── Obj-C Stream Delegate ───────────────────────────────────────────────────

@interface SCStreamDelegateImpl : NSObject <SCStreamOutput, SCStreamDelegate>
@property(nonatomic) FrameCallback frameCallback;
@property(nonatomic) std::atomic<bool> *runningFlag;
@end

@implementation SCStreamDelegateImpl

- (void)stream:(SCStream *)stream
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
                   ofType:(SCStreamOutputType)type {
  if (type != SCStreamOutputTypeScreen)
    return;
  if (!self.frameCallback)
    return;

  // Extract presentation timestamp
  CMTime pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer);
  uint64_t pts_ns = static_cast<uint64_t>(CMTimeGetSeconds(pts) * 1e9);

  // Extract pixel buffer (BGRA 32bpp)
  CVPixelBufferRef pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
  if (!pixelBuffer)
    return;

  // Retain so caller's callback can hold it (they must release)
  CVPixelBufferRetain(pixelBuffer);
  self.frameCallback(pixelBuffer, pts_ns);
  CVPixelBufferRelease(pixelBuffer);
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
  if (error) {
    NSLog(@"[MacScreenCapture] Stream stopped with error: %@", error);
  }
  if (self.runningFlag) {
    self.runningFlag->store(false);
  }
}
@end

// ─── C++ Implementation
// ───────────────────────────────────────────────────────

MacScreenCapture::MacScreenCapture() = default;

MacScreenCapture::~MacScreenCapture() { stop(); }

// ── Permission
// ────────────────────────────────────────────────────────────────

bool MacScreenCapture::checkPermission() {
  // CGPreflightScreenCaptureAccess() returns YES if already granted.
  if (CGPreflightScreenCaptureAccess()) {
    return true;
  }
  // Prompt the user — this will open System Settings if not granted.
  CGRequestScreenCaptureAccess();
  return false;
}

// ── start
// ─────────────────────────────────────────────────────────────────────

bool MacScreenCapture::start(FrameCallback frameCallback, uint32_t targetFPS) {
  if (m_running) {
    std::cerr << "[MacScreenCapture] Already running.\n";
    return false;
  }

  if (!checkPermission()) {
    std::cerr << "[MacScreenCapture] Screen Recording permission denied.\n";
    return false;
  }

  __block bool success = false;
  __block MacScreenCapture *self_ptr = this;

  dispatch_semaphore_t sem = dispatch_semaphore_create(0);

  // Enumerate available content (async API — use semaphore to synchronise)
  [SCShareableContent getShareableContentWithCompletionHandler:^(
                          SCShareableContent *content, NSError *error) {
    if (error || !content || content.displays.count == 0) {
      NSLog(@"[MacScreenCapture] Failed to get shareable content: %@", error);
      dispatch_semaphore_signal(sem);
      return;
    }

    // Use the main display
    SCDisplay *display = content.displays.firstObject;

    // Resolve pixel dimensions (Retina-aware)
    self_ptr->m_width = static_cast<uint32_t>(display.width);
    self_ptr->m_height = static_cast<uint32_t>(display.height);

    // Build content filter — capture the full display
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display
                                                      excludingWindows:@[]];

    // Build stream config
    SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
    config.width = display.width;
    config.height = display.height;
    config.minimumFrameInterval = CMTimeMake(1, targetFPS);
    config.queueDepth = 5;
    config.pixelFormat = kCVPixelFormatType_32BGRA;
    config.showsCursor = YES;

    // Create delegate
    SCStreamDelegateImpl *delegate = [[SCStreamDelegateImpl alloc] init];
    delegate.frameCallback = frameCallback;
    delegate.runningFlag = &(self_ptr->m_running);

    // Retain delegate in opaque pointer
    self_ptr->m_streamDelegate = (__bridge_retained void *)delegate;

    // Create stream
    SCStream *stream = [[SCStream alloc] initWithFilter:filter
                                          configuration:config
                                               delegate:delegate];

    // Add output on a high-priority background queue
    dispatch_queue_t q = dispatch_queue_create(
        "com.gupt.capture",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,
                                                QOS_CLASS_USER_INTERACTIVE, 0));
    NSError *addErr = nil;
    if (![stream addStreamOutput:delegate
                            type:SCStreamOutputTypeScreen
              sampleHandlerQueue:q
                           error:&addErr]) {
      NSLog(@"[MacScreenCapture] addStreamOutput failed: %@", addErr);
      dispatch_semaphore_signal(sem);
      return;
    }

    // Start stream (async — completion runs on main queue)
    [stream startCaptureWithCompletionHandler:^(NSError *startErr) {
      if (startErr) {
        NSLog(@"[MacScreenCapture] startCapture failed: %@", startErr);
      } else {
        // Store the stream object in the delegate so we can stop it later
        ((SCStreamDelegateImpl *)((__bridge id)(self_ptr->m_streamDelegate)))
            .stream = nil;
        // Stash stream reference via associated object
        objc_setAssociatedObject(delegate, "stream", stream,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        self_ptr->m_running = true;
        success = true;
      }
      dispatch_semaphore_signal(sem);
    }];
  }];

  dispatch_semaphore_wait(sem,
                          dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
  return success;
}

// ── stop
// ──────────────────────────────────────────────────────────────────────

void MacScreenCapture::stop() {
  if (!m_running)
    return;
  m_running = false;

  if (m_streamDelegate) {
    SCStreamDelegateImpl *delegate =
        (__bridge_transfer SCStreamDelegateImpl *)m_streamDelegate;
    m_streamDelegate = nullptr;

    SCStream *stream = objc_getAssociatedObject(delegate, "stream");
    if (stream) {
      [stream stopCaptureWithCompletionHandler:^(NSError *err) {
        if (err)
          NSLog(@"[MacScreenCapture] stopCapture error: %@", err);
      }];
    }
  }
}
