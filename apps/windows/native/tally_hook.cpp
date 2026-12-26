#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <tlhelp32.h>
#include <algorithm>
#include <cstdio>
#include <cstdint>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace {

std::string WideToUtf8(const std::wstring& w) {
    if (w.empty()) return {};
    int needed = WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return {};
    std::string out(static_cast<size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), out.data(), needed, nullptr, nullptr);
    return out;
}

std::string JsonEscape(const std::string& input) {
    std::string out;
    out.reserve(input.size() + 16);
    for (unsigned char c : input) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out += static_cast<char>(c);
                }
                break;
        }
    }
    return out;
}

std::vector<int32_t> CollectAncestorPids(DWORD selfPid, int limit = 20) {
    std::vector<int32_t> ancestors;
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE) return ancestors;

    std::unordered_map<DWORD, DWORD> parentMap;
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof(entry);
    if (Process32FirstW(snap, &entry)) {
        do {
            parentMap[entry.th32ProcessID] = entry.th32ParentProcessID;
        } while (Process32NextW(snap, &entry));
    }
    CloseHandle(snap);

    std::unordered_set<DWORD> seen;
    seen.insert(selfPid);
    auto it = parentMap.find(selfPid);
    DWORD current = (it != parentMap.end()) ? it->second : 0;
    while (current > 4 && ancestors.size() < static_cast<size_t>(limit) && !seen.count(current)) {
        seen.insert(current);
        ancestors.push_back(static_cast<int32_t>(current));
        auto nextIt = parentMap.find(current);
        if (nextIt == parentMap.end()) break;
        current = nextIt->second;
    }
    return ancestors;
}

std::string ReadStdinBounded(size_t maxBytes = 65536) {
    HANDLE hIn = GetStdHandle(STD_INPUT_HANDLE);
    if (hIn == INVALID_HANDLE_VALUE || hIn == nullptr) return {};

    DWORD fileType = GetFileType(hIn);
    if (fileType != FILE_TYPE_PIPE && fileType != FILE_TYPE_DISK) return {};

    std::string out;
    char buf[4096];
    if (fileType == FILE_TYPE_PIPE) {
        DWORD avail = 0;
        if (!PeekNamedPipe(hIn, nullptr, 0, nullptr, &avail, nullptr) || avail == 0) {
            Sleep(25);
            if (!PeekNamedPipe(hIn, nullptr, 0, nullptr, &avail, nullptr) || avail == 0) {
                return {};
            }
        }
    }

    while (out.size() < maxBytes) {
        if (fileType == FILE_TYPE_PIPE) {
            DWORD avail = 0;
            if (!PeekNamedPipe(hIn, nullptr, 0, nullptr, &avail, nullptr) || avail == 0) break;
        }
        DWORD toRead = static_cast<DWORD>(std::min<size_t>(sizeof(buf), maxBytes - out.size()));
        DWORD readBytes = 0;
        if (!ReadFile(hIn, buf, toRead, &readBytes, nullptr) || readBytes == 0) break;
        out.append(buf, readBytes);
    }

    while (!out.empty() && (out.back() == '\r' || out.back() == '\n' || out.back() == ' ')) {
        out.pop_back();
    }
    return out;
}

std::string ReadEnvUtf8(const wchar_t* name) {
    wchar_t buf[512];
    DWORD len = GetEnvironmentVariableW(name, buf, static_cast<DWORD>(sizeof(buf) / sizeof(buf[0])));
    if (len == 0 || len >= sizeof(buf) / sizeof(buf[0])) return {};
    return WideToUtf8(std::wstring(buf, len));
}

std::string CollectEnvContextJson() {
    const wchar_t* keys[] = {
        L"TERM_PROGRAM",
        L"WT_SESSION",
        L"VSCODE_IPC_HOOK_CLI",
        L"VSCODE_PID",
    };
    std::string out;
    bool first = true;
    for (const wchar_t* key : keys) {
        std::string val = ReadEnvUtf8(key);
        if (val.empty()) continue;
        if (val.size() > 256) val.resize(256);
        if (!first) out += ",";
        first = false;
        out += "\"" + JsonEscape(WideToUtf8(key)) + "\":\"" + JsonEscape(val) + "\"";
    }
    return first ? std::string{} : ("{" + out + "}");
}

uint64_t UnixTimeMs() {
    FILETIME ft{};
    GetSystemTimeAsFileTime(&ft);
    ULARGE_INTEGER ui{};
    ui.LowPart = ft.dwLowDateTime;
    ui.HighPart = ft.dwHighDateTime;
    constexpr uint64_t EPOCH_DIFF = 116444736000000000ULL;
    return (ui.QuadPart > EPOCH_DIFF) ? (ui.QuadPart - EPOCH_DIFF) / 10000ULL : 0ULL;
}

