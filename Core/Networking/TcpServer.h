// Core/Networking/TcpServer.h
// ─────────────────────────────────────────────────────────────────────────────
// POSIX TCP server: listens on a port, accepts one client at a time,
// runs a dedicated receive thread, and exposes completion callbacks.
// ─────────────────────────────────────────────────────────────────────────────

#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <string>
#include <thread>
#include <vector>


class TcpServer {
public:
  // Callback signatures
  using ConnectedCb = std::function<void(int clientFd)>;
  using DataCb =
      std::function<void(int clientFd, const uint8_t *data, size_t length)>;
  using DisconnectedCb = std::function<void(int clientFd)>;

  TcpServer();
  ~TcpServer();

  // Disable copy
  TcpServer(const TcpServer &) = delete;
  TcpServer &operator=(const TcpServer &) = delete;

  // Register callbacks (must be set before start())
  void setOnConnected(ConnectedCb cb) { m_onConnected = std::move(cb); }
  void setOnDataReceived(DataCb cb) { m_onData = std::move(cb); }
  void setOnDisconnected(DisconnectedCb cb) {
    m_onDisconnected = std::move(cb);
  }

  // Bind and begin accepting.  Returns false if bind/listen fails.
  bool start(uint16_t port);

  // Send raw bytes to the current client. Thread-safe.
  bool sendToClient(const uint8_t *data, size_t length);
  bool sendToClient(const std::vector<uint8_t> &data);

  // Disconnect the current client (if any).
  void disconnectClient();

  // Stop server (closes listener + drops client).
  void stop();

  bool isClientConnected() const { return m_clientFd.load() != -1; }
  int clientFd() const { return m_clientFd.load(); }

private:
  void acceptLoop();
  void receiveLoop(int fd);

  int m_listenFd{-1};
  std::atomic<int> m_clientFd{-1};
  std::atomic<bool> m_running{false};

  std::thread m_acceptThread;
  std::thread m_recvThread;

  ConnectedCb m_onConnected;
  DataCb m_onData;
  DisconnectedCb m_onDisconnected;
};
