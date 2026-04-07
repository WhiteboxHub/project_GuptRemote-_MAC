# Gupt Remote Desktop — macOS Edition

A production-quality **Mac-to-Mac** remote desktop system built with C++17 and native macOS frameworks. Streams the host screen at 30–60 FPS over LAN with H264 hardware encoding and full mouse/keyboard control.

---

## Requirements

| Requirement                        | Details                                   |
| ---------------------------------- | ----------------------------------------- |
| **macOS**                    | 12.0 Monterey or later (ScreenCaptureKit) |
| **Xcode Command Line Tools** | `xcode-select --install`                |
| **CMake**                    | 3.20+ (`brew install cmake`)            |
| **Two Macs**                 | Connected to the same LAN                 |

---

## Project Structure

```
mac11/
├── CMakeLists.txt          # Root build
├── Protocol/
│   └── MessageTypes.h      # Binary wire protocol
├── Core/
│   ├── Networking/         # TcpServer / TcpClient (POSIX)
│   ├── Capture/            # MacScreenCapture (ScreenCaptureKit)
│   ├── Encoding/           # VideoToolboxEncoder (H264 hardware)
│   └── Input/              # MacInputInjector (CGEventPost)
├── HostAgent/              # Host app (screen sharing side)
│   ├── main.mm
│   ├── CMakeLists.txt
│   └── HostAgent.entitlements
└── ClientViewer/           # Client app (viewing/control side)
    ├── main.mm
    └── CMakeLists.txt
```

---

## Build Instructions

Run these commands on each Mac (both builds use the same source tree):

```bash
# Clone / copy the mac11/ directory onto your Mac, then:
cd /path/to/mac11

# Configure (Release build)
cmake -B build -DCMAKE_BUILD_TYPE=Release

# Build Host Agent
cmake --build build --target HostAgent --parallel

# Build Client Viewer
cmake --build build --target ClientViewer --parallel
```

Both executables are placed under `build/HostAgent/` and `build/ClientViewer/`.

---

## Stealth Commands (Panic Mode)

Both apps support a "Panic Mode" to instantly hide all UI from your screen (and the interviewer's screen).

| Method             | Command                    | Result                            |
| ------------------ | -------------------------- | --------------------------------- |
| **Hotkey**   | `Command + Shift + H`    | Toggles visibility of window/icon |
| **Terminal** | `touch /tmp/gupt_toggle` | Toggles visibility of window/icon |

- **HostAgent:** Hides the menu bar icon (zero visible presence).
- **ClientViewer:** Hides the window and removes the app from the Dock.
- Apply the same command again to **View** the apps.

---

## macOS Permissions (CRITICAL)

Both apps require manual permission grants the first time they run.

### Host Agent requires:

1. **Screen Recording** — System Settings → Privacy & Security → Screen Recording
2. **Accessibility** — System Settings → Privacy & Security → Accessibility

> The app will show a dialog and open System Settings automatically if permissions are missing.

### Client Viewer:

No special permissions required (it only renders and sends input events over the network).

---

## Running — Step by Step

### Mac A — Host (the Mac being controlled)

```bash
./build/HostAgent/HostAgent.app/Contents/MacOS/HostAgent
```

- A small floating status window appears showing **"⬤ Idle — waiting for connection"**
- Find this Mac's IP: `System Settings → Wi-Fi → Details` or run `ipconfig getifaddr en0`

### Mac B — Client (the controlling Mac)

```bash
./build/ClientViewer/ClientViewer.app/Contents/MacOS/ClientViewer
```

1. Enter **Mac A's IP address** in the IP field
2. Port: `7788` (default)
3. Click **Connect**

### On Mac A:

4. An **Accept / Reject** dialog appears → click **Accept**

### On Mac B:

5. Mac A's screen streams into the MetalKit view
6. Move your mouse / type — events are forwarded to Mac A in real time

---

## Configuration

Key constants (edit in source, then rebuild):

| Symbol             | File                  | Default       | Description         |
| ------------------ | --------------------- | ------------- | ------------------- |
| `kDefaultPort`   | `HostAgent/main.mm` | `7788`      | TCP listen port     |
| `kTargetFPS`     | `HostAgent/main.mm` | `30`        | Capture/encode FPS  |
| `kBitrateBps`    | `HostAgent/main.mm` | `4 000 000` | H264 target bitrate |
| `kHeartbeatSecs` | both                  | `5`         | Heartbeat interval  |
| `kTimeoutSecs`   | both                  | `10`        | Disconnect timeout  |

---

## Architecture Overview

```
Host Mac                              Client Mac
─────────────────────────────         ─────────────────────────────
ScreenCaptureKit (SCStream)
      │ CVPixelBuffer
      ▼
VideoToolbox (H264 encode)
      │ NAL units
      ▼
TcpServer ─────────────────── TCP ──► TcpClient
                                           │ encoded frames
                                           ▼
                                      VTDecompressionSession
                                           │ CVPixelBuffer
                                           ▼
                                      Metal (MTKView)

TcpServer ◄────────────────── TCP ─── TcpClient
   │ MouseEvent / KeyboardEvent
   ▼
CGEventPost (MacInputInjector)
```

---

## Troubleshooting

| Problem                                 | Solution                                                                       |
| --------------------------------------- | ------------------------------------------------------------------------------ |
| Black screen on client                  | Grant Screen Recording permission on**Host** Mac, then restart HostAgent |
| Mouse/keyboard not working              | Grant Accessibility permission on**Host** Mac, then restart HostAgent    |
| Connection refused                      | Check firewall:`System Settings → Network → Firewall` — allow HostAgent   |
| Build fails: ScreenCaptureKit not found | Requires macOS 12+ SDK. Update Xcode command-line tools                        |
| Low FPS                                 | Reduce `kTargetFPS` or `kBitrateBps`; check LAN bandwidth                  |


---

## Performance

| Metric        | Target                       |
| ------------- | ---------------------------- |
| Latency (LAN) | < 120 ms                     |
| FPS           | 30–60                       |
| Encoding      | Hardware H264 (VideoToolbox) |
| Transport     | TCP with `TCP_NODELAY`     |
| Rendering     | Metal GPU pipeline           |