std::wstring DefaultPipeName() {
    DWORD sessionId = 0;
    ProcessIdToSessionId(GetCurrentProcessId(), &sessionId);
    return L"\\\\.\\pipe\\DingPin.AgentHook." + std::to_wstring(sessionId);
}

void SendPipeLine(const std::wstring& pipeName, const std::string& ndjsonLine) {
    if (!WaitNamedPipeW(pipeName.c_str(), 250)) {
        if (GetLastError() != ERROR_FILE_NOT_FOUND) return;
        return;
    }
    HANDLE hPipe = CreateFileW(pipeName.c_str(), GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
    if (hPipe == INVALID_HANDLE_VALUE) return;

    std::string packet = ndjsonLine + "\n";
    DWORD written = 0;
    WriteFile(hPipe, packet.data(), static_cast<DWORD>(packet.size()), &written, nullptr);
    FlushFileBuffers(hPipe);
    CloseHandle(hPipe);
}

}  // namespace

int wmain(int argc, wchar_t* argv[]) {
    std::string agent = "custom";
    std::string event;
    std::string phase;
    std::string title;
    std::string message;
    std::string cwd;
    std::string positionalJson;
    std::wstring pipeName = DefaultPipeName();
    bool emitStdoutJson = false;

    for (int i = 1; i < argc; ++i) {
        std::wstring arg = argv[i];
        if (arg == L"emit") {
            if (event.empty()) event = "emit";
        } else if (arg == L"--agent" && i + 1 < argc) {
            agent = WideToUtf8(argv[++i]);
        } else if (arg == L"--event" && i + 1 < argc) {
            event = WideToUtf8(argv[++i]);
        } else if (arg == L"--phase" && i + 1 < argc) {
            phase = WideToUtf8(argv[++i]);
        } else if (arg == L"--title" && i + 1 < argc) {
            title = WideToUtf8(argv[++i]);
        } else if (arg == L"--message" && i + 1 < argc) {
            message = WideToUtf8(argv[++i]);
        } else if (arg == L"--cwd" && i + 1 < argc) {
            cwd = WideToUtf8(argv[++i]);
        } else if (arg == L"--pipe" && i + 1 < argc) {
            pipeName = argv[++i];
        } else if (arg == L"--json-stdout") {
            emitStdoutJson = true;
        } else if (arg.size() >= 2 && arg.front() == L'{' && arg.back() == L'}') {
            positionalJson = WideToUtf8(arg);
        }
    }

    std::string rawJson = ReadStdinBounded();
    if (rawJson.empty() && !positionalJson.empty()) {
        rawJson = positionalJson;
    }

    if (cwd.empty()) {
        wchar_t dirBuf[MAX_PATH];
        DWORD len = GetCurrentDirectoryW(MAX_PATH, dirBuf);
        if (len > 0 && len < MAX_PATH) {
            cwd = WideToUtf8(std::wstring(dirBuf, len));
        }
    }

    DWORD selfPid = GetCurrentProcessId();
    auto ancestors = CollectAncestorPids(selfPid);
    HWND consoleHwnd = GetConsoleWindow();
    std::string envJson = CollectEnvContextJson();

    std::string json = "{";
    json += "\"agent\":\"" + JsonEscape(agent) + "\"";
    json += ",\"event\":\"" + JsonEscape(event) + "\"";
    if (!rawJson.empty()) json += ",\"rawJSON\":\"" + JsonEscape(rawJson) + "\"";
    if (!title.empty()) json += ",\"title\":\"" + JsonEscape(title) + "\"";
    if (!message.empty()) json += ",\"message\":\"" + JsonEscape(message) + "\"";
    if (!phase.empty()) json += ",\"phase\":\"" + JsonEscape(phase) + "\"";
    if (!cwd.empty()) json += ",\"cwd\":\"" + JsonEscape(cwd) + "\"";
    json += ",\"pid\":" + std::to_string(static_cast<int32_t>(selfPid));
    json += ",\"ancestorPIDs\":[";
    for (size_t i = 0; i < ancestors.size(); ++i) {
        if (i > 0) json += ",";
        json += std::to_string(ancestors[i]);
    }
    json += "]";
    if (consoleHwnd != nullptr) {
        json += ",\"consoleHwnd\":" + std::to_string(reinterpret_cast<uintptr_t>(consoleHwnd));
    }
    if (!envJson.empty()) {
        json += ",\"envContext\":" + envJson;
    }
    json += ",\"timestampMs\":" + std::to_string(UnixTimeMs());
    json += "}";

    SendPipeLine(pipeName, json);

    if (emitStdoutJson) {
        std::printf("{}\n");
        std::fflush(stdout);
    }
    return 0;
}
