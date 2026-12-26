// Client side of the zword-server protocol (see ../PROTOCOL.md).
// Used by the TSF text service on Windows (named pipe) and by the protocol
// test on Linux (Unix socket). Header only, no exceptions, no STL across
// module boundaries.
#pragma once

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#endif

namespace zword {

enum class Op : uint8_t { Hello = 0, Key = 1, Select = 2, Reset = 3, Page = 4, SetAscii = 5, Save = 6 };

struct State {
    bool handled = false;
    bool composing = false;
    bool asciiMode = false;
    uint8_t highlight = 0;
    bool hasPrev = false;
    bool hasNext = false;
    uint16_t page = 0;
    uint32_t cursor = 0;  // bytes into preedit
    std::string commit;
    std::string preedit;
    std::vector<std::string> candidates;
};

class Client {
public:
    Client() = default;
    ~Client() { close(); }
    Client(const Client &) = delete;
    Client &operator=(const Client &) = delete;

#ifdef _WIN32
    // Connects to \\.\pipe\zword-<user>, starting `serverExe` if no server
    // is listening yet. Waits at most `timeoutMs` for each reply.
    bool connect(const wchar_t *pipeName, const wchar_t *serverExe, DWORD timeoutMs = 500) {
        close();
        timeout_ = timeoutMs;
        for (int attempt = 0; attempt < 2; attempt++) {
            pipe_ = CreateFileW(pipeName, GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING,
                                FILE_FLAG_OVERLAPPED, nullptr);
            if (pipe_ != INVALID_HANDLE_VALUE) break;
            DWORD err = GetLastError();
            if (err == ERROR_PIPE_BUSY) {
                if (!WaitNamedPipeW(pipeName, 2000)) return false;
                continue;
            }
            if (attempt == 0 && serverExe && startServer(serverExe)) {
                // Give the server time to load the dictionary.
                for (int i = 0; i < 30 && !WaitNamedPipeW(pipeName, 100); i++) Sleep(100);
                continue;
            }
            return false;
        }
        if (pipe_ == INVALID_HANDLE_VALUE) return false;
        event_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        State st;
        return request(Op::Hello, 1, 0, st);
    }

    bool connected() const { return pipe_ != INVALID_HANDLE_VALUE; }

    void close() {
        if (pipe_ != INVALID_HANDLE_VALUE) CloseHandle(pipe_);
        if (event_) CloseHandle(event_);
        pipe_ = INVALID_HANDLE_VALUE;
        event_ = nullptr;
    }
#else
    bool connectUnix(const char *path) {
        close();
        fd_ = ::socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd_ < 0) return false;
        sockaddr_un addr{};
        addr.sun_family = AF_UNIX;
        std::strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);
        if (::connect(fd_, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) != 0) {
            close();
            return false;
        }
        State st;
        return request(Op::Hello, 1, 0, st);
    }

    bool connected() const { return fd_ >= 0; }

    void close() {
        if (fd_ >= 0) ::close(fd_);
        fd_ = -1;
    }
#endif

    bool key(uint32_t key, uint32_t mods, State &out) { return request(Op::Key, key, mods, out); }
    bool select(uint32_t index, State &out) { return request(Op::Select, index, 0, out); }
    bool reset(State &out) { return request(Op::Reset, 0, 0, out); }
    bool page(int32_t dir, State &out) { return request(Op::Page, static_cast<uint32_t>(dir), 0, out); }
    bool setAscii(bool on, State &out) {
        uint8_t msg[2] = {static_cast<uint8_t>(Op::SetAscii), static_cast<uint8_t>(on ? 1 : 0)};
        return roundTrip(msg, sizeof(msg), out);
    }
    bool save(State &out) { return request(Op::Save, 0, 0, out); }

