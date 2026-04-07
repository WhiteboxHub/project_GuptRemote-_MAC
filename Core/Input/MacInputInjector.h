// Core/Input/MacInputInjector.h
// ─────────────────────────────────────────────────────────────────────────────
// Mouse and keyboard injection using CGEventPost (CoreGraphics).
// Requires Accessibility permission.
// ─────────────────────────────────────────────────────────────────────────────

#pragma once

#include <cstdint>

class MacInputInjector {
public:
  MacInputInjector() = default;
  ~MacInputInjector() = default;

  MacInputInjector(const MacInputInjector &) = delete;
  MacInputInjector &operator=(const MacInputInjector &) = delete;

  // Check / request Accessibility permission.
  // Returns true if already trusted; false if the user must grant it
  // (the system will have opened System Settings automatically).
  static bool checkPermission();

  // Set the display dimensions used for coordinate mapping.
  // Call this once at session start with the host screen size.
  void setDisplaySize(uint32_t width, uint32_t height);

  // ── Mouse ────────────────────────────────────────────────────────────────

  // Move cursor to normalised position [0,1] × [0,1].
  void injectMouseMove(float normX, float normY);

  // Left or right button press/release.
  // button: 0 = left, 1 = right
  void injectMouseButton(float normX, float normY, int button, bool down);

  // Scroll wheel event.
  // dx: horizontal delta (lines), dy: vertical delta (lines)
  void injectScroll(int dx, int dy);

  // ── Keyboard ─────────────────────────────────────────────────────────────

  // keyCode  : CGKeyCode (USB HID key code as used by CGEvent)
  // modifiers: CGEventFlags bitmask
  // down     : true = key press, false = key release
  void injectKey(uint32_t keyCode, uint32_t modifiers, bool down);

private:
  uint32_t m_displayWidth{1920};
  uint32_t m_displayHeight{1080};
};
