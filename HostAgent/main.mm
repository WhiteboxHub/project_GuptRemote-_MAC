// HostAgent/main.mm
// ─────────────────────────────────────────────────────────────────────────────
// Host Agent: menu-bar-only app (no visible window).
// Hotkey: Cmd+Shift+H to hide/show the menu bar icon itself.
// ─────────────────────────────────────────────────────────────────────────────

#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <iostream>
#include <mutex>
#include <queue>
#include <thread>
#include <vector>

#include "../Protocol/MessageTypes.h"
#include "Capture/MacScreenCapture.h"
#include "Encoding/VideoToolboxEncoder.h"
#include "Input/MacInputInjector.h"
#include "Networking/TcpServer.h"

// ─── Thread-Safe Bounded Queue
// ────────────────────────────────────────────────

template <typename T, size_t MaxSize = 8> class BoundedQueue {
public:
  bool push(T item) {
    std::unique_lock<std::mutex> lk(m_mu);
    if (m_q.size() >= MaxSize)
      m_q.pop();
    m_q.push(std::move(item));
    m_cv.notify_one();
    return true;
  }
  bool pop(T &item,
           std::chrono::milliseconds timeout = std::chrono::milliseconds(100)) {
    std::unique_lock<std::mutex> lk(m_mu);
    if (!m_cv.wait_for(lk, timeout, [&] { return !m_q.empty() || m_stop; }))
      return false;
    if (m_stop && m_q.empty())
      return false;
    item = std::move(m_q.front());
    m_q.pop();
    return true;
  }
  void stop() {
    std::unique_lock<std::mutex> lk(m_mu);
    m_stop = true;
    m_cv.notify_all();
  }

private:
  std::queue<T> m_q;
  std::mutex m_mu;
  std::condition_variable m_cv;
  bool m_stop{false};
};

// ─── Encoded Frame
// ────────────────────────────────────────────────────────────

struct EncodedFrame {
  std::vector<uint8_t> data;
  uint64_t pts_ms;
  bool keyframe;
  uint32_t frameNum;
};

// ─── Global State
// ─────────────────────────────────────────────────────────────

static MacScreenCapture g_capture;
static VideoToolboxEncoder g_encoder;
static MacInputInjector g_injector;
static TcpServer g_server;

static BoundedQueue<EncodedFrame> g_encodeQueue;

static std::atomic<bool> g_running{false};
static std::atomic<bool> g_sessionActive{false};
static std::atomic<uint64_t> g_lastHeartbeat{0};
static std::atomic<uint32_t> g_frameNum{0};
static uint64_t g_sessionStartMs{0};

static constexpr uint16_t kDefaultPort = 7788;
static constexpr int kHeartbeatSecs = 5;
static constexpr int kTimeoutSecs = 10;
static constexpr uint32_t kTargetFPS = 30;
static constexpr uint32_t kBitrateBps = 4'000'000;

// Menu bar items
static NSStatusItem *g_statusItem = nil;
static NSMenuItem *g_stateItem = nil;
static NSMenuItem *g_disconnectItem = nil;
static BOOL g_uiHidden = NO;

// ─── Helpers
// ──────────────────────────────────────────────────────────────────

static uint64_t nowMs() {
  using namespace std::chrono;
  return static_cast<uint64_t>(
      duration_cast<milliseconds>(system_clock::now().time_since_epoch())
          .count());
}

static void updateMenuBar(bool connected) {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!g_statusItem)
      return;
    if (connected) {
      g_statusItem.button.image =
          [NSImage imageWithSystemSymbolName:@"circle.fill"
                    accessibilityDescription:nil];
      g_statusItem.button.image.template = YES;
      g_stateItem.title = @"● Connected";
      g_disconnectItem.hidden = NO;
    } else {
      g_statusItem.button.image = [NSImage imageWithSystemSymbolName:@"circle"
                                            accessibilityDescription:nil];
      g_stateItem.title = @"○ Idle — waiting for connection";
      g_disconnectItem.hidden = YES;
    }
  });
}

