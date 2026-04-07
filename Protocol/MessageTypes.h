// Protocol/MessageTypes.h
// ─────────────────────────────────────────────────────────────────────────────
// Binary wire protocol for the macOS remote desktop system.
//
// Wire frame layout:
//   [4 bytes: MessageType (uint32_t, big-endian)]
//   [4 bytes: payload_length (uint32_t, big-endian)]
//   [N bytes: payload]
//
// All integer fields on the wire are big-endian.
// Structs used as payloads are packed (no padding).
// ─────────────────────────────────────────────────────────────────────────────

#pragma once

#include <cstdint>
#include <cstring>
#include <vector>
#include <stdexcept>
#include <sys/socket.h>
#include <arpa/inet.h>   // htonl / ntohl
#include <unistd.h>

// ─── Message Types ────────────────────────────────────────────────────────────

enum class MessageType : uint32_t {
    ConnectRequest  = 0x01,
    ConnectResponse = 0x02,
    FrameData       = 0x03,
    MouseEvent      = 0x04,
    KeyboardEvent   = 0x05,
    Heartbeat       = 0x06,
    Disconnect      = 0x07,
};

// ─── Wire Header ─────────────────────────────────────────────────────────────

#pragma pack(push, 1)

struct MessageHeader {
    uint32_t type;           // MessageType, big-endian
    uint32_t payload_length; // bytes following this header, big-endian
};

// ─── Payload Structs ──────────────────────────────────────────────────────────

// ConnectRequest  – sent by client to host
struct ConnectRequestMsg {
    uint8_t  protocol_version; // currently 1
    uint8_t  reserved[3];
    uint32_t client_width;     // client viewport width  (pixels)
    uint32_t client_height;    // client viewport height (pixels)
};

// ConnectResponse – sent by host to client
struct ConnectResponseMsg {
    uint8_t  accepted;         // 1 = accepted, 0 = rejected
    uint8_t  reserved[3];
    uint32_t screen_width;     // host display width  (logical pixels)
    uint32_t screen_height;    // host display height (logical pixels)
    uint32_t fps_target;       // host target FPS
};

// FrameData – sent by host; followed by raw H264 NAL unit bytes
struct FrameDataMsg {
    uint32_t frame_number;    // monotonically increasing
    uint32_t timestamp_ms;    // capture timestamp (ms from session start)
    uint32_t data_length;     // number of H264 bytes that follow
    uint8_t  is_keyframe;     // 1 if this is an IDR frame
    uint8_t  reserved[3];
};

// MouseEvent – sent by client to host
struct MouseEventMsg {
    uint8_t  event_type;      // 0=move, 1=left_down, 2=left_up,
                               // 3=right_down, 4=right_up,
                               // 5=scroll
    uint8_t  reserved[3];
    float    norm_x;          // normalised [0.0, 1.0] x position
    float    norm_y;          // normalised [0.0, 1.0] y position
    int32_t  scroll_dx;       // horizontal scroll delta (scroll events)
    int32_t  scroll_dy;       // vertical   scroll delta (scroll events)
};

// KeyboardEvent – sent by client to host
struct KeyboardEventMsg {
    uint8_t  key_down;        // 1 = key pressed, 0 = key released
    uint8_t  reserved[3];
    uint32_t key_code;        // CGKeyCode value
    uint32_t modifiers;       // CGEventFlags bitmask
};

#pragma pack(pop)

// ─── Framing Helpers ─────────────────────────────────────────────────────────

// Serialize a typed message into a byte buffer ready to send.
// payload may be nullptr if payload_size == 0.
inline std::vector<uint8_t> buildMessage(MessageType type,
                                          const void* payload,
                                          uint32_t    payload_size)
{
    std::vector<uint8_t> buf(sizeof(MessageHeader) + payload_size);
    MessageHeader hdr{};
    hdr.type           = htonl(static_cast<uint32_t>(type));
    hdr.payload_length = htonl(payload_size);
    std::memcpy(buf.data(), &hdr, sizeof(hdr));
    if (payload && payload_size > 0) {
        std::memcpy(buf.data() + sizeof(hdr), payload, payload_size);
    }
    return buf;
}

// Read exactly `n` bytes from a blocking socket fd.
// Returns false on EOF or error.
inline bool recvExact(int fd, void* buf, size_t n) {
    uint8_t* ptr = static_cast<uint8_t*>(buf);
    size_t   remaining = n;
    while (remaining > 0) {
        ssize_t r = ::recv(fd, ptr, remaining, MSG_WAITALL);
        if (r <= 0) return false;
        ptr       += r;
        remaining -= static_cast<size_t>(r);
    }
    return true;
}

// Read one complete message from a socket.
// Fills `type`, resizes `payload`, and returns false on failure.
inline bool readMessage(int fd, MessageType& type, std::vector<uint8_t>& payload) {
    MessageHeader hdr{};
    if (!recvExact(fd, &hdr, sizeof(hdr))) return false;

    uint32_t raw_type = ntohl(hdr.type);
    uint32_t length   = ntohl(hdr.payload_length);

    // Sanity-check: max frame ~4 MB
    if (length > 4 * 1024 * 1024) return false;

    type = static_cast<MessageType>(raw_type);
    payload.resize(length);
    if (length > 0 && !recvExact(fd, payload.data(), length)) return false;
    return true;
}

// Send the full buffer over a socket, retrying on short writes.
inline bool sendAll(int fd, const void* data, size_t n) {
    const uint8_t* ptr  = static_cast<const uint8_t*>(data);
    size_t remaining    = n;
    while (remaining > 0) {
        ssize_t w = ::send(fd, ptr, remaining, 0);
        if (w <= 0) return false;
        ptr       += w;
        remaining -= static_cast<size_t>(w);
    }
    return true;
}
