// ClientViewer/main.mm
// ─────────────────────────────────────────────────────────────────────────────
// Display Mirror — Cmd+Shift+H to toggle window visibility.
// ─────────────────────────────────────────────────────────────────────────────

#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>
#import <MetalKit/MetalKit.h>
#import <VideoToolbox/VideoToolbox.h>

#include <arpa/inet.h>
#include <atomic>
#include <chrono>
#include <cstring>
#include <iostream>
#include <mutex>
#include <thread>
#include <vector>

#include "../Protocol/MessageTypes.h"
#include "Networking/TcpClient.h"

// ─── Global State
// ─────────────────────────────────────────────────────────────

static TcpClient g_client;
static VTDecompressionSessionRef g_decodeSession{nullptr};
static CMFormatDescriptionRef g_formatDesc{nullptr};
static std::atomic<bool> g_connected{false};
static std::atomic<uint32_t> g_screenWidth{1920};
static std::atomic<uint32_t> g_screenHeight{1080};
static std::atomic<uint64_t> g_lastHeartbeat{0};
static CVPixelBufferRef g_latestFrame{nullptr};
static std::mutex g_frameMu;
static std::atomic<uint32_t> g_frameCount{0};
static BOOL g_uiHidden{NO};

static NSButton *g_connectBtn = nil;
static NSTextField *g_statusLabel = nil;
static NSTextField *g_fpsLabel = nil;
static NSTextField *g_ipField = nil;
static NSTextField *g_portField = nil;
static MTKView *g_mtkView = nil;
static NSWindow *g_mainWindow = nil;

static constexpr int kHeartbeatSecs = 5;
static constexpr int kTimeoutSecs = 10;

static uint64_t nowMs() {
  return (uint64_t)std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

// ─── H264/VT Logic
// ────────────────────────────────────────────────────────────

static bool buildFormatDesc(const uint8_t *d, size_t l,
                            CMFormatDescriptionRef &out) {
  const uint8_t *s = 0, *p = 0;
  size_t sl = 0, pl = 0, i = 0;
  while (i + 4 < l) {
    if (d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 0 && d[i + 3] == 1) {
      size_t ns = i + 4;
      uint8_t t = d[ns] & 0x1F, ne = ns + 1;
      while (ne + 3 < l) {
        if (d[ne] == 0 && d[ne + 1] == 0 && d[ne + 2] == 0 && d[ne + 3] == 1)
          break;
        ++ne;
      }
      if (ne + 3 >= l)
        ne = l;
      if (t == 7) {
        s = d + ns;
        sl = ne - ns;
      }
      if (t == 8) {
        p = d + ns;
        pl = ne - ns;
      }
      i = ne;
    } else
      ++i;
  }
  if (!s || !p)
    return false;
  const uint8_t *ps[2] = {s, p};
  size_t sz[2] = {sl, pl};
  return CMVideoFormatDescriptionCreateFromH264ParameterSets(
             kCFAllocatorDefault, 2, ps, sz, 4, &out) == noErr;
}

static void decompressOutput(void *, void *, OSStatus st, VTDecodeInfoFlags,
                             CVImageBufferRef img, CMTime, CMTime) {
  if (st != noErr || !img)
    return;
  CVPixelBufferRetain(img);
  {
    std::lock_guard<std::mutex> lk(g_frameMu);
    if (g_latestFrame)
      CVPixelBufferRelease(g_latestFrame);
    g_latestFrame = img;
  }
  g_frameCount++;
  dispatch_async(dispatch_get_main_queue(), ^{
    [g_mtkView setNeedsDisplay:YES];
  });
}

static bool createDecodeSession() {
  if (!g_formatDesc)
    return false;
  if (g_decodeSession) {
    VTDecompressionSessionInvalidate(g_decodeSession);
    CFRelease(g_decodeSession);
    g_decodeSession = 0;
  }
  VTDecompressionOutputCallbackRecord cb = {decompressOutput, 0};
  NSDictionary *a = @{
    (__bridge NSString *)
    kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)
  };
  return VTDecompressionSessionCreate(kCFAllocatorDefault, g_formatDesc, 0,
                                      (__bridge CFDictionaryRef)a, &cb,
                                      &g_decodeSession) == noErr;
}

static void decodeH264Frame(const uint8_t *d, size_t l, uint64_t pts, bool kf) {
  if (kf || !g_formatDesc) {
    CMFormatDescriptionRef n = 0;
    if (buildFormatDesc(d, l, n)) {
      if (g_formatDesc)
        CFRelease(g_formatDesc);
      g_formatDesc = n;
      createDecodeSession();
    }
  }
  if (!g_decodeSession || !g_formatDesc)
    return;
  CMBlockBufferRef bb = 0;
  CMBlockBufferCreateWithMemoryCopy(kCFAllocatorDefault, d, l, 0, 0, 0, l, 0,
                                    &bb);
  if (!bb)
    return;
  CMSampleBufferRef sb = 0;
  const size_t sz = l;
  CMSampleBufferCreate(kCFAllocatorDefault, bb, true, 0, 0, g_formatDesc, 1, 0,
                       0, 1, &sz, &sb);
  CFRelease(bb);
  if (!sb)
    return;
  VTDecompressionSessionDecodeFrame(
      g_decodeSession, sb, kVTDecodeFrame_EnableAsynchronousDecompression, 0,
      0);
  CFRelease(sb);
}