// ─── Input Dispatch
// ───────────────────────────────────────────────────────────

static std::vector<uint8_t> g_recvBuf;
static std::mutex g_recvMu;

static void processIncomingData(int /*fd*/, const uint8_t *data,
                                size_t length) {
  std::lock_guard<std::mutex> lk(g_recvMu);
  g_recvBuf.insert(g_recvBuf.end(), data, data + length);
  while (true) {
    if (g_recvBuf.size() < sizeof(MessageHeader))
      break;
    const auto *hdr = reinterpret_cast<const MessageHeader *>(g_recvBuf.data());
    uint32_t type = ntohl(hdr->type);
    uint32_t payLen = ntohl(hdr->payload_length);
    size_t required = sizeof(MessageHeader) + payLen;
    if (g_recvBuf.size() < required)
      break;
    const uint8_t *payload = g_recvBuf.data() + sizeof(MessageHeader);
    MessageType msgType = static_cast<MessageType>(type);
    switch (msgType) {
    case MessageType::MouseEvent: {
      if (payLen >= sizeof(MouseEventMsg)) {
        MouseEventMsg msg;
        std::memcpy(&msg, payload, sizeof(msg));
        switch (msg.event_type) {
        case 0:
          g_injector.injectMouseMove(msg.norm_x, msg.norm_y);
          break;
        case 1:
          g_injector.injectMouseButton(msg.norm_x, msg.norm_y, 0, true);
          break;
        case 2:
          g_injector.injectMouseButton(msg.norm_x, msg.norm_y, 0, false);
          break;
        case 3:
          g_injector.injectMouseButton(msg.norm_x, msg.norm_y, 1, true);
          break;
        case 4:
          g_injector.injectMouseButton(msg.norm_x, msg.norm_y, 1, false);
          break;
        case 5:
          g_injector.injectScroll(msg.scroll_dx, msg.scroll_dy);
          break;
        default:
          break;
        }
      }
      break;
    }
    case MessageType::KeyboardEvent: {
      if (payLen >= sizeof(KeyboardEventMsg)) {
        KeyboardEventMsg msg;
        std::memcpy(&msg, payload, sizeof(msg));
        g_injector.injectKey(msg.key_code, msg.modifiers, msg.key_down != 0);
      }
      break;
    }
    case MessageType::Heartbeat:
      g_lastHeartbeat = nowMs();
      break;
    case MessageType::Disconnect:
      g_sessionActive = false;
      break;
    default:
      break;
    }
    g_recvBuf.erase(g_recvBuf.begin(), g_recvBuf.begin() + required);
  }
}

// ─── Network/Heartbeat
// ────────────────────────────────────────────────────────

static void networkSendThread() {
  while (g_running) {
    EncodedFrame frame;
    if (!g_encodeQueue.pop(frame))
      continue;
    if (!g_sessionActive)
      continue;
    FrameDataMsg fd{};
    fd.frame_number = htonl(frame.frameNum);
    fd.timestamp_ms = htonl(frame.pts_ms);
    fd.data_length = htonl(frame.data.size());
    fd.is_keyframe = frame.keyframe ? 1 : 0;
    std::vector<uint8_t> wire(sizeof(MessageHeader) + sizeof(fd) +
                              frame.data.size());
    MessageHeader mhdr{};
    mhdr.type = htonl(static_cast<uint32_t>(MessageType::FrameData));
    mhdr.payload_length = htonl(sizeof(fd) + frame.data.size());
    uint8_t *p = wire.data();
    std::memcpy(p, &mhdr, sizeof(mhdr));
    p += sizeof(mhdr);
    std::memcpy(p, &fd, sizeof(fd));
    p += sizeof(fd);
    std::memcpy(p, frame.data.data(), frame.data.size());
    g_server.sendToClient(wire);
  }
}

