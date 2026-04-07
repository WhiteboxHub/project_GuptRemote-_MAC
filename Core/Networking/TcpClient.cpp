// Core/Networking/TcpClient.cpp
// ─────────────────────────────────────────────────────────────────────────────

#include "TcpClient.h"

#include <cerrno>
#include <cstring>
#include <iostream>


#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <unistd.h>


// ─── Ctor / Dtor ─────────────────────────────────────────────────────────────

TcpClient::TcpClient() = default;

TcpClient::~TcpClient() { disconnect(); }

// ─── connect
// ──────────────────────────────────────────────────────────────────

bool TcpClient::connect(const std::string &host, uint16_t port) {
  // Resolve hostname
  struct addrinfo hints{}, *res = nullptr;
  hints.ai_family = AF_INET;
  hints.ai_socktype = SOCK_STREAM;

  std::string portStr = std::to_string(port);
  if (::getaddrinfo(host.c_str(), portStr.c_str(), &hints, &res) != 0) {
    std::cerr << "[TcpClient] getaddrinfo() failed for host: " << host << "\n";
    return false;
  }

  int fd = ::socket(res->ai_family, res->ai_socktype, res->ai_protocol);
  if (fd < 0) {
    std::cerr << "[TcpClient] socket() failed: " << strerror(errno) << "\n";
    ::freeaddrinfo(res);
    return false;
  }

  // Disable Nagle for low latency
  int opt = 1;
  ::setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &opt, sizeof(opt));

  if (::connect(fd, res->ai_addr, res->ai_addrlen) < 0) {
    std::cerr << "[TcpClient] connect() failed: " << strerror(errno) << "\n";
    ::close(fd);
    ::freeaddrinfo(res);
    return false;
  }
  ::freeaddrinfo(res);

  m_fd = fd;
  m_connected = true;
  std::cout << "[TcpClient] Connected to " << host << ":" << port << "\n";

  m_recvThread = std::thread(&TcpClient::receiveLoop, this);
  return true;
}

// ─── receiveLoop
// ──────────────────────────────────────────────────────────────

void TcpClient::receiveLoop() {
  constexpr size_t BUF_SIZE = 65536;
  std::vector<uint8_t> buf(BUF_SIZE);

  while (m_connected) {
    int fd = m_fd.load();
    if (fd < 0)
      break;

    ssize_t n = ::recv(fd, buf.data(), BUF_SIZE, 0);
    if (n <= 0) {
      if (m_connected) {
        std::cout << "[TcpClient] Disconnected from server.\n";
      }
      break;
    }
    if (m_onData) {
      m_onData(buf.data(), static_cast<size_t>(n));
    }
  }

  m_connected = false;
  if (m_onDisconnected)
    m_onDisconnected();
}

// ─── send
// ─────────────────────────────────────────────────────────────────────

bool TcpClient::send(const uint8_t *data, size_t length) {
  int fd = m_fd.load();
  if (fd < 0 || !m_connected)
    return false;

  const uint8_t *ptr = data;
  size_t remaining = length;
  while (remaining > 0) {
    ssize_t w = ::send(fd, ptr, remaining, 0);
    if (w <= 0) {
      std::cerr << "[TcpClient] send() failed: " << strerror(errno) << "\n";
      return false;
    }
    ptr += w;
    remaining -= static_cast<size_t>(w);
  }
  return true;
}

bool TcpClient::send(const std::vector<uint8_t> &data) {
  return send(data.data(), data.size());
}

// ─── disconnect
// ───────────────────────────────────────────────────────────────

void TcpClient::disconnect() {
  m_connected = false;
  int fd = m_fd.exchange(-1);
  if (fd >= 0) {
    ::shutdown(fd, SHUT_RDWR);
    ::close(fd);
  }
  if (m_recvThread.joinable())
    m_recvThread.join();
}