// ─── Network/UI Loop
// ──────────────────────────────────────────────────────────

static std::vector<uint8_t> g_recvBuf;
static std::mutex g_recvMu;
static void onDataReceived(const uint8_t *d, size_t l) {
  std::lock_guard<std::mutex> lk(g_recvMu);
  g_recvBuf.insert(g_recvBuf.end(), d, d + l);
  while (true) {
    if (g_recvBuf.size() < sizeof(MessageHeader))
      break;
    const auto *h = (const MessageHeader *)g_recvBuf.data();
    uint32_t t = ntohl(h->type), pl = ntohl(h->payload_length);
    if (pl > 4 * 1024 * 1024) {
      g_recvBuf.clear();
      break;
    }
    size_t req = sizeof(MessageHeader) + pl;
    if (g_recvBuf.size() < req)
      break;
    const uint8_t *pay = g_recvBuf.data() + sizeof(MessageHeader);
    switch (static_cast<MessageType>(t)) {
    case MessageType::ConnectResponse: {
      if (pl >= sizeof(ConnectResponseMsg)) {
        ConnectResponseMsg r;
        std::memcpy(&r, pay, sizeof(r));
        if (r.accepted) {
          g_screenWidth = ntohl(r.screen_width);
          g_screenHeight = ntohl(r.screen_height);
          g_connected = true;
          g_lastHeartbeat = nowMs();
          dispatch_async(dispatch_get_main_queue(), ^{
            g_statusLabel.stringValue = @"Connected";
            g_statusLabel.textColor = NSColor.systemGreenColor;
            g_connectBtn.title = @"Disconnect";
            NSRect fr = g_mainWindow.frame;
            fr.size.width = g_screenWidth * 0.5f;
            fr.size.height = g_screenHeight * 0.5f + 52;
            [g_mainWindow setFrame:fr display:YES animate:YES];
          });
        } else {
          dispatch_async(dispatch_get_main_queue(), ^{
            g_statusLabel.stringValue = @"Connection denied";
            g_statusLabel.textColor = NSColor.systemRedColor;
          });
          g_client.disconnect();
        }
      }
      break;
    }
    case MessageType::FrameData: {
      if (pl >= sizeof(FrameDataMsg)) {
        FrameDataMsg f;
        std::memcpy(&f, pay, sizeof(f));
        decodeH264Frame(pay + sizeof(f), ntohl(f.data_length),
                        ntohl(f.timestamp_ms), f.is_keyframe != 0);
      }
      break;
    }
    case MessageType::Heartbeat:
      g_lastHeartbeat = nowMs();
      g_client.send(buildMessage(MessageType::Heartbeat, 0, 0));
      break;
    case MessageType::Disconnect:
      g_connected = false;
      dispatch_async(dispatch_get_main_queue(), ^{
        g_statusLabel.stringValue = @"Disconnected";
        g_connectBtn.title = @"Connect";
      });
      g_client.disconnect();
      break;
    default:
      break;
    }
    g_recvBuf.erase(g_recvBuf.begin(), g_recvBuf.begin() + req);
  }
}

// ─── Metal Renderer
// ───────────────────────────────────────────────────────────