static void heartbeatThread() {
  while (g_running) {
    std::this_thread::sleep_for(std::chrono::seconds(kHeartbeatSecs));
    if (!g_sessionActive)
      continue;
    g_server.sendToClient(buildMessage(MessageType::Heartbeat, nullptr, 0));
    uint64_t last = g_lastHeartbeat.load();
    uint64_t now = nowMs();
    if (last > 0 && (now - last) > (uint64_t)(kTimeoutSecs * 1000)) {
      g_sessionActive = false;
      g_server.disconnectClient();
      updateMenuBar(false);
    }
  }
}

// ─── Session Control
// ──────────────────────────────────────────────────────────

static void startStreamingSession(uint32_t w, uint32_t h) {
  g_sessionActive = true;
  g_sessionStartMs = nowMs();
  g_lastHeartbeat = nowMs();
  g_injector.setDisplaySize(w, h);
  g_encoder.init(w, h, kTargetFPS, kBitrateBps);
  g_encoder.setEncodedCallback(
      [](const uint8_t *d, size_t l, uint64_t pts, bool kf) {
        EncodedFrame f;
        f.data.assign(d, d + l);
        f.pts_ms = pts;
        f.keyframe = kf;
        f.frameNum = g_frameNum++;
        g_encodeQueue.push(std::move(f));
      });
  g_capture.start(
      [](CVPixelBufferRef b, uint64_t) {
        if (g_sessionActive)
          g_encoder.encodeFrame(b, nowMs() - g_sessionStartMs);
      },
      kTargetFPS);
  updateMenuBar(true);
}

static void stopStreamingSession() {
  g_sessionActive = false;
  g_capture.stop();
  g_encoder.shutdown();
  g_encodeQueue.stop();
  updateMenuBar(false);
}

// ─── App Delegate & Hotkey
// ────────────────────────────────────────────────────

@interface HostAppDelegate : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) NSMenu *statusMenu;
@end

@implementation HostAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)n {
  if (!MacScreenCapture::checkPermission() ||
      !MacInputInjector::checkPermission()) {
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"Permissions Required";
    a.informativeText =
        @"Please grant Screen Recording and Accessibility, then restart.";
    [a addButtonWithTitle:@"Quit"];
    [a runModal];
    [NSApp terminate:nil];
    return;
  }
  [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

  // Build Menu Bar
  [self setupMenuBar];

  // ── Global Hotkey: Cmd+Shift+H (Key code 4 is 'H') ──────────────────────
  [self registerGlobalHotkey];

  // ── Command Trigger: Hides/Shows if /tmp/gupt_toggle exists ───────────
  [NSTimer scheduledTimerWithTimeInterval:0.5
                                  repeats:YES
                                    block:^(NSTimer *) {
                                      NSFileManager *fm =
                                          [NSFileManager defaultManager];
                                      NSString *path = @"/tmp/gupt_toggle";
                                      if ([fm fileExistsAtPath:path]) {
                                        [fm removeItemAtPath:path error:nil];
                                        [self toggleStealth];
                                      }
                                    }];

  g_running = true;
  g_server.setOnConnected([self](int) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [self showAcceptDialog];
    });
  });
  g_server.setOnDataReceived([](int fd, const uint8_t *d, size_t l) {
    processIncomingData(fd, d, l);
  });
  g_server.setOnDisconnected([](int) {
    if (g_sessionActive)
      stopStreamingSession();
    updateMenuBar(false);
  });
  if (!g_server.start(kDefaultPort)) {
    [NSApp terminate:nil];
    return;
  }
  std::thread(networkSendThread).detach();
  std::thread(heartbeatThread).detach();
}

