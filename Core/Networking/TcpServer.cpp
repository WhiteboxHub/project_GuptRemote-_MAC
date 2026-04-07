// Core/Networking/TcpServer.cpp
// ─────────────────────────────────────────────────────────────────────────────

#include "TcpServer.h"

#include <cerrno>
#include <cstring>
#include <iostream>


#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <unistd.h>


// ─── Ctor / Dtor ─────────────────────────────────────────────────────────────

TcpServer::TcpServer() = default;

TcpServer::~TcpServer() { stop(); }

// ─── start
// ────────────────────────────────────────────────────────────────────

bool TcpServer::start(uint16_t port) {
  m_listenFd = ::socket(AF_INET, SOCK_STREAM, 0);
  if (m_listenFd < 0) {
    std::cerr << "[TcpServer] socket() failed: " << strerror(errno) << "\n";
    return false;
  }

  // Allow port reuse immediately after restart
  int opt = 1;
  ::setsockopt(m_listenFd, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

  // Disable Nagle for lower latency
  ::setsockopt(m_listenFd, IPPROTO_TCP, TCP_NODELAY, &opt, sizeof(opt));

  struct sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_port = htons(port);
  addr.sin_addr.s_addr = INADDR_ANY;

  if (::bind(m_listenFd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) <
      0) {
    std::cerr << "[TcpServer] bind() failed: " << strerror(errno) << "\n";
    ::close(m_listenFd);
    m_listenFd = -1;
    return false;
  }

  if (::listen(m_listenFd, 1) < 0) {
    std::cerr << "[TcpServer] listen() failed: " << strerror(errno) << "\n";
    ::close(m_listenFd);
    m_listenFd = -1;
    return false;
  }

  m_running = true;
  m_acceptThread = std::thread(&TcpServer::acceptLoop, this);
  std::cout << "[TcpServer] Listening on port " << port << "\n";
  return true;
}

// ─── acceptLoop
// ───────────────────────────────────────────────────────────────

void TcpServer::acceptLoop() {
  while (m_running) {
    struct sockaddr_in clientAddr{};
    socklen_t len = sizeof(clientAddr);

    int fd =
        ::accept(m_listenFd, reinterpret_cast<sockaddr *>(&clientAddr), &len);
    if (fd < 0) {
      if (m_running) {
        std::cerr << "[TcpServer] accept() failed: " << strerror(errno) << "\n";
      }
      break;
    }

    // Disable Nagle on accepted socket too
    int opt = 1;
    ::setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &opt, sizeof(opt));

    std::cout << "[TcpServer] Client connected: "
              << inet_ntoa(clientAddr.sin_addr) << "\n";

    m_clientFd = fd;
    if (m_onConnected)
      m_onConnected(fd);

    // Start receive thread for this connection
    if (m_recvThread.joinable())
      m_recvThread.join();
    m_recvThread = std::thread(&TcpServer::receiveLoop, this, fd);
    m_recvThread.join(); // Block accept loop until client disconnects

    // After disconnect, reset and wait for a new connection
    m_clientFd = -1;
  }
}

// ─── receiveLoop
// ──────────────────────────────────────────────────────────────

void TcpServer::receiveLoop(int fd) {
  constexpr size_t BUF_SIZE = 65536;
  std::vector<uint8_t> buf(BUF_SIZE);

  while (m_running) {
    ssize_t n = ::recv(fd, buf.data(), BUF_SIZE, 0);
    if (n <= 0) {
      if (m_running) {
        std::cout << "[TcpServer] Client disconnected.\n";
      }
      break;
    }
    if (m_onData) {
      m_onData(fd, buf.data(), static_cast<size_t>(n));
    }
  }

  ::close(fd);
  if (m_onDisconnected)
    m_onDisconnected(fd);
}

// ─── sendToClient
// ─────────────────────────────────────────────────────────────

bool TcpServer::sendToClient(const uint8_t *data, size_t length) {
  int fd = m_clientFd.load();
  if (fd < 0)
    return false;

  const uint8_t *ptr = data;
  size_t remaining = length;
  while (remaining > 0) {
    ssize_t w = ::send(fd, ptr, remaining, 0);
    if (w <= 0) {
      std::cerr << "[TcpServer] send() failed: " << strerror(errno) << "\n";
      return false;
    }
    ptr += w;
    remaining -= static_cast<size_t>(w);
  }
  return true;
}

bool TcpServer::sendToClient(const std::vector<uint8_t> &data) {
  return sendToClient(data.data(), data.size());
}

// ─── disconnectClient ────────────────────────────────────────────────────────

void TcpServer::disconnectClient() {
  int fd = m_clientFd.exchange(-1);
  if (fd >= 0)
    ::shutdown(fd, SHUT_RDWR);
}

// ─── stop
// ─────────────────────────────────────────────────────────────────────

void TcpServer::stop() {
  m_running = false;
  disconnectClient();

  if (m_listenFd >= 0) {
    ::shutdown(m_listenFd, SHUT_RDWR);
    ::close(m_listenFd);
    m_listenFd = -1;
  }

  if (m_acceptThread.joinable())
    m_acceptThread.join();
  if (m_recvThread.joinable())
    m_recvThread.join();
}