@interface RenderView : MTKView <MTKViewDelegate>
@property id<MTLRenderPipelineState> ps;
@property id<MTLCommandQueue> cq;
@property CVMetalTextureCacheRef tc;
@end
@implementation RenderView
- (instancetype)initWithFrame:(CGRect)f device:(id<MTLDevice>)dev {
  self = [super initWithFrame:f device:dev];
  if (!self)
    return 0;
  self.delegate = self;
  self.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
  self.clearColor = MTLClearColorMake(0.07, 0.07, 0.07, 1);
  self.enableSetNeedsDisplay = YES;
  self.paused = YES;
  _cq = [dev newCommandQueue];
  CVMetalTextureCacheCreate(0, 0, dev, 0, &_tc);
  NSError *e = 0;
  id<MTLLibrary> l = [dev newLibraryWithSource:@R"(#include <metal_stdlib>
using namespace metal; struct V{float4 p[[position]];float2 u;}; vertex V v(uint i[[vertex_id]]){float2 p[]={{-1,-1},{1,-1},{-1,1},{1,1}};float2 u[]={{0,1},{1,1},{0,0},{1,0}};V o;o.p=float4(p[i],0,1);o.u=u[i];return o;}
fragment float4 f(V i[[stage_in]],texture2d<float> t[[texture(0)]]){constexpr sampler s(filter::linear);return t.sample(s,i.u);})"
                                       options:0
                                         error:&e];
  MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
  pd.vertexFunction = [l newFunctionWithName:@"v"];
  pd.fragmentFunction = [l newFunctionWithName:@"f"];
  pd.colorAttachments[0].pixelFormat = self.colorPixelFormat;
  _ps = [dev newRenderPipelineStateWithDescriptor:pd error:&e];
  return self;
}
- (void)mtkView:(MTKView *)v drawableSizeWillChange:(CGSize)s {
}
- (void)drawInMTKView:(MTKView *)v {
  CVPixelBufferRef b = 0;
  {
    std::lock_guard<std::mutex> lk(g_frameMu);
    if (g_latestFrame) {
      b = g_latestFrame;
      CVPixelBufferRetain(b);
    }
  }
  if (!b)
    return;
  CVMetalTextureRef ct = 0;
  CVMetalTextureCacheCreateTextureFromImage(
      0, _tc, b, 0, MTLPixelFormatBGRA8Unorm, CVPixelBufferGetWidth(b),
      CVPixelBufferGetHeight(b), 0, &ct);
  CVPixelBufferRelease(b);
  if (!ct)
    return;
  id<MTLTexture> t = CVMetalTextureGetTexture(ct);
  CFRelease(ct);
  if (!t)
    return;
  id<MTLCommandBuffer> cm = [_cq commandBuffer];
  MTLRenderPassDescriptor *r = v.currentRenderPassDescriptor;
  if (!r)
    return;
  id<MTLRenderCommandEncoder> ec = [cm renderCommandEncoderWithDescriptor:r];
  [ec setRenderPipelineState:_ps];
  [ec setFragmentTexture:t atIndex:0];
  [ec drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
  [ec endEncoding];
  [cm presentDrawable:v.currentDrawable];
  [cm commit];
}
- (BOOL)acceptsFirstResponder {
  return YES;
}
- (void)sendM:(NSEvent *)e t:(uint8_t)t {
  if (!g_connected)
    return;
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  NSSize s = self.bounds.size;
  MouseEventMsg m{};
  m.event_type = t;
  m.norm_x = p.x / s.width;
  m.norm_y = 1.0 - p.y / s.height;
  if (t == 5)
    m.scroll_dy = e.scrollingDeltaY;
  g_client.send(buildMessage(MessageType::MouseEvent, &m, sizeof(m)));
}
- (void)mouseMoved:(NSEvent *)e {
  [self sendM:e t:0];
}
- (void)mouseDragged:(NSEvent *)e {
  [self sendM:e t:0];
}
- (void)mouseDown:(NSEvent *)e {
  [self sendM:e t:1];
}
- (void)mouseUp:(NSEvent *)e {
  [self sendM:e t:2];
}
- (void)rightMouseDown:(NSEvent *)e {
  [self sendM:e t:3];
}
- (void)rightMouseUp:(NSEvent *)e {
  [self sendM:e t:4];
}
- (void)scrollWheel:(NSEvent *)e {
  [self sendM:e t:5];
}
- (void)keyDown:(NSEvent *)e {
  if (!g_connected)
    return;
  KeyboardEventMsg m{};
  m.key_down = 1;
  m.key_code = htonl(e.keyCode);
  m.modifiers = htonl(e.modifierFlags);
  g_client.send(buildMessage(MessageType::KeyboardEvent, &m, sizeof(m)));
}
- (void)keyUp:(NSEvent *)e {
  if (!g_connected)
    return;
  KeyboardEventMsg m{};
  m.key_down = 0;
  m.key_code = htonl(e.keyCode);
  m.modifiers = htonl(e.modifierFlags);
  g_client.send(buildMessage(MessageType::KeyboardEvent, &m, sizeof(m)));
}
@end

// ─── App Delegate & Hotkey
// ────────────────────────────────────────────────────

@interface ClientAppDelegate : NSObject <NSApplicationDelegate>
@property NSTimer *ft, *ht;
@end
@implementation ClientAppDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)n {
  NSRect wr = NSMakeRect(160, 160, 800, 540);
  g_mainWindow = [[NSWindow alloc]
      initWithContentRect:wr
                styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                           NSWindowStyleMaskMiniaturizable |
                           NSWindowStyleMaskResizable)
                  backing:NSBackingStoreBuffered
                    defer:NO];
  g_mainWindow.title = @"Display Mirror";
  [g_mainWindow makeKeyAndOrderFront:nil];
  NSView *cv = g_mainWindow.contentView;
  NSView *bar = [[NSView alloc]
      initWithFrame:NSMakeRect(0, wr.size.height - 52, wr.size.width, 52)];
  bar.wantsLayer = YES;
  bar.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
  bar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
  [cv addSubview:bar];
  g_ipField = [[NSTextField alloc] initWithFrame:NSMakeRect(10, 13, 175, 26)];
  g_ipField.placeholderString = @"Connection IP";
  [bar addSubview:g_ipField];
  g_portField = [[NSTextField alloc] initWithFrame:NSMakeRect(193, 13, 62, 26)];
  g_portField.stringValue = @"7788";
  [bar addSubview:g_portField];
  g_connectBtn = [NSButton buttonWithTitle:@"Connect"
                                    target:self
                                    action:@selector(connectClicked:)];
  g_connectBtn.frame = NSMakeRect(263, 11, 90, 30);
  [bar addSubview:g_connectBtn];
  g_statusLabel = [NSTextField labelWithString:@"Ready"];
  g_statusLabel.frame = NSMakeRect(361, 16, 200, 20);
  g_statusLabel.textColor = NSColor.secondaryLabelColor;
  [bar addSubview:g_statusLabel];
  g_mtkView = [[RenderView alloc]
      initWithFrame:NSMakeRect(0, 0, wr.size.width, wr.size.height - 52)
             device:MTLCreateSystemDefaultDevice()];
  g_mtkView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [cv addSubview:g_mtkView];
  [g_mainWindow makeFirstResponder:g_mtkView];

  // Global Hotkey: Cmd+Shift+H
  [self registerHotkey];

  // Command Trigger: Hides/Shows if /tmp/gupt_toggle exists
  [NSTimer scheduledTimerWithTimeInterval:0.5
                                  repeats:YES
                                    block:^(NSTimer *t) {
                                      if ([[NSFileManager defaultManager]
                                              fileExistsAtPath:
                                                  @"/tmp/gupt_toggle"]) {
                                        [self toggleUI];
                                      }
                                    }];

  self.ft = [NSTimer scheduledTimerWithTimeInterval:1
                                            repeats:YES
                                              block:^(NSTimer *) {
                                                g_frameCount.exchange(0);
                                              }];
  self.ht = [NSTimer
      scheduledTimerWithTimeInterval:5
                             repeats:YES
                               block:^(NSTimer *) {
                                 if (!g_connected)
                                   return;
                                 if (nowMs() - g_lastHeartbeat > 10000) {
                                   g_connected = false;
                                   g_client.disconnect();
                                 }
                                 g_client.send(buildMessage(
                                     MessageType::Heartbeat, 0, 0));
                               }];
}
- (void)registerHotkey {
  EventHotKeyRef r;
  EventHotKeyID id;
  id.signature = 'MIRR';
  id.id = 1;
  RegisterEventHotKey(4, cmdKey | shiftKey, id, GetApplicationEventTarget(), 0,
                      &r);
  EventTypeSpec t;
  t.eventClass = kEventClassKeyboard;
  t.eventKind = kEventHotKeyReleased;
  InstallApplicationEventHandler(&HotKeyTrigger, 1, &t, (__bridge void *)self,
                                 0);
}
OSStatus HotKeyTrigger(EventHandlerCallRef n, EventRef e, void *ud) {
  [(__bridge ClientAppDelegate *)ud toggleUI];
  return noErr;
}
- (void)toggleUI {
  dispatch_async(dispatch_get_main_queue(), ^{
    g_uiHidden = !g_uiHidden;
    if (g_uiHidden) {
      [g_mainWindow orderOut:nil];
      [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    } else {
      [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
      [g_mainWindow makeKeyAndOrderFront:nil];
      [NSApp activateIgnoringOtherApps:YES];
    }
  });
}
- (void)connectClicked:(id)s {
  if (g_connected) {
    g_client.send(buildMessage(MessageType::Disconnect, 0, 0));
    g_client.disconnect();
    g_connected = false;
    return;
  }
  NSString *ip = g_ipField.stringValue;
  uint16_t p = (uint16_t)g_portField.intValue ?: 7788;
  g_client.setOnDataReceived(
      [](const uint8_t *d, size_t l) { onDataReceived(d, l); });
  dispatch_async(dispatch_get_global_queue(0, 0), ^{
    if (g_client.connect(ip.UTF8String, p)) {
      ConnectRequestMsg r{};
      r.protocol_version = 1;
      NSRect b = g_mtkView.bounds;
      r.client_width = htonl(b.size.width);
      r.client_height = htonl(b.size.height);
      g_client.send(buildMessage(MessageType::ConnectRequest, &r, sizeof(r)));
    }
  });
}
@end
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    NSApplication *a = NSApplication.sharedApplication;
    ClientAppDelegate *d = [ClientAppDelegate new];
    a.delegate = d;
    [a run];
  }
  return 0;
}
