// Core/Networking/TcpClient.h
// ─────────────────────────────────────────────────────────────────────────────
// POSIX TCP client: connects to host:port, runs a receive thread,
// and exposes send/disconnect API.
// ─────────────────────────────────────────────────────────────────────────────

#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <string>
#include <thread>
#include <vector>


class TcpClient {
public:
  using DataCb = std::function<void(const uint8_t *data, size_t length)>;
  using DisconnectedCb = std::function<void()>;

  TcpClient();
  ~TcpClient();

  TcpClient(const TcpClient &) = delete;
  TcpClient &operator=(const TcpClient &) = delete;

  void setOnDataReceived(DataCb cb) { m_onData = std::move(cb); }
  void setOnDisconnected(DisconnectedCb cb) {
    m_onDisconnected = std::move(cb);
  }

  // Connect to host:port.  Returns true on success.
  bool connect(const std::string &host, uint16_t port);

  // Send raw bytes. Thread-safe.
  bool send(const uint8_t *data, size_t length);
  bool send(const std::vector<uint8_t> &data);

  void disconnect();

  bool isConnected() const { return m_connected.load(); }
  int fd() const { return m_fd.load(); }

private:
  void receiveLoop();

  std::atomic<int> m_fd{-1};
  std::atomic<bool> m_connected{false};
  std::thread m_recvThread;

  DataCb m_onData;
  DisconnectedCb m_onDisconnected;
};