private:
    bool request(Op op, uint32_t a, uint32_t b, State &out) {
        uint8_t msg[9];
        msg[0] = static_cast<uint8_t>(op);
        put32(msg + 1, a);
        put32(msg + 5, b);
        size_t len = 9;
        if (op == Op::Reset || op == Op::Save) len = 1;
        if (op == Op::Hello || op == Op::Select || op == Op::Page) len = 5;
        return roundTrip(msg, len, out);
    }

    bool roundTrip(const uint8_t *msg, size_t len, State &out) {
        if (!connected()) return false;
        uint8_t hdr[4];
        put32(hdr, static_cast<uint32_t>(len));
        if (!writeAll(hdr, 4) || !writeAll(msg, len)) return fail();
        if (!readAll(hdr, 4)) return fail();
        uint32_t n = get32(hdr);
        if (n > 64 * 1024) return fail();
        buf_.resize(n);
        if (n && !readAll(buf_.data(), n)) return fail();
        return parse(buf_.data(), n, out) || fail();
    }

    bool fail() {
        close();
        return false;
    }

    static bool parse(const uint8_t *p, size_t n, State &st) {
        size_t off = 0;
        auto need = [&](size_t k) { return off + k <= n; };
        auto str = [&](std::string &s) {
            if (!need(4)) return false;
            uint32_t len = get32(p + off);
            off += 4;
            if (!need(len)) return false;
            s.assign(reinterpret_cast<const char *>(p + off), len);
            off += len;
            return true;
        };
        if (!need(12)) return false;
        st.handled = p[0] != 0;
        st.composing = p[1] != 0;
        st.asciiMode = p[2] != 0;
        st.highlight = p[3];
        st.hasPrev = p[4] != 0;
        st.hasNext = p[5] != 0;
        st.page = static_cast<uint16_t>(p[6] | (p[7] << 8));
        st.cursor = get32(p + 8);
        off = 12;
        if (!str(st.commit) || !str(st.preedit) || !need(1)) return false;
        uint8_t count = p[off++];
        st.candidates.resize(count);
        for (auto &c : st.candidates) {
            if (!str(c)) return false;
        }
        return true;
    }

    static void put32(uint8_t *p, uint32_t v) {
        p[0] = static_cast<uint8_t>(v);
        p[1] = static_cast<uint8_t>(v >> 8);
        p[2] = static_cast<uint8_t>(v >> 16);
        p[3] = static_cast<uint8_t>(v >> 24);
    }
    static uint32_t get32(const uint8_t *p) {
        return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
               (static_cast<uint32_t>(p[2]) << 16) | (static_cast<uint32_t>(p[3]) << 24);
    }

#ifdef _WIN32
    static bool startServer(const wchar_t *exe) {
        std::wstring cmd = L"\"";
        cmd += exe;
        cmd += L"\"";
        STARTUPINFOW si{};
        si.cb = sizeof(si);
        PROCESS_INFORMATION pi{};
        if (!CreateProcessW(exe, &cmd[0], nullptr, nullptr, FALSE, CREATE_NO_WINDOW | DETACHED_PROCESS, nullptr,
                            nullptr, &si, &pi))
            return false;
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
        return true;
    }

    // Overlapped I/O with a timeout, so a stuck server never freezes the
    // application: on timeout we disconnect and keys pass through.
    bool io(bool write, void *data, DWORD len, DWORD &done) {
        OVERLAPPED ov{};
        ov.hEvent = event_;
        ResetEvent(event_);
        BOOL ok = write ? WriteFile(pipe_, data, len, nullptr, &ov) : ReadFile(pipe_, data, len, nullptr, &ov);
        if (!ok && GetLastError() != ERROR_IO_PENDING) return false;
        if (WaitForSingleObject(event_, timeout_) != WAIT_OBJECT_0) {
            CancelIo(pipe_);
            GetOverlappedResult(pipe_, &ov, &done, TRUE);
            return false;
        }
        return GetOverlappedResult(pipe_, &ov, &done, FALSE) && done > 0;
    }
    bool writeAll(const uint8_t *p, size_t n) {
        while (n) {
            DWORD done = 0;
            if (!io(true, const_cast<uint8_t *>(p), static_cast<DWORD>(n), done)) return false;
            p += done;
            n -= done;
        }
        return true;
    }
    bool readAll(uint8_t *p, size_t n) {
        while (n) {
            DWORD done = 0;
            if (!io(false, p, static_cast<DWORD>(n), done)) return false;
            p += done;
            n -= done;
        }
        return true;
    }

    HANDLE pipe_ = INVALID_HANDLE_VALUE;
    HANDLE event_ = nullptr;
    DWORD timeout_ = 500;
#else
    bool writeAll(const uint8_t *p, size_t n) {
        while (n) {
            ssize_t k = ::write(fd_, p, n);
            if (k <= 0) return false;
            p += k;
            n -= static_cast<size_t>(k);
        }
        return true;
    }
    bool readAll(uint8_t *p, size_t n) {
        while (n) {
            ssize_t k = ::read(fd_, p, n);
            if (k <= 0) return false;
            p += k;
            n -= static_cast<size_t>(k);
        }
        return true;
    }
    int fd_ = -1;
#endif
    std::vector<uint8_t> buf_;
};

}  // namespace zword