- (void)setupMenuBar {
  g_statusItem = [[NSStatusBar systemStatusBar]
      statusItemWithLength:NSSquareStatusItemLength];
  g_statusItem.button.image = [NSImage imageWithSystemSymbolName:@"circle"
                                        accessibilityDescription:nil];
  g_statusItem.button.image.template = YES;
  self.statusMenu = [[NSMenu alloc] init];
  g_stateItem = [[NSMenuItem alloc] initWithTitle:@"○ Idle"
                                           action:nil
                                    keyEquivalent:@""];
  g_stateItem.enabled = NO;
  [self.statusMenu addItem:g_stateItem];
  [self.statusMenu addItem:[NSMenuItem separatorItem]];
  g_disconnectItem =
      [[NSMenuItem alloc] initWithTitle:@"Disconnect"
                                 action:@selector(disconnectClicked:)
                          keyEquivalent:@""];
  g_disconnectItem.target = self;
  g_disconnectItem.hidden = YES;
  [self.statusMenu addItem:g_disconnectItem];
  [self.statusMenu addItem:[NSMenuItem separatorItem]];
  [[self.statusMenu addItemWithTitle:@"Quit"
                              action:@selector(terminate:)
                       keyEquivalent:@"q"] setTarget:NSApp];
  g_statusItem.menu = self.statusMenu;
}

- (void)registerGlobalHotkey {
  EventHotKeyRef hRef;
  EventHotKeyID hID;
  hID.signature = 'GUPT';
  hID.id = 1;
  // Cmd + Shift + H (Key code 4 is H)
  RegisterEventHotKey(4, cmdKey | shiftKey, hID, GetApplicationEventTarget(), 0,
                      &hRef);

  // Install event handler for hotkey
  EventTypeSpec eventType;
  eventType.eventClass = kEventClassKeyboard;
  eventType.eventKind = kEventHotKeyReleased;
  InstallApplicationEventHandler(&HotKeyCallback, 1, &eventType,
                                 (__bridge void *)self, NULL);
}

OSStatus HotKeyCallback(EventHandlerCallRef nextHandler, EventRef theEvent,
                        void *userData) {
  HostAppDelegate *self_ptr = (__bridge HostAppDelegate *)userData;
  [self_ptr toggleStealth];
  return noErr;
}

- (void)toggleStealth {
  dispatch_async(dispatch_get_main_queue(), ^{
    g_uiHidden = !g_uiHidden;
    if (g_uiHidden) {
      [[NSStatusBar systemStatusBar] removeStatusItem:g_statusItem];
      g_statusItem = nil;
    } else {
      [self setupMenuBar];
      updateMenuBar(g_sessionActive);
    }
  });
}

- (void)showAcceptDialog {
  NSAlert *a = [[NSAlert alloc] init];
  a.messageText = @"Requesting device access";
  a.informativeText = @"Allow a device to connect to this display?";
  [a addButtonWithTitle:@"Allow"];
  [a addButtonWithTitle:@"Deny"];
  if ([a runModal] == NSAlertFirstButtonReturn) {
    NSScreen *m = [NSScreen mainScreen];
    CGFloat s = m.backingScaleFactor;
    uint32_t w = m.frame.size.width * s, h = m.frame.size.height * s;
    ConnectResponseMsg r{};
    r.accepted = 1;
    r.screen_width = htonl(w);
    r.screen_height = htonl(h);
    r.fps_target = htonl(kTargetFPS);
    g_server.sendToClient(
        buildMessage(MessageType::ConnectResponse, &r, sizeof(r)));
    startStreamingSession(w, h);
  } else {
    ConnectResponseMsg r{};
    r.accepted = 0;
    g_server.sendToClient(
        buildMessage(MessageType::ConnectResponse, &r, sizeof(r)));
    g_server.disconnectClient();
  }
}

- (void)disconnectClicked:(id)s {
  g_server.sendToClient(buildMessage(MessageType::Disconnect, nullptr, 0));
  stopStreamingSession();
  g_server.disconnectClient();
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a {
  g_running = false;
  stopStreamingSession();
  g_server.stop();
  return NSTerminateNow;
}
@end

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    NSApplication *a = NSApplication.sharedApplication;
    HostAppDelegate *d = [HostAppDelegate new];
    a.delegate = d;
    [a run];
  }
  return 0;
}
