// Core/Input/MacInputInjector.cpp
// ─────────────────────────────────────────────────────────────────────────────
// Mouse/keyboard injection via CGEventPost.
// ─────────────────────────────────────────────────────────────────────────────

#include "MacInputInjector.h"

#include <ApplicationServices/ApplicationServices.h>
#include <CoreGraphics/CoreGraphics.h>
#include <iostream>


// ─── Permission
// ───────────────────────────────────────────────────────────────

bool MacInputInjector::checkPermission() {
  // AXIsProcessTrustedWithOptions prompts automatically if
  // kAXTrustedCheckOptionPrompt = true
  NSDictionary *opts =
      @{(__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES};
  bool trusted = AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
  if (!trusted) {
    std::cerr
        << "[MacInputInjector] Accessibility permission not granted.\n"
        << "  → Open System Settings → Privacy & Security → Accessibility\n"
        << "    and enable this application.\n";
  }
  return trusted;
}

// ─── setDisplaySize
// ───────────────────────────────────────────────────────────

void MacInputInjector::setDisplaySize(uint32_t width, uint32_t height) {
  m_displayWidth = width;
  m_displayHeight = height;
}

// ─── Mouse helpers
// ────────────────────────────────────────────────────────────

static CGPoint normToDisplay(float normX, float normY, uint32_t w, uint32_t h) {
  // Clamp to [0,1]
  normX = normX < 0.f ? 0.f : (normX > 1.f ? 1.f : normX);
  normY = normY < 0.f ? 0.f : (normY > 1.f ? 1.f : normY);
  // CGPoint origin is top-left, matching normalised coordinates
  return CGPointMake(normX * static_cast<float>(w),
                     normY * static_cast<float>(h));
}

// ─── injectMouseMove
// ──────────────────────────────────────────────────────────

void MacInputInjector::injectMouseMove(float normX, float normY) {
  CGPoint pt = normToDisplay(normX, normY, m_displayWidth, m_displayHeight);
  CGEventRef ev = CGEventCreateMouseEvent(nullptr, kCGEventMouseMoved, pt,
                                          kCGMouseButtonLeft);
  if (!ev)
    return;
  CGEventPost(kCGHIDEventTap, ev);
  CFRelease(ev);
}

// ─── injectMouseButton
// ────────────────────────────────────────────────────────

void MacInputInjector::injectMouseButton(float normX, float normY, int button,
                                         bool down) {
  CGPoint pt = normToDisplay(normX, normY, m_displayWidth, m_displayHeight);

  CGEventType evType;
  CGMouseButton cgButton;

  if (button == 0) {
    cgButton = kCGMouseButtonLeft;
    evType = down ? kCGEventLeftMouseDown : kCGEventLeftMouseUp;
  } else {
    cgButton = kCGMouseButtonRight;
    evType = down ? kCGEventRightMouseDown : kCGEventRightMouseUp;
  }

  CGEventRef ev = CGEventCreateMouseEvent(nullptr, evType, pt, cgButton);
  if (!ev)
    return;
  CGEventPost(kCGHIDEventTap, ev);
  CFRelease(ev);
}

// ─── injectScroll
// ─────────────────────────────────────────────────────────────

void MacInputInjector::injectScroll(int dx, int dy) {
  // CGEventCreateScrollWheelEvent: axis1 = vertical, axis2 = horizontal
  CGEventRef ev = CGEventCreateScrollWheelEvent(
      nullptr, kCGScrollEventUnitLine, 2,
      -dy, // axis1 (vertical) — negative = scroll down
      dx); // axis2 (horizontal)
  if (!ev)
    return;
  CGEventPost(kCGHIDEventTap, ev);
  CFRelease(ev);
}

// ─── injectKey
// ────────────────────────────────────────────────────────────────

void MacInputInjector::injectKey(uint32_t keyCode, uint32_t modifiers,
                                 bool down) {
  CGEventRef ev = CGEventCreateKeyboardEvent(
      nullptr, static_cast<CGKeyCode>(keyCode), down);
  if (!ev)
    return;

  // Apply modifier flags (Shift, Control, Alt, Command, etc.)
  if (modifiers) {
    CGEventSetFlags(ev, static_cast<CGEventFlags>(modifiers));
  }

  CGEventPost(kCGHIDEventTap, ev);
  CFRelease(ev);
}
