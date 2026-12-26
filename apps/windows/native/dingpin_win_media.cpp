#include "dingpin_win_media.h"

#ifdef _WIN32

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include <windows.h>
#include <dwmapi.h>
#include <dxgi1_2.h>
#if defined(__has_include) && __has_include(<dxgi1_6.h>)
  #include <dxgi1_6.h>
  #define DP_HAS_DXGI_1_6 1
#else
  #define DP_HAS_DXGI_1_6 0
#endif
#include <d3d11.h>
#if defined(__has_include)
  #if __has_include(<d3d11_4.h>)
    #include <d3d11_4.h>
    #define DP_HAS_D3D11_MULTITHREAD 1
  #else
    #include <d3d10.h>
    #define DP_HAS_D3D11_MULTITHREAD 0
  #endif
  #if __has_include(<windows.graphics.capture.interop.h>) && __has_include(<windows.graphics.capture.h>) && __has_include(<windows.graphics.directx.direct3d11.interop.h>) && __has_include(<roapi.h>) && __has_include(<winstring.h>)
    #include <roapi.h>
    #include <winstring.h>
    #include <windows.graphics.capture.h>
    #include <windows.graphics.capture.interop.h>
    #include <windows.graphics.directx.direct3d11.interop.h>
    #define DP_HAS_WGC_HEADERS 1
  #else
    #define DP_HAS_WGC_HEADERS 0
  #endif
#else
  #include <d3d10.h>
  #define DP_HAS_D3D11_MULTITHREAD 0
  #define DP_HAS_WGC_HEADERS 0
#endif
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <Mferror.h>
#include <icodecapi.h>
#include <codecapi.h>
#include <mmdeviceapi.h>
#include <audioclient.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstring>
#include <cwchar>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace {

/// Switches thread desktop to the currently active input desktop (including Winlogon Lock Screen & UAC Secure Desktop)
/// and restores the caller's original thread desktop cleanly on scope exit.
struct InputDesktopGuard {
    HDESK origDesk = nullptr;
    HDESK inputDesk = nullptr;
    bool switched = false;

    InputDesktopGuard() {
        origDesk = GetThreadDesktop(GetCurrentThreadId());
        inputDesk = OpenInputDesktop(0, FALSE, MAXIMUM_ALLOWED);
        if (inputDesk != nullptr && inputDesk != origDesk) {
            if (SetThreadDesktop(inputDesk)) {
                switched = true;
            }
        }
    }

    ~InputDesktopGuard() {
        if (switched && origDesk != nullptr) {
            SetThreadDesktop(origDesk);
        }
        if (inputDesk != nullptr) {
            CloseDesktop(inputDesk);
        }
    }

    InputDesktopGuard(const InputDesktopGuard&) = delete;
    InputDesktopGuard& operator=(const InputDesktopGuard&) = delete;
};

std::mutex g_scrollRemainderMutex;
float g_scrollRemainderX = 0.0f;
float g_scrollRemainderY = 0.0f;
uint64_t g_lastScrollWarpHwnd = 0;
float g_lastScrollWarpNx = -1.0f;
float g_lastScrollWarpNy = -1.0f;
ULONGLONG g_lastScrollWarpTickMs = 0;

} // namespace

#ifndef PW_RENDERFULLCONTENT
#define PW_RENDERFULLCONTENT 0x00000002
#endif

namespace {

std::string WideToUtf8(const std::wstring& w) {
    if (w.empty()) return {};
    int len = WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr);
    if (len <= 0) return {};
    std::string out(static_cast<size_t>(len), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), out.data(), len, nullptr, nullptr);
    return out;
}

std::wstring Utf8ToWide(const char* s) {
    if (!s || !*s) return {};
    int len = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    if (len <= 1) return {};
    std::wstring out(static_cast<size_t>(len - 1), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s, -1, out.data(), len - 1);
    return out;
}

std::string EscapeJson(const std::string& src) {
    std::string out;
    out.reserve(src.size() + 8);
    for (unsigned char c : src) {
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
                snprintf(buf, sizeof(buf), "\\u%04x", c);
                out += buf;
            } else {
                out.push_back(static_cast<char>(c));
            }
            break;
        }
    }
    return out;
}

std::atomic<uint64_t> g_exactFrameSeq{1};

inline uint64_t NextExactFrameSeq() {
    uint64_t v = g_exactFrameSeq.fetch_add(1, std::memory_order_relaxed);
    return v == 0 ? g_exactFrameSeq.fetch_add(1, std::memory_order_relaxed) : v;
}

// Exact full-frame BGRA RGB comparison (OpenUU 22cd55e0): compares every pixel's RGB bytes while
// ignoring the alpha byte so even a single blinking terminal cursor pixel triggers an immediate update.
bool FramesEqualRgb(const uint8_t* a, const uint8_t* b, int width, int height) {
    const size_t pixelCount = static_cast<size_t>(width) * static_cast<size_t>(height);
    const uint32_t* pa = reinterpret_cast<const uint32_t*>(a);
    const uint32_t* pb = reinterpret_cast<const uint32_t*>(b);
    for (size_t i = 0; i < pixelCount; ++i) {
        if (((pa[i] ^ pb[i]) & 0x00FFFFFFu) != 0) {
            return false;
        }
    }
    return true;
}

struct GdiScratchSlot {
    HDC memDc = nullptr;
    HBITMAP dib = nullptr;
    HGDIOBJ oldObj = nullptr;
    void* dibBits = nullptr;
    int width = 0;
    int height = 0;
    uint64_t lastUsedSeq = 0;
    ULONGLONG lastUseMs = 0;
    std::vector<uint8_t> prevBgra;
    uint64_t prevHash = 0;
    bool hasPrevFrame = false;

    void ReleaseUnlocked() {
        if (memDc && oldObj) {
            SelectObject(memDc, oldObj);
            oldObj = nullptr;
        }
        if (dib) {
            DeleteObject(dib);
            dib = nullptr;
        }
        if (memDc) {
            DeleteDC(memDc);
            memDc = nullptr;
        }
        dibBits = nullptr;
        width = 0;
        height = 0;
        lastUsedSeq = 0;
        prevBgra.clear();
        prevHash = 0;
        hasPrevFrame = false;
    }

    ~GdiScratchSlot() {
        ReleaseUnlocked();
    }

    bool AllocateUnlocked(HDC srcDc, int w, int h) {
        ReleaseUnlocked();

        HDC dc = CreateCompatibleDC(srcDc);
        if (!dc) return false;

        BITMAPINFO bmi{};
        bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = w;
        bmi.bmiHeader.biHeight = -h; // Top-down BGRA
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = BI_RGB;

        void* bits = nullptr;
        HBITMAP bmp = CreateDIBSection(dc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
        if (!bmp || !bits) {
            if (bmp) DeleteObject(bmp);
            DeleteDC(dc);
            return false;
        }

        oldObj = SelectObject(dc, bmp);
        memDc = dc;
        dib = bmp;
        dibBits = bits;
        width = w;
        height = h;
        return true;
    }
};

struct GdiScratchPool {
    static constexpr size_t kSlotCount = 4;
    std::mutex mutex;
    GdiScratchSlot slots[kSlotCount];
    uint64_t useSeq = 0;

    GdiScratchSlot* AcquireUnlocked(HDC srcDc, int w, int h) {
        GdiScratchSlot* emptySlot = nullptr;
        GdiScratchSlot* lruSlot = &slots[0];
        for (size_t i = 0; i < kSlotCount; ++i) {
            auto& s = slots[i];
            if (s.memDc && s.dib && s.dibBits && s.width == w && s.height == h) {
                s.lastUseMs = GetTickCount64();
                s.lastUsedSeq = ++useSeq;
                return &s;
            }
            if (!emptySlot && !s.memDc) {
                emptySlot = &s;
            }
            if (s.lastUsedSeq < lruSlot->lastUsedSeq) {
                lruSlot = &s;
            }
        }
        GdiScratchSlot* target = emptySlot ? emptySlot : lruSlot;
        if (!target->AllocateUnlocked(srcDc, w, h)) {
            return nullptr;
        }
        target->lastUseMs = GetTickCount64();
        target->lastUsedSeq = ++useSeq;
        return target;
    }
};

GdiScratchPool g_gdiPool;

float QueryDisplaySdrWhiteNits(const WCHAR* gdiDeviceName) {
#ifdef DISPLAYCONFIG_DEVICE_INFO_GET_SDR_WHITE_LEVEL
    if (!gdiDeviceName || gdiDeviceName[0] == L'\0') {
        return 240.0f;
    }
    UINT32 pathCount = 0;
    UINT32 modeCount = 0;
    if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &pathCount, &modeCount) != ERROR_SUCCESS ||
        pathCount == 0) {
        return 240.0f;
    }
    std::vector<DISPLAYCONFIG_PATH_INFO> paths(pathCount);
    std::vector<DISPLAYCONFIG_MODE_INFO> modes(modeCount);
    if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &pathCount, paths.data(), &modeCount, modes.data(), nullptr) != ERROR_SUCCESS) {
        return 240.0f;
    }
    for (UINT32 i = 0; i < pathCount; ++i) {
        DISPLAYCONFIG_SOURCE_DEVICE_NAME srcName{};
        srcName.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
        srcName.header.size = sizeof(srcName);
        srcName.header.adapterId = paths[i].sourceInfo.adapterId;
        srcName.header.id = paths[i].sourceInfo.id;
        if (DisplayConfigGetDeviceInfo(&srcName.header) != ERROR_SUCCESS) {
            continue;
        }
        if (std::wcscmp(srcName.viewGdiDeviceName, gdiDeviceName) != 0) {
            continue;
        }
        DISPLAYCONFIG_SDR_WHITE_LEVEL level{};
        level.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SDR_WHITE_LEVEL;
        level.header.size = sizeof(level);
        level.header.adapterId = paths[i].targetInfo.adapterId;
        level.header.id = paths[i].targetInfo.id;
        if (DisplayConfigGetDeviceInfo(&level.header) == ERROR_SUCCESS && level.SDRWhiteLevel > 0) {
            const float nits = (static_cast<float>(level.SDRWhiteLevel) * 80.0f) / 1000.0f;
            return std::clamp(nits, 80.0f, 480.0f);
        }
        break;
    }
#else
    (void)gdiDeviceName;
#endif
    return 240.0f;
}

inline float HalfToFloat(uint16_t h) {
    const uint32_t sign = static_cast<uint32_t>(h & 0x8000u) << 16;
    uint32_t exp = (h >> 10) & 0x1Fu;
    uint32_t mant = h & 0x03FFu;
    uint32_t bits = 0;
    if (exp == 0) {
        if (mant == 0) {
            bits = sign;
        } else {
            exp = 1;
            while ((mant & 0x0400u) == 0) {
                mant <<= 1;
                --exp;
            }
            mant &= 0x03FFu;
            bits = sign | ((exp + 112u) << 23) | (mant << 13);
        }
    } else if (exp == 31u) {
        // Clamp Inf/NaN to 0 so HDR conversion never propagates invalid values.
        return 0.0f;
    } else {
        bits = sign | ((exp + 112u) << 23) | (mant << 13);
    }
    float out = 0.0f;
    std::memcpy(&out, &bits, sizeof(out));
    return out;
}

inline uint8_t LinearToSrgbByte(float linear) {
    static const uint8_t* kLut = []() -> const uint8_t* {
        static uint8_t table[4096];
        for (int i = 0; i < 4096; ++i) {
            float x = static_cast<float>(i) / 4095.0f;
            // Preserve SDR [0, 0.85] faithfully while gently rolling off HDR highlights.
            if (x > 0.85f) {
                const float excess = x - 0.85f;
                x = 0.85f + (0.15f * excess) / (excess + 0.15f);
            }
            const float srgb = (x <= 0.0031308f)
                ? (12.92f * x)
                : (1.055f * std::pow(x, 1.0f / 2.4f) - 0.055f);
            table[i] = static_cast<uint8_t>(std::clamp(std::lround(srgb * 255.0f), 0L, 255L));
        }
        return table;
    }();
    if (!std::isfinite(linear) || linear <= 0.0f) {
        return 0;
    }
    if (linear > 0.85f) {
        const float excess = linear - 0.85f;
        const float mapped = 0.85f + (0.15f * excess) / (excess + 0.15f);
        const float srgb = (mapped <= 0.0031308f)
            ? (12.92f * mapped)
            : (1.055f * std::pow(mapped, 1.0f / 2.4f) - 0.055f);
        return static_cast<uint8_t>(std::clamp(std::lround(srgb * 255.0f), 0L, 255L));
    }
    const int idx = std::clamp(static_cast<int>(linear * 4095.0f + 0.5f), 0, 4095);
    return kLut[idx];
}

inline float Pq10BitToLinearNits(uint32_t code10) {
    static const float* kLut = []() -> const float* {
        static float table[1024];
        constexpr float m1 = 2610.0f / 16384.0f;
        constexpr float m2 = (2523.0f / 4096.0f) * 128.0f;
        constexpr float c1 = 3424.0f / 4096.0f;
        constexpr float c2 = (2413.0f / 4096.0f) * 32.0f;
        constexpr float c3 = (2392.0f / 4096.0f) * 32.0f;
        for (uint32_t i = 0; i < 1024; ++i) {
            const float n = static_cast<float>(i) / 1023.0f;
            const float p = std::pow(n, 1.0f / m2);
            const float num = std::max(p - c1, 0.0f);
            const float den = std::max(c2 - c3 * p, 1e-6f);
            table[i] = 10000.0f * std::pow(num / den, 1.0f / m1);
        }
        return table;
    }();
    return kLut[code10 & 0x3FFu];
}

inline bool IsSupportedCaptureFormat(DXGI_FORMAT fmt) {
    switch (fmt) {
    case DXGI_FORMAT_B8G8R8A8_UNORM:
    case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
    case DXGI_FORMAT_R8G8B8A8_UNORM:
    case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB:
    case DXGI_FORMAT_R16G16B16A16_FLOAT:
    case DXGI_FORMAT_R10G10B10A2_UNORM:
        return true;
    default:
        return false;
    }
}

void ConvertMappedFrameToBgra(
    const uint8_t* src,
    UINT rowPitch,
    int width,
    int height,
    DXGI_FORMAT fmt,
    bool isPqHdr10,
    float sdrWhiteNits,
    uint8_t* dstBgra
) {
    const size_t dstRowBytes = static_cast<size_t>(width) * 4;
    if (fmt == DXGI_FORMAT_B8G8R8A8_UNORM || fmt == DXGI_FORMAT_B8G8R8A8_UNORM_SRGB) {
        if (rowPitch == dstRowBytes) {
            std::memcpy(dstBgra, src, dstRowBytes * static_cast<size_t>(height));
        } else {
            for (int y = 0; y < height; ++y) {
                std::memcpy(dstBgra + static_cast<size_t>(y) * dstRowBytes, src + static_cast<size_t>(y) * rowPitch, dstRowBytes);
            }
        }
        return;
    }

    if (fmt == DXGI_FORMAT_R8G8B8A8_UNORM || fmt == DXGI_FORMAT_R8G8B8A8_UNORM_SRGB) {
        for (int y = 0; y < height; ++y) {
            const uint8_t* sr = src + static_cast<size_t>(y) * rowPitch;
            uint8_t* dr = dstBgra + static_cast<size_t>(y) * dstRowBytes;
            for (int x = 0; x < width; ++x) {
                dr[x * 4 + 0] = sr[x * 4 + 2];
                dr[x * 4 + 1] = sr[x * 4 + 1];
                dr[x * 4 + 2] = sr[x * 4 + 0];
                dr[x * 4 + 3] = 255;
            }
        }
        return;
    }

    const float safeWhite = std::clamp(sdrWhiteNits, 80.0f, 480.0f);
    if (fmt == DXGI_FORMAT_R16G16B16A16_FLOAT) {
        // scRGB linear: 1.0 corresponds to 80 nits.
        const float invSdrScale = 80.0f / safeWhite;
        for (int y = 0; y < height; ++y) {
            const uint16_t* sr = reinterpret_cast<const uint16_t*>(src + static_cast<size_t>(y) * rowPitch);
            uint8_t* dr = dstBgra + static_cast<size_t>(y) * dstRowBytes;
            for (int x = 0; x < width; ++x) {
                const float r = HalfToFloat(sr[x * 4 + 0]) * invSdrScale;
                const float g = HalfToFloat(sr[x * 4 + 1]) * invSdrScale;
                const float b = HalfToFloat(sr[x * 4 + 2]) * invSdrScale;
                dr[x * 4 + 0] = LinearToSrgbByte(b);
                dr[x * 4 + 1] = LinearToSrgbByte(g);
                dr[x * 4 + 2] = LinearToSrgbByte(r);
                dr[x * 4 + 3] = 255;
            }
        }
        return;
    }

    if (fmt == DXGI_FORMAT_R10G10B10A2_UNORM) {
        const float invWhiteNits = 1.0f / safeWhite;
        for (int y = 0; y < height; ++y) {
            const uint32_t* sr = reinterpret_cast<const uint32_t*>(src + static_cast<size_t>(y) * rowPitch);
            uint8_t* dr = dstBgra + static_cast<size_t>(y) * dstRowBytes;
            for (int x = 0; x < width; ++x) {
                const uint32_t px = sr[x];
                const uint32_t r10 = px & 0x3FFu;
                const uint32_t g10 = (px >> 10) & 0x3FFu;
                const uint32_t b10 = (px >> 20) & 0x3FFu;
                if (isPqHdr10) {
                    dr[x * 4 + 0] = LinearToSrgbByte(Pq10BitToLinearNits(b10) * invWhiteNits);
                    dr[x * 4 + 1] = LinearToSrgbByte(Pq10BitToLinearNits(g10) * invWhiteNits);
                    dr[x * 4 + 2] = LinearToSrgbByte(Pq10BitToLinearNits(r10) * invWhiteNits);
                } else {
                    dr[x * 4 + 0] = static_cast<uint8_t>(b10 >> 2);
                    dr[x * 4 + 1] = static_cast<uint8_t>(g10 >> 2);
                    dr[x * 4 + 2] = static_cast<uint8_t>(r10 >> 2);
                }
                dr[x * 4 + 3] = 255;
            }
        }
    }
}

struct DxgiDesktopDuplicator {
    std::mutex mutex;
    ID3D11Device* device = nullptr;
    ID3D11DeviceContext* context = nullptr;
    IDXGIOutputDuplication* duplication = nullptr;
    ID3D11Texture2D* stagingTex = nullptr;
    DXGI_FORMAT stagingFormat = DXGI_FORMAT_UNKNOWN;
    bool isHdrOutput = false;
    bool isPqHdr10 = false;
    float sdrWhiteNits = 240.0f;
    int width = 0;
    int height = 0;
    ULONGLONG lastUseMs = 0;
    std::vector<uint8_t> cachedBgra;
    std::vector<uint8_t> scratchBgra;
    uint64_t cachedHash = 0;
    bool hasCachedFrame = false;
    ULONGLONG lastInitFailureTickMs = 0;

    void ResetUnlocked() {
        if (stagingTex) {
            stagingTex->Release();
            stagingTex = nullptr;
        }
        if (duplication) {
            duplication->Release();
            duplication = nullptr;
        }
        if (context) {
            context->Release();
            context = nullptr;
        }
        if (device) {
            device->Release();
            device = nullptr;
        }
        stagingFormat = DXGI_FORMAT_UNKNOWN;
        isHdrOutput = false;
        isPqHdr10 = false;
        sdrWhiteNits = 240.0f;
        width = 0;
        height = 0;
        hasCachedFrame = false;
        cachedHash = 0;
        cachedBgra.clear();
        scratchBgra.clear();
    }

    bool EnsureStagingTextureUnlocked(UINT w, UINT h, DXGI_FORMAT fmt) {
        if (stagingTex && stagingFormat == fmt && width == static_cast<int>(w) && height == static_cast<int>(h)) {
            return true;
        }
        if (stagingTex) {
            stagingTex->Release();
            stagingTex = nullptr;
            stagingFormat = DXGI_FORMAT_UNKNOWN;
        }
        if (!device || w == 0 || h == 0 || !IsSupportedCaptureFormat(fmt)) {
            return false;
        }
        D3D11_TEXTURE2D_DESC texDesc{};
        texDesc.Width = w;
        texDesc.Height = h;
        texDesc.MipLevels = 1;
        texDesc.ArraySize = 1;
        texDesc.Format = fmt;
        texDesc.SampleDesc.Count = 1;
        texDesc.Usage = D3D11_USAGE_STAGING;
        texDesc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        if (FAILED(device->CreateTexture2D(&texDesc, nullptr, &stagingTex)) || !stagingTex) {
            stagingTex = nullptr;
            return false;
        }
        stagingFormat = fmt;
        return true;
    }

    ~DxgiDesktopDuplicator() {
        ResetUnlocked();
    }

    bool EnsureInitializedUnlocked(int expectedMaxBytes) {
        if (duplication && stagingTex && device && context && width > 0 && height > 0) {
            return true;
        }
        const ULONGLONG now = GetTickCount64();
        if (lastInitFailureTickMs != 0 && (now - lastInitFailureTickMs) < 3000ULL) {
            return false;
        }
        ResetUnlocked();

        // Output 0 on the default GPU is not necessarily the primary monitor
        // (especially on hybrid laptops and USB docks). Duplicate on its owning GPU.
        const auto primary = MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
        IDXGIFactory1* factory = nullptr;
        HRESULT hr = CreateDXGIFactory1(IID_PPV_ARGS(&factory));
        if (SUCCEEDED(hr) && factory) {
            for (UINT i = 0; !duplication; ++i) {
                IDXGIAdapter1* adapter = nullptr;
                if (FAILED(factory->EnumAdapters1(i, &adapter))) break;
                for (UINT j = 0; ; ++j) {
                    IDXGIOutput* output = nullptr;
                    if (FAILED(adapter->EnumOutputs(j, &output))) break;
                    DXGI_OUTPUT_DESC desc{};
                    const bool matched = SUCCEEDED(output->GetDesc(&desc)) &&
                        desc.AttachedToDesktop && desc.Monitor == primary;
                    if (!matched) {
                        output->Release();
                        continue;
                    }
                    bool localPqHdr10 = false;
                    bool localHdr = false;
                    float localSdrWhite = 240.0f;
#if DP_HAS_DXGI_1_6
                    IDXGIOutput6* output6 = nullptr;
                    if (SUCCEEDED(output->QueryInterface(IID_PPV_ARGS(&output6))) && output6) {
                        DXGI_OUTPUT_DESC1 desc1{};
                        if (SUCCEEDED(output6->GetDesc1(&desc1))) {
                            localPqHdr10 = (desc1.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020);
                            localHdr = localPqHdr10 || (desc1.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709);
                            if (localHdr) {
                                localSdrWhite = QueryDisplaySdrWhiteNits(desc.DeviceName);
                            }
                        }
                        output6->Release();
                    }
                    IDXGIOutput5* output5 = nullptr;
                    if (FAILED(output->QueryInterface(IID_PPV_ARGS(&output5)))) {
                        output5 = nullptr;
                    }
#endif
                    IDXGIOutput1* output1 = nullptr;
                    hr = output->QueryInterface(IID_PPV_ARGS(&output1));
                    output->Release();
                    if (!output1) {
#if DP_HAS_DXGI_1_6
                        if (output5) output5->Release();
#endif
                        break;
                    }
                    hr = D3D11CreateDevice(adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                        D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
                        &device, nullptr, &context);
                    if (SUCCEEDED(hr)) {
#if DP_HAS_DXGI_1_6
                        if (output5) {
                            static const DXGI_FORMAT kHdrFormats[] = {
                                DXGI_FORMAT_R16G16B16A16_FLOAT,
                                DXGI_FORMAT_R10G10B10A2_UNORM,
                                DXGI_FORMAT_B8G8R8A8_UNORM,
                            };
                            static const DXGI_FORMAT kSdrFormats[] = {
                                DXGI_FORMAT_B8G8R8A8_UNORM,
                            };
                            const DXGI_FORMAT* fmts = localHdr ? kHdrFormats : kSdrFormats;
                            const UINT fmtCount = localHdr ? 3u : 1u;
                            hr = output5->DuplicateOutput1(device, 0, fmtCount, fmts, &duplication);
                        } else {
                            hr = E_NOINTERFACE;
                        }
                        if (FAILED(hr) || !duplication) {
                            if (duplication) {
                                duplication->Release();
                                duplication = nullptr;
                            }
                            hr = output1->DuplicateOutput(device, &duplication);
                        }
#else
                        hr = output1->DuplicateOutput(device, &duplication);
#endif
                    }
#if DP_HAS_DXGI_1_6
                    if (output5) output5->Release();
#endif
                    output1->Release();
                    if (SUCCEEDED(hr) && duplication) {
                        isPqHdr10 = localPqHdr10;
                        isHdrOutput = localHdr;
                        sdrWhiteNits = localSdrWhite;
                    } else {
                        ResetUnlocked();
                    }
                    break;
                }
                adapter->Release();
            }
            factory->Release();
        }

        if (FAILED(hr) || !duplication) {
            lastInitFailureTickMs = now;
            ResetUnlocked();
            return false;
        }

        DXGI_OUTDUPL_DESC duplDesc{};
        duplication->GetDesc(&duplDesc);
        if (duplDesc.Rotation != DXGI_MODE_ROTATION_IDENTITY &&
            duplDesc.Rotation != DXGI_MODE_ROTATION_UNSPECIFIED) {
            lastInitFailureTickMs = now;
            ResetUnlocked();
            return false;
        }

        const int w = static_cast<int>(duplDesc.ModeDesc.Width);
        const int h = static_cast<int>(duplDesc.ModeDesc.Height);
        const int64_t needed = static_cast<int64_t>(w) * static_cast<int64_t>(h) * 4;
        if (w <= 0 || h <= 0 || needed <= 0 || needed > expectedMaxBytes) {
            lastInitFailureTickMs = now;
            ResetUnlocked();
            return false;
        }

        const DXGI_FORMAT initialFmt = IsSupportedCaptureFormat(duplDesc.ModeDesc.Format)
            ? duplDesc.ModeDesc.Format
            : DXGI_FORMAT_B8G8R8A8_UNORM;
        if (!EnsureStagingTextureUnlocked(static_cast<UINT>(w), static_cast<UINT>(h), initialFmt)) {
            lastInitFailureTickMs = now;
            ResetUnlocked();
            return false;
        }

        width = w;
        height = h;
        cachedBgra.resize(static_cast<size_t>(needed));
        scratchBgra.resize(static_cast<size_t>(needed));
        hasCachedFrame = false;
        cachedHash = 0;
        lastInitFailureTickMs = 0;
        return true;
    }

    int Capture(uint8_t* outBgra, int maxBytes, int* outW, int* outH, uint64_t* outHash) {
        std::lock_guard<std::mutex> lock(mutex);
        lastUseMs = GetTickCount64();
        if (!EnsureInitializedUnlocked(maxBytes)) {
            return -10;
        }

        const int64_t needed = static_cast<int64_t>(width) * static_cast<int64_t>(height) * 4;
        if (needed <= 0 || needed > maxBytes) {
            return -2;
        }

        IDXGIResource* desktopRes = nullptr;
        DXGI_OUTDUPL_FRAME_INFO frameInfo{};
        HRESULT hr = duplication->AcquireNextFrame(16, &frameInfo, &desktopRes);

        if (hr == DXGI_ERROR_WAIT_TIMEOUT) {
            if (hasCachedFrame && cachedBgra.size() == static_cast<size_t>(needed)) {
                *outW = width;
                *outH = height;
                if (outHash && *outHash == cachedHash && cachedHash != 0) {
                    return DP_CAPTURE_UNCHANGED;
                }
                std::memcpy(outBgra, cachedBgra.data(), static_cast<size_t>(needed));
                if (outHash) *outHash = cachedHash;
                return 0;
            }
            return -11;
        }

        if (hr == DXGI_ERROR_ACCESS_LOST || hr == DXGI_ERROR_INVALID_CALL) {
            if (desktopRes) desktopRes->Release();
            ResetUnlocked();
            return -12;
        }

        if (FAILED(hr) || !desktopRes) {
            if (desktopRes) desktopRes->Release();
            return -13;
        }

        if (frameInfo.LastPresentTime.QuadPart == 0 && frameInfo.AccumulatedFrames == 0 && hasCachedFrame) {
            duplication->ReleaseFrame();
            desktopRes->Release();
            *outW = width;
            *outH = height;
            if (outHash && *outHash == cachedHash && cachedHash != 0) {
                return DP_CAPTURE_UNCHANGED;
            }
            std::memcpy(outBgra, cachedBgra.data(), static_cast<size_t>(needed));
            if (outHash) *outHash = cachedHash;
            return 0;
        }

        ID3D11Texture2D* frameTex = nullptr;
        HRESULT qiHr = desktopRes->QueryInterface(IID_PPV_ARGS(&frameTex));
        if (FAILED(qiHr) || !frameTex) {
            if (frameTex) frameTex->Release();
            duplication->ReleaseFrame();
            desktopRes->Release();
            return -14;
        }

        D3D11_TEXTURE2D_DESC frameDesc{};
        frameTex->GetDesc(&frameDesc);
        if (!IsSupportedCaptureFormat(frameDesc.Format) ||
            static_cast<int>(frameDesc.Width) != width ||
            static_cast<int>(frameDesc.Height) != height) {
            frameTex->Release();
            duplication->ReleaseFrame();
            desktopRes->Release();
            ResetUnlocked();
            return -14;
        }

        if (!EnsureStagingTextureUnlocked(frameDesc.Width, frameDesc.Height, frameDesc.Format)) {
            frameTex->Release();
            duplication->ReleaseFrame();
            desktopRes->Release();
            return -14;
        }

        context->CopyResource(stagingTex, frameTex);
        frameTex->Release();
        duplication->ReleaseFrame();
        desktopRes->Release();

        D3D11_MAPPED_SUBRESOURCE mapped{};
        hr = context->Map(stagingTex, 0, D3D11_MAP_READ, 0, &mapped);
        if (FAILED(hr) || !mapped.pData) {
            return -15;
        }

        if (scratchBgra.size() != static_cast<size_t>(needed)) {
            scratchBgra.resize(static_cast<size_t>(needed));
        }
        ConvertMappedFrameToBgra(
            static_cast<const uint8_t*>(mapped.pData),
            mapped.RowPitch,
            width,
            height,
            stagingFormat,
            isPqHdr10,
            sdrWhiteNits,
            scratchBgra.data()
        );
        context->Unmap(stagingTex, 0);

        const bool unchanged = hasCachedFrame
            && cachedBgra.size() == scratchBgra.size()
            && FramesEqualRgb(scratchBgra.data(), cachedBgra.data(), width, height);
        if (unchanged) {
            *outW = width;
            *outH = height;
            if (outHash && *outHash == cachedHash && cachedHash != 0) {
                return DP_CAPTURE_UNCHANGED;
            }
            std::memcpy(outBgra, cachedBgra.data(), static_cast<size_t>(needed));
            if (outHash) *outHash = cachedHash;
            return 0;
        }

        cachedBgra.swap(scratchBgra);
        cachedHash = NextExactFrameSeq();
        hasCachedFrame = true;
        std::memcpy(outBgra, cachedBgra.data(), static_cast<size_t>(needed));
        *outW = width;
        *outH = height;
        if (outHash) *outHash = cachedHash;
        return 0;
    }

    void Reset() {
        std::lock_guard<std::mutex> lock(mutex);
        ResetUnlocked();
    }
};

DxgiDesktopDuplicator g_dxgiDuplicator;

#if DP_HAS_WGC_HEADERS
struct WgcWindowCaptureCache {
    using PFN_RoInitialize = HRESULT(WINAPI*)(RO_INIT_TYPE);
    using PFN_RoGetActivationFactory = HRESULT(WINAPI*)(HSTRING, REFIID, void**);
    using PFN_WindowsCreateStringReference = HRESULT(WINAPI*)(PCWSTR, UINT32, HSTRING_HEADER*, HSTRING*);
    using PFN_CreateDirect3D11DeviceFromDXGIDevice = HRESULT(WINAPI*)(IDXGIDevice*, IInspectable**);

    std::mutex mutex;
    bool apisResolved = false;
    bool apisAvailable = false;
    HMODULE combaseMod = nullptr;
    HMODULE d3d11Mod = nullptr;
    PFN_RoInitialize pRoInitialize = nullptr;
    PFN_RoGetActivationFactory pRoGetActivationFactory = nullptr;
    PFN_WindowsCreateStringReference pWindowsCreateStringReference = nullptr;
    PFN_CreateDirect3D11DeviceFromDXGIDevice pCreateDirect3DDevice = nullptr;

    ID3D11Device* d3dDevice = nullptr;
    ID3D11DeviceContext* d3dContext = nullptr;
    ABI::Windows::Graphics::DirectX::Direct3D11::IDirect3DDevice* winrtDevice = nullptr;
    IGraphicsCaptureItemInterop* itemInterop = nullptr;
    ABI::Windows::Graphics::Capture::IDirect3D11CaptureFramePoolStatics2* framePoolStatics2 = nullptr;

    HWND activeHwnd = nullptr;
    int width = 0;
    int height = 0;
    ABI::Windows::Graphics::Capture::IGraphicsCaptureItem* captureItem = nullptr;
    ABI::Windows::Graphics::Capture::IDirect3D11CaptureFramePool* framePool = nullptr;
    ABI::Windows::Graphics::Capture::IGraphicsCaptureSession* captureSession = nullptr;
    ID3D11Texture2D* stagingTex = nullptr;
    ULONGLONG lastUseMs = 0;
    std::vector<uint8_t> cachedBgra;
    std::vector<uint8_t> scratchBgra;
    uint64_t cachedHash = 0;
    bool hasCachedFrame = false;
    ULONGLONG lastFailureTickMs = 0;

    static void SafeCloseWinRt(IUnknown* unk) {
        if (!unk) return;
        ABI::Windows::Foundation::IClosable* closable = nullptr;
        if (SUCCEEDED(unk->QueryInterface(__uuidof(ABI::Windows::Foundation::IClosable), reinterpret_cast<void**>(&closable))) && closable) {
            closable->Close();
            closable->Release();
        }
    }

    void ReleaseSessionUnlocked() {
        if (stagingTex) {
            stagingTex->Release();
            stagingTex = nullptr;
        }
        if (captureSession) {
            SafeCloseWinRt(captureSession);
            captureSession->Release();
            captureSession = nullptr;
        }
        if (framePool) {
            SafeCloseWinRt(framePool);
            framePool->Release();
            framePool = nullptr;
        }
        if (captureItem) {
            captureItem->Release();
            captureItem = nullptr;
        }
        activeHwnd = nullptr;
        width = 0;
        height = 0;
        hasCachedFrame = false;
        cachedHash = 0;
        cachedBgra.clear();
    }

    void ReleaseAllUnlocked() {
        ReleaseSessionUnlocked();
        if (framePoolStatics2) {
            framePoolStatics2->Release();
            framePoolStatics2 = nullptr;
        }
        if (itemInterop) {
            itemInterop->Release();
            itemInterop = nullptr;
        }
        if (winrtDevice) {
            winrtDevice->Release();
            winrtDevice = nullptr;
        }
        if (d3dContext) {
            d3dContext->Release();
            d3dContext = nullptr;
        }
        if (d3dDevice) {
            d3dDevice->Release();
            d3dDevice = nullptr;
        }
    }

    ~WgcWindowCaptureCache() {
        ReleaseAllUnlocked();
    }

    bool EnsureFactoryUnlocked() {
        if (!apisResolved) {
            apisResolved = true;
            combaseMod = LoadLibraryW(L"combase.dll");
            d3d11Mod = LoadLibraryW(L"d3d11.dll");
            if (combaseMod && d3d11Mod) {
                pRoInitialize = reinterpret_cast<PFN_RoInitialize>(GetProcAddress(combaseMod, "RoInitialize"));
                pRoGetActivationFactory = reinterpret_cast<PFN_RoGetActivationFactory>(GetProcAddress(combaseMod, "RoGetActivationFactory"));
                pWindowsCreateStringReference = reinterpret_cast<PFN_WindowsCreateStringReference>(GetProcAddress(combaseMod, "WindowsCreateStringReference"));
                pCreateDirect3DDevice = reinterpret_cast<PFN_CreateDirect3D11DeviceFromDXGIDevice>(GetProcAddress(d3d11Mod, "CreateDirect3D11DeviceFromDXGIDevice"));
                apisAvailable = (pRoInitialize && pRoGetActivationFactory && pWindowsCreateStringReference && pCreateDirect3DDevice);
            }
        }
        if (!apisAvailable) return false;
        if (d3dDevice && d3dContext && winrtDevice && itemInterop && framePoolStatics2) {
            return true;
        }
        const ULONGLONG now = GetTickCount64();
        if (lastFailureTickMs != 0 && (now - lastFailureTickMs) < 5000ULL) {
            return false;
        }
        ReleaseAllUnlocked();

        HRESULT hr = pRoInitialize(RO_INIT_MULTITHREADED);
        if (FAILED(hr) && hr != RPC_E_CHANGED_MODE && hr != S_FALSE) {
            lastFailureTickMs = now;
            return false;
        }

        D3D_FEATURE_LEVEL fl{};
        hr = D3D11CreateDevice(
            nullptr,
            D3D_DRIVER_TYPE_HARDWARE,
            nullptr,
            D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            nullptr,
            0,
            D3D11_SDK_VERSION,
            &d3dDevice,
            &fl,
            &d3dContext
        );
        if (FAILED(hr) || !d3dDevice || !d3dContext) {
            lastFailureTickMs = now;
            ReleaseAllUnlocked();
            return false;
        }

        IDXGIDevice* dxgiDev = nullptr;
        IInspectable* winrtInsp = nullptr;
        if (SUCCEEDED(d3dDevice->QueryInterface(IID_PPV_ARGS(&dxgiDev))) && dxgiDev) {
            hr = pCreateDirect3DDevice(dxgiDev, &winrtInsp);
            dxgiDev->Release();
        } else {
            hr = E_FAIL;
        }
        if (SUCCEEDED(hr) && winrtInsp) {
            hr = winrtInsp->QueryInterface(
                __uuidof(ABI::Windows::Graphics::DirectX::Direct3D11::IDirect3DDevice),
                reinterpret_cast<void**>(&winrtDevice)
            );
            winrtInsp->Release();
        }
        if (FAILED(hr) || !winrtDevice) {
            lastFailureTickMs = now;
            ReleaseAllUnlocked();
            return false;
        }

        HSTRING_HEADER itemHdr{};
        HSTRING itemStr = nullptr;
        constexpr WCHAR kItemClass[] = L"Windows.Graphics.Capture.GraphicsCaptureItem";
        if (SUCCEEDED(pWindowsCreateStringReference(kItemClass, static_cast<UINT32>((sizeof(kItemClass) / sizeof(WCHAR)) - 1), &itemHdr, &itemStr))) {
            pRoGetActivationFactory(itemStr, __uuidof(IGraphicsCaptureItemInterop), reinterpret_cast<void**>(&itemInterop));
        }

        HSTRING_HEADER poolHdr{};
        HSTRING poolStr = nullptr;
        constexpr WCHAR kPoolClass[] = L"Windows.Graphics.Capture.Direct3D11CaptureFramePool";
        if (SUCCEEDED(pWindowsCreateStringReference(kPoolClass, static_cast<UINT32>((sizeof(kPoolClass) / sizeof(WCHAR)) - 1), &poolHdr, &poolStr))) {
            pRoGetActivationFactory(
                poolStr,
                __uuidof(ABI::Windows::Graphics::Capture::IDirect3D11CaptureFramePoolStatics2),
                reinterpret_cast<void**>(&framePoolStatics2)
            );
        }

        if (!itemInterop || !framePoolStatics2) {
            lastFailureTickMs = now;
            ReleaseAllUnlocked();
            return false;
        }
        return true;
    }

    int CaptureWindow(HWND hwnd, int targetW, int targetH, uint8_t* outBgra, int maxBytes, uint64_t* outHash) {
        if (!hwnd || targetW <= 0 || targetH <= 0) return -1;
        const int64_t needed = static_cast<int64_t>(targetW) * static_cast<int64_t>(targetH) * 4;
        if (needed <= 0 || needed > maxBytes) return -2;

        std::lock_guard<std::mutex> lock(mutex);
        lastUseMs = GetTickCount64();
        if (!EnsureFactoryUnlocked()) {
            return -10;
        }

        if (!captureSession || !framePool || !stagingTex || activeHwnd != hwnd || width != targetW || height != targetH) {
            ReleaseSessionUnlocked();
            HRESULT hr = itemInterop->CreateForWindow(
                hwnd,
                __uuidof(ABI::Windows::Graphics::Capture::IGraphicsCaptureItem),
                reinterpret_cast<void**>(&captureItem)
            );
            if (FAILED(hr) || !captureItem) {
                ReleaseSessionUnlocked();
                return -11;
            }

            ABI::Windows::Graphics::SizeInt32 poolSize{targetW, targetH};
            hr = framePoolStatics2->CreateFreeThreaded(
                winrtDevice,
                ABI::Windows::Graphics::DirectX::DirectXPixelFormat_B8G8R8A8UIntNormalized,
                2,
                poolSize,
                &framePool
            );
            if (FAILED(hr) || !framePool) {
                ReleaseSessionUnlocked();
                return -12;
            }

            hr = framePool->CreateCaptureSession(captureItem, &captureSession);
            if (FAILED(hr) || !captureSession) {
                ReleaseSessionUnlocked();
                return -13;
            }

            ABI::Windows::Graphics::Capture::IGraphicsCaptureSession2* session2 = nullptr;
            if (SUCCEEDED(captureSession->QueryInterface(
                    __uuidof(ABI::Windows::Graphics::Capture::IGraphicsCaptureSession2),
                    reinterpret_cast<void**>(&session2))) && session2) {
                session2->put_IsCursorCaptureEnabled(static_cast<boolean>(0));
                session2->Release();
            }
#ifdef __ABI_Windows_Graphics_Capture_IGraphicsCaptureSession3_INTERFACE_DEFINED__
            ABI::Windows::Graphics::Capture::IGraphicsCaptureSession3* session3 = nullptr;
            if (SUCCEEDED(captureSession->QueryInterface(
                    __uuidof(ABI::Windows::Graphics::Capture::IGraphicsCaptureSession3),
                    reinterpret_cast<void**>(&session3))) && session3) {
                session3->put_IsBorderRequired(static_cast<boolean>(0));
                session3->Release();
            }
#endif

            D3D11_TEXTURE2D_DESC stDesc{};
            stDesc.Width = static_cast<UINT>(targetW);
            stDesc.Height = static_cast<UINT>(targetH);
            stDesc.MipLevels = 1;
            stDesc.ArraySize = 1;
            stDesc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
            stDesc.SampleDesc.Count = 1;
            stDesc.Usage = D3D11_USAGE_STAGING;
            stDesc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            hr = d3dDevice->CreateTexture2D(&stDesc, nullptr, &stagingTex);
            if (FAILED(hr) || !stagingTex) {
                ReleaseSessionUnlocked();
                return -14;
            }

            hr = captureSession->StartCapture();
            if (FAILED(hr)) {
                ReleaseSessionUnlocked();
                return -15;
            }

            activeHwnd = hwnd;
            width = targetW;
            height = targetH;
            cachedBgra.resize(static_cast<size_t>(needed));
        }

        // Drain to the latest composed frame available in the pool.
        ABI::Windows::Graphics::Capture::IDirect3D11CaptureFrame* latestFrame = nullptr;
        while (true) {
            ABI::Windows::Graphics::Capture::IDirect3D11CaptureFrame* nextFrame = nullptr;
            if (FAILED(framePool->TryGetNextFrame(&nextFrame)) || !nextFrame) {
                break;
            }
            if (latestFrame) {
                SafeCloseWinRt(latestFrame);
                latestFrame->Release();
            }
            latestFrame = nextFrame;
        }

        if (!latestFrame) {
            if (hasCachedFrame && cachedBgra.size() == static_cast<size_t>(needed)) {
                if (outHash && *outHash == cachedHash && cachedHash != 0) {
                    return DP_CAPTURE_UNCHANGED;
                }
                std::memcpy(outBgra, cachedBgra.data(), static_cast<size_t>(needed));
                if (outHash) *outHash = cachedHash;
                return 0;
            }
            return -16;
        }

        ABI::Windows::Graphics::DirectX::Direct3D11::IDirect3DSurface* surface = nullptr;
        HRESULT hr = latestFrame->get_Surface(&surface);
        ID3D11Texture2D* frameTex = nullptr;
        if (SUCCEEDED(hr) && surface) {
            Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess* access = nullptr;
            if (SUCCEEDED(surface->QueryInterface(
                    __uuidof(Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess),
                    reinterpret_cast<void**>(&access))) && access) {
                access->GetInterface(__uuidof(ID3D11Texture2D), reinterpret_cast<void**>(&frameTex));
                access->Release();
            }
            surface->Release();
        }
        SafeCloseWinRt(latestFrame);
        latestFrame->Release();

        if (!frameTex) {
            return -17;
        }

        D3D11_TEXTURE2D_DESC frameDesc{};
        frameTex->GetDesc(&frameDesc);
        if (static_cast<int>(frameDesc.Width) != targetW || static_cast<int>(frameDesc.Height) != targetH) {
            frameTex->Release();
            ReleaseSessionUnlocked();
            return -18;
        }

        d3dContext->CopyResource(stagingTex, frameTex);
        frameTex->Release();

        D3D11_MAPPED_SUBRESOURCE mapped{};
        hr = d3dContext->Map(stagingTex, 0, D3D11_MAP_READ, 0, &mapped);
        if (FAILED(hr) || !mapped.pData) {
            return -19;
        }

        if (scratchBgra.size() != static_cast<size_t>(needed)) {
            scratchBgra.resize(static_cast<size_t>(needed));
        }
        const size_t rowBytes = static_cast<size_t>(targetW) * 4;
        if (mapped.RowPitch == rowBytes) {
            std::memcpy(scratchBgra.data(), mapped.pData, static_cast<size_t>(needed));
        } else {
            const uint8_t* srcRow = static_cast<const uint8_t*>(mapped.pData);
            uint8_t* dstRow = scratchBgra.data();
            for (int y = 0; y < targetH; ++y) {
                std::memcpy(dstRow, srcRow, rowBytes);
                srcRow += mapped.RowPitch;
                dstRow += rowBytes;
            }
        }
        d3dContext->Unmap(stagingTex, 0);

        const bool unchanged = hasCachedFrame
            && cachedBgra.size() == scratchBgra.size()
            && FramesEqualRgb(scratchBgra.data(), cachedBgra.data(), targetW, targetH);
        if (unchanged) {
            if (outHash && *outHash == cachedHash && cachedHash != 0) {
                return DP_CAPTURE_UNCHANGED;
            }
            std::memcpy(outBgra, cachedBgra.data(), static_cast<size_t>(needed));
            if (outHash) *outHash = cachedHash;
            return 0;
        }

        cachedBgra.swap(scratchBgra);
        cachedHash = NextExactFrameSeq();
        hasCachedFrame = true;
        std::memcpy(outBgra, cachedBgra.data(), static_cast<size_t>(needed));
        if (outHash) *outHash = cachedHash;
        return 0;
    }
};

WgcWindowCaptureCache g_wgcWindowCapture;
#endif


int CaptureHdcToBgra(HDC srcDc, int width, int height, uint8_t* outBgra, int maxBytes, bool usePrintWindow, HWND hwnd, uint64_t* outHash) {
    if (width <= 0 || height <= 0) return -1;
    const int64_t needed = static_cast<int64_t>(width) * static_cast<int64_t>(height) * 4;
    if (needed > maxBytes || needed <= 0) return -2;

    std::lock_guard<std::mutex> lock(g_gdiPool.mutex);
    GdiScratchSlot* slot = g_gdiPool.AcquireUnlocked(srcDc, width, height);
    if (!slot) {
        return -4;
    }

    const auto capture = [&]() {
        if (usePrintWindow) {
            // Keep single-window capture scoped to the target, including when WGC is unavailable.
            return hwnd && (PrintWindow(hwnd, slot->memDc, PW_RENDERFULLCONTENT) ||
                            PrintWindow(hwnd, slot->memDc, 0));
        }
        return BitBlt(slot->memDc, 0, 0, width, height, srcDc, 0, 0, SRCCOPY | CAPTUREBLT) != FALSE;
    };

    bool ok = capture();
    if (!ok && slot->AllocateUnlocked(srcDc, width, height)) {
        // Recreate scratch surface once if display mode or session change invalidated the cached DIB.
        ok = capture();
    }

    if (!ok || !slot->dibBits) {
        return -5;
    }

    const auto* curBits = static_cast<const uint8_t*>(slot->dibBits);
    const bool unchanged = slot->hasPrevFrame
        && slot->prevBgra.size() == static_cast<size_t>(needed)
        && FramesEqualRgb(curBits, slot->prevBgra.data(), width, height);
    if (unchanged) {
        if (outHash && *outHash == slot->prevHash && slot->prevHash != 0) {
            return DP_CAPTURE_UNCHANGED;
        }
        std::memcpy(outBgra, slot->prevBgra.data(), static_cast<size_t>(needed));
        if (outHash) *outHash = slot->prevHash;
        return 0;
    }

    if (slot->prevBgra.size() != static_cast<size_t>(needed)) {
        slot->prevBgra.resize(static_cast<size_t>(needed));
    }
    std::memcpy(slot->prevBgra.data(), curBits, static_cast<size_t>(needed));
    slot->prevHash = NextExactFrameSeq();
    slot->hasPrevFrame = true;
    if (outHash) {
        *outHash = slot->prevHash;
    }

    std::memcpy(outBgra, curBits, static_cast<size_t>(needed));
    return 0;
}

uint16_t MapCrossPlatformKeyCodeToVk(uint32_t code) {
    switch (code) {
    case 0: return 'A';
    case 1: return 'S';
    case 2: return 'D';
    case 3: return 'F';
    case 4: return 'H';
    case 5: return 'G';
    case 6: return 'Z';
    case 7: return 'X';
    case 8: return 'C';
    case 9: return 'V';
    case 11: return 'B';
    case 12: return 'Q';
    case 13: return 'W';
    case 14: return 'E';
    case 15: return 'R';
    case 16: return 'Y';
    case 17: return 'T';
    case 18: return '1';
    case 19: return '2';
    case 20: return '3';
    case 21: return '4';
    case 22: return '6';
    case 23: return '5';
    case 24: return VK_OEM_PLUS;
    case 25: return '9';
    case 26: return '7';
    case 27: return VK_OEM_MINUS;
    case 28: return '8';
    case 29: return '0';
    case 30: return VK_OEM_6;
    case 31: return 'O';
    case 32: return 'U';
    case 33: return VK_OEM_4;
    case 34: return 'I';
    case 35: return 'P';
    case 36: return VK_RETURN;
    case 37: return 'L';
    case 38: return 'J';
    case 39: return VK_OEM_7;
    case 40: return 'K';
    case 41: return VK_OEM_1;
    case 42: return VK_OEM_5;
    case 43: return VK_OEM_COMMA;
    case 44: return VK_OEM_2;
    case 45: return 'N';
    case 46: return 'M';
    case 47: return VK_OEM_PERIOD;
    case 48: return VK_TAB;
    case 49: return VK_SPACE;
    case 50: return VK_OEM_3;
    case 51: return VK_BACK;
    case 53: return VK_ESCAPE;
    case 76: return VK_RETURN;
    case 96: return VK_F5;
    case 97: return VK_F6;
    case 98: return VK_F7;
    case 99: return VK_F3;
    case 100: return VK_F8;
    case 101: return VK_F9;
    case 103: return VK_F11;
    case 109: return VK_F10;
    case 111: return VK_F12;
    case 115: return VK_HOME;
    case 116: return VK_PRIOR;
    case 117: return VK_DELETE;
    case 118: return VK_F4;
    case 119: return VK_END;
    case 120: return VK_F2;
    case 121: return VK_NEXT;
    case 122: return VK_F1;
    case 123: return VK_LEFT;
    case 124: return VK_RIGHT;
    case 125: return VK_DOWN;
    case 126: return VK_UP;
    default: return static_cast<uint16_t>(code & 0xFF);
    }
}

void SendModifierKey(uint16_t vk, bool keyUp) {
    INPUT inp{};
    inp.type = INPUT_KEYBOARD;
    inp.ki.wVk = vk;
    inp.ki.dwFlags = keyUp ? KEYEVENTF_KEYUP : 0;
    SendInput(1, &inp, sizeof(INPUT));
}

static inline uint8_t ClampU8(int v) {
    return static_cast<uint8_t>(v < 0 ? 0 : (v > 255 ? 255 : v));
}

void BgraToNv12(const uint8_t* bgra, int w, int h, int srcStrideBytes, uint8_t* nv12) {
    const int evenW = w & ~1;
    const int evenH = h & ~1;
    uint8_t* yPlane = nv12;
    uint8_t* uvPlane = nv12 + static_cast<size_t>(evenW) * static_cast<size_t>(evenH);

    for (int j = 0; j < evenH; j += 2) {
        const uint8_t* row0 = bgra + static_cast<size_t>(j) * static_cast<size_t>(srcStrideBytes);
        const uint8_t* row1 = row0 + srcStrideBytes;
        uint8_t* yRow0 = yPlane + static_cast<size_t>(j) * static_cast<size_t>(evenW);
        uint8_t* yRow1 = yRow0 + evenW;
        uint8_t* uvRow = uvPlane + static_cast<size_t>(j >> 1) * static_cast<size_t>(evenW);

        for (int i = 0; i < evenW; i += 2) {
            const uint8_t* p00 = row0 + static_cast<size_t>(i) * 4;
            const uint8_t* p01 = p00 + 4;
            const uint8_t* p10 = row1 + static_cast<size_t>(i) * 4;
            const uint8_t* p11 = p10 + 4;

            const int b00 = p00[0], g00 = p00[1], r00 = p00[2];
            const int b01 = p01[0], g01 = p01[1], r01 = p01[2];
            const int b10 = p10[0], g10 = p10[1], r10 = p10[2];
            const int b11 = p11[0], g11 = p11[1], r11 = p11[2];

            yRow0[i + 0] = ClampU8(((66 * r00 + 129 * g00 + 25 * b00 + 128) >> 8) + 16);
            yRow0[i + 1] = ClampU8(((66 * r01 + 129 * g01 + 25 * b01 + 128) >> 8) + 16);
            yRow1[i + 0] = ClampU8(((66 * r10 + 129 * g10 + 25 * b10 + 128) >> 8) + 16);
            yRow1[i + 1] = ClampU8(((66 * r11 + 129 * g11 + 25 * b11 + 128) >> 8) + 16);

            const int rAvg = (r00 + r01 + r10 + r11 + 2) >> 2;
            const int gAvg = (g00 + g01 + g10 + g11 + 2) >> 2;
            const int bAvg = (b00 + b01 + b10 + b11 + 2) >> 2;

            const int u = ((-38 * rAvg - 74 * gAvg + 112 * bAvg + 128) >> 8) + 128;
            const int v = ((112 * rAvg - 94 * gAvg - 18 * bAvg + 128) >> 8) + 128;
            uvRow[i + 0] = ClampU8(u);
            uvRow[i + 1] = ClampU8(v);
        }
    }
}

struct EnumWindowsState {
    DWORD selfPid = GetCurrentProcessId();
    std::ostringstream ss;
    bool first = true;
};

BOOL CALLBACK EnumTopWindowsProc(HWND hwnd, LPARAM lParam) {
    auto* st = reinterpret_cast<EnumWindowsState*>(lParam);
    if (!IsWindowVisible(hwnd) || IsIconic(hwnd)) return TRUE;

    BOOL cloaked = FALSE;
    if (SUCCEEDED(DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) && cloaked) {
        return TRUE;
    }

    RECT rc{};
    if (!GetWindowRect(hwnd, &rc)) return TRUE;
    if ((rc.right - rc.left) < 80 || (rc.bottom - rc.top) < 60) return TRUE;

    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    if (pid == 0 || pid == st->selfPid) return TRUE;

    int titleLen = GetWindowTextLengthW(hwnd);
    if (titleLen <= 0) return TRUE;
    std::wstring wTitle(static_cast<size_t>(titleLen + 1), L'\0');
    GetWindowTextW(hwnd, wTitle.data(), titleLen + 1);
    wTitle.resize(wcslen(wTitle.c_str()));
    if (wTitle.empty()) return TRUE;

    std::wstring procName = L"Application";
    HANDLE hProc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (hProc) {
        wchar_t exePath[MAX_PATH]{};
        DWORD cap = MAX_PATH;
        if (QueryFullProcessImageNameW(hProc, 0, exePath, &cap)) {
            std::wstring full(exePath, cap);
            size_t slash = full.find_last_of(L"\\/");
            std::wstring file = (slash != std::wstring::npos) ? full.substr(slash + 1) : full;
            size_t dot = file.find_last_of(L'.');
            procName = (dot != std::wstring::npos) ? file.substr(0, dot) : file;
        }
        CloseHandle(hProc);
    }

    std::string utfTitle = EscapeJson(WideToUtf8(wTitle));
    std::string utfProc = EscapeJson(WideToUtf8(procName));

    if (!st->first) st->ss << ",";
    st->first = false;
    st->ss << "{\"window_id\":" << static_cast<uint64_t>(reinterpret_cast<uintptr_t>(hwnd))
           << ",\"bundle_id\":\"" << utfProc << "\""
           << ",\"app_name\":\"" << utfProc << "\""
           << ",\"title\":\"" << utfTitle << "\"}";
    return TRUE;
}

std::atomic<bool> g_audioRunning{false};
std::thread g_audioThread;

void AudioLoopbackWorker(dp_win_audio_callback_t cb, void* ctx) {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    IMMDeviceEnumerator* pEnum = nullptr;
    IMMDevice* pDevice = nullptr;
    IAudioClient* pClient = nullptr;
    IAudioCaptureClient* pCapture = nullptr;
    WAVEFORMATEX* pMixFmt = nullptr;

    HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&pEnum));
    if (SUCCEEDED(hr) && pEnum) {
        hr = pEnum->GetDefaultAudioEndpoint(eRender, eConsole, &pDevice);
    }
    if (SUCCEEDED(hr) && pDevice) {
        hr = pDevice->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&pClient));
    }
    if (SUCCEEDED(hr) && pClient) {
        hr = pClient->GetMixFormat(&pMixFmt);
    }
    if (SUCCEEDED(hr) && pClient && pMixFmt) {
        hr = pClient->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK, 200000, 0, pMixFmt, nullptr);
    }
    if (SUCCEEDED(hr) && pClient) {
        hr = pClient->GetService(IID_PPV_ARGS(&pCapture));
    }
    if (SUCCEEDED(hr) && pClient && pCapture && pMixFmt) {
        pClient->Start();
        const int inChannels = (std::max)(1, static_cast<int>(pMixFmt->nChannels));
        const uint32_t sampleRate = pMixFmt->nSamplesPerSec;
        const bool isFloat = (pMixFmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) ||
            (pMixFmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
             reinterpret_cast<WAVEFORMATEXTENSIBLE*>(pMixFmt)->SubFormat == KSDATAFORMAT_SUBTYPE_IEEE_FLOAT);

        std::vector<int16_t> pcmBuf;
        uint64_t ptsUs = 0;

        while (g_audioRunning.load()) {
            Sleep(10);
            UINT32 packetLen = 0;
            while (SUCCEEDED(pCapture->GetNextPacketSize(&packetLen)) && packetLen > 0) {
                BYTE* pData = nullptr;
                UINT32 numFrames = 0;
                DWORD flags = 0;
                if (FAILED(pCapture->GetBuffer(&pData, &numFrames, &flags, nullptr, nullptr))) {
                    break;
                }
                if (numFrames > 0) {
                    const uint8_t outChannels = static_cast<uint8_t>((std::min)(2, inChannels));
                    pcmBuf.resize(static_cast<size_t>(numFrames) * outChannels);
                    if (flags & AUDCLNT_BUFFERFLAGS_SILENT) {
                        std::fill(pcmBuf.begin(), pcmBuf.end(), int16_t(0));
                    } else if (isFloat && pData) {
                        const float* fPtr = reinterpret_cast<const float*>(pData);
                        for (UINT32 f = 0; f < numFrames; ++f) {
                            for (int c = 0; c < outChannels; ++c) {
                                float v = (std::clamp)(fPtr[f * inChannels + c], -1.0f, 1.0f);
                                pcmBuf[f * outChannels + c] = static_cast<int16_t>(v * 32767.0f);
                            }
                        }
                    } else if (pMixFmt->wBitsPerSample == 16 && pData) {
                        const int16_t* sPtr = reinterpret_cast<const int16_t*>(pData);
                        for (UINT32 f = 0; f < numFrames; ++f) {
                            for (int c = 0; c < outChannels; ++c) {
                                pcmBuf[f * outChannels + c] = sPtr[f * inChannels + c];
                            }
                        }
                    } else {
                        std::fill(pcmBuf.begin(), pcmBuf.end(), int16_t(0));
                    }

                    if (cb) {
                        cb(
                            ctx,
                            outChannels,
                            sampleRate,
                            ptsUs,
                            reinterpret_cast<const uint8_t*>(pcmBuf.data()),
                            static_cast<int32_t>(pcmBuf.size() * sizeof(int16_t))
                        );
                    }
                    ptsUs += (static_cast<uint64_t>(numFrames) * 1000000ULL) / (std::max)(8000U, sampleRate);
                }
                pCapture->ReleaseBuffer(numFrames);
            }
        }
        pClient->Stop();
    }

    if (pMixFmt) CoTaskMemFree(pMixFmt);
    if (pCapture) pCapture->Release();
    if (pClient) pClient->Release();
    if (pDevice) pDevice->Release();
    if (pEnum) pEnum->Release();
    CoUninitialize();
}

} // namespace

class DpMfAsyncCallback;

struct DpWinEncoder {
    int width = 0;
    int height = 0;
    int fps = 30;
    IMFTransform* mft = nullptr;
    ICodecAPI* codecApi = nullptr;
    IMFMediaEventGenerator* eventGen = nullptr;
    DpMfAsyncCallback* asyncCb = nullptr;
    bool asyncCallbackArmed = false;
    bool isAsync = false;
    bool isHardware = false;
    std::atomic<bool> stopping{false};
    std::mutex eventMutex;
    std::condition_variable eventCv;
    int pendingNeedInput = 0;
    int pendingHaveOutput = 0;
    bool mfStarted = false;

    // Optional D3D11 GPU upload + VideoProcessor BGRA->NV12 + DXGI surface MFT path.
    bool useGpuPipeline = false;
    ID3D11Device* d3dDevice = nullptr;
    ID3D11DeviceContext* d3dCtx = nullptr;
    IMFDXGIDeviceManager* dxgiDevMgr = nullptr;
    ID3D11VideoDevice* videoDevice = nullptr;
    ID3D11VideoContext* videoCtx = nullptr;
    ID3D11VideoProcessorEnumerator* vpEnum = nullptr;
    ID3D11VideoProcessor* vp = nullptr;
    ID3D11Texture2D* bgraUploadTex = nullptr;
    ID3D11Texture2D* nv12Tex = nullptr;
    ID3D11VideoProcessorInputView* vpInView = nullptr;
    ID3D11VideoProcessorOutputView* vpOutView = nullptr;
    HRESULT(WINAPI* pCreateDxgiSurfaceBuffer)(REFIID, IUnknown*, UINT, BOOL, IMFMediaBuffer**) = nullptr;

    std::vector<uint8_t> sps;
    std::vector<uint8_t> pps;
    bool needsKeyframe = true;

    std::mutex mutex;
    std::vector<uint8_t> nv12Scratch;
};

class DpMfAsyncCallback final : public IMFAsyncCallback {
public:
    explicit DpMfAsyncCallback(DpWinEncoder* enc) : enc_(enc) {}

    void Detach() {
        std::lock_guard<std::mutex> lock(cbMutex_);
        enc_ = nullptr;
    }

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == __uuidof(IUnknown) || riid == __uuidof(IMFAsyncCallback)) {
            *ppv = static_cast<IMFAsyncCallback*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }

    STDMETHODIMP_(ULONG) AddRef() override {
        return static_cast<ULONG>(refCount_.fetch_add(1, std::memory_order_relaxed) + 1);
    }

    STDMETHODIMP_(ULONG) Release() override {
        const LONG next = refCount_.fetch_sub(1, std::memory_order_acq_rel) - 1;
        if (next == 0) {
            delete this;
            return 0;
        }
        return static_cast<ULONG>(next);
    }

    STDMETHODIMP GetParameters(DWORD* pdwFlags, DWORD* pdwQueue) override {
        if (pdwFlags) *pdwFlags = MFASYNC_FAST_IO_PROCESSING_CALLBACK;
        if (pdwQueue) *pdwQueue = MFASYNC_CALLBACK_QUEUE_MULTITHREADED;
        return S_OK;
    }

    STDMETHODIMP Invoke(IMFAsyncResult* pAsyncResult) override {
        std::lock_guard<std::mutex> cbLock(cbMutex_);
        if (!enc_ || !enc_->eventGen || enc_->stopping.load(std::memory_order_acquire)) {
            return S_OK;
        }
        IMFMediaEvent* ev = nullptr;
        if (SUCCEEDED(enc_->eventGen->EndGetEvent(pAsyncResult, &ev)) && ev) {
            MediaEventType evType = MEUnknown;
            if (SUCCEEDED(ev->GetType(&evType))) {
                std::lock_guard<std::mutex> evLock(enc_->eventMutex);
                if (evType == METransformNeedInput) {
                    enc_->pendingNeedInput++;
                } else if (evType == METransformHaveOutput || evType == METransformDrainComplete) {
                    enc_->pendingHaveOutput++;
                }
            }
            ev->Release();
            enc_->eventCv.notify_all();
        }
        if (!enc_->stopping.load(std::memory_order_acquire)) {
            enc_->eventGen->BeginGetEvent(this, nullptr);
        }
        return S_OK;
    }

private:
    ~DpMfAsyncCallback() = default;
    std::atomic<LONG> refCount_{1};
    std::mutex cbMutex_;
    DpWinEncoder* enc_ = nullptr;
};

namespace {

void ReleaseEncoderGpuResources(DpWinEncoder* enc) {
    if (!enc) return;
    enc->useGpuPipeline = false;
    if (enc->vpOutView) { enc->vpOutView->Release(); enc->vpOutView = nullptr; }
    if (enc->vpInView) { enc->vpInView->Release(); enc->vpInView = nullptr; }
    if (enc->nv12Tex) { enc->nv12Tex->Release(); enc->nv12Tex = nullptr; }
    if (enc->bgraUploadTex) { enc->bgraUploadTex->Release(); enc->bgraUploadTex = nullptr; }
    if (enc->vp) { enc->vp->Release(); enc->vp = nullptr; }
    if (enc->vpEnum) { enc->vpEnum->Release(); enc->vpEnum = nullptr; }
    if (enc->videoCtx) { enc->videoCtx->Release(); enc->videoCtx = nullptr; }
    if (enc->videoDevice) { enc->videoDevice->Release(); enc->videoDevice = nullptr; }
    if (enc->dxgiDevMgr) { enc->dxgiDevMgr->Release(); enc->dxgiDevMgr = nullptr; }
    if (enc->d3dCtx) { enc->d3dCtx->Release(); enc->d3dCtx = nullptr; }
    if (enc->d3dDevice) { enc->d3dDevice->Release(); enc->d3dDevice = nullptr; }
    enc->pCreateDxgiSurfaceBuffer = nullptr;
}

IMFSample* BuildCpuNv12InputSample(DpWinEncoder* enc, const uint8_t* bgra_data, int width, uint64_t timestamp_us) {
    BgraToNv12(bgra_data, enc->width, enc->height, width * 4, enc->nv12Scratch.data());

    IMFMediaBuffer* inBuf = nullptr;
    const DWORD nv12Bytes = static_cast<DWORD>(enc->nv12Scratch.size());
    if (FAILED(MFCreateMemoryBuffer(nv12Bytes, &inBuf)) || !inBuf) {
        return nullptr;
    }

    BYTE* pDst = nullptr;
    if (SUCCEEDED(inBuf->Lock(&pDst, nullptr, nullptr))) {
        std::memcpy(pDst, enc->nv12Scratch.data(), nv12Bytes);
        inBuf->Unlock();
        inBuf->SetCurrentLength(nv12Bytes);
    }

    IMFSample* sample = nullptr;
    if (FAILED(MFCreateSample(&sample)) || !sample) {
        inBuf->Release();
        return nullptr;
    }
    sample->AddBuffer(inBuf);
    inBuf->Release();
    sample->SetSampleTime(static_cast<LONGLONG>(timestamp_us * 10ULL));
    sample->SetSampleDuration(static_cast<LONGLONG>(10000000ULL / (std::max)(1, enc->fps)));
    return sample;
}

bool TryInitEncoderGpuPipeline(DpWinEncoder* enc, IMFTransform* mft, int evenW, int evenH, int fps) {
    if (!enc || !mft) return false;
    HMODULE mfplat = GetModuleHandleW(L"mfplat.dll");
    if (!mfplat) mfplat = LoadLibraryW(L"mfplat.dll");
    if (!mfplat) return false;

    using PFN_MFCreateDXGIDeviceManager = HRESULT(WINAPI*)(UINT*, IMFDXGIDeviceManager**);
    using PFN_MFCreateDXGISurfaceBuffer = HRESULT(WINAPI*)(REFIID, IUnknown*, UINT, BOOL, IMFMediaBuffer**);
    auto pCreateDevMgr = reinterpret_cast<PFN_MFCreateDXGIDeviceManager>(GetProcAddress(mfplat, "MFCreateDXGIDeviceManager"));
    auto pCreateDxgiBuf = reinterpret_cast<PFN_MFCreateDXGISurfaceBuffer>(GetProcAddress(mfplat, "MFCreateDXGISurfaceBuffer"));
    if (!pCreateDevMgr || !pCreateDxgiBuf) return false;

    IMFAttributes* attrs = nullptr;
    UINT32 d3d11Aware = 0;
    if (SUCCEEDED(mft->GetAttributes(&attrs)) && attrs) {
        attrs->GetUINT32(MF_SA_D3D11_AWARE, &d3d11Aware);
        attrs->Release();
    }
    if (d3d11Aware == 0) return false;

    D3D_FEATURE_LEVEL fl{};
    HRESULT hr = D3D11CreateDevice(
        nullptr,
        D3D_DRIVER_TYPE_HARDWARE,
        nullptr,
        D3D11_CREATE_DEVICE_VIDEO_SUPPORT | D3D11_CREATE_DEVICE_BGRA_SUPPORT,
        nullptr,
        0,
        D3D11_SDK_VERSION,
        &enc->d3dDevice,
        &fl,
        &enc->d3dCtx
    );
    if (FAILED(hr) || !enc->d3dDevice || !enc->d3dCtx) {
        ReleaseEncoderGpuResources(enc);
        return false;
    }

#if DP_HAS_D3D11_MULTITHREAD
    ID3D11Multithread* mt = nullptr;
    if (SUCCEEDED(enc->d3dDevice->QueryInterface(IID_PPV_ARGS(&mt))) && mt) {
        mt->SetMultithreadProtected(TRUE);
        mt->Release();
    }
#else
    ID3D10Multithread* mt = nullptr;
    if (SUCCEEDED(enc->d3dDevice->QueryInterface(IID_PPV_ARGS(&mt))) && mt) {
        mt->SetMultithreadProtected(TRUE);
        mt->Release();
    }
#endif

    UINT resetToken = 0;
    hr = pCreateDevMgr(&resetToken, &enc->dxgiDevMgr);
    if (FAILED(hr) || !enc->dxgiDevMgr || FAILED(enc->dxgiDevMgr->ResetDevice(enc->d3dDevice, resetToken))) {
        ReleaseEncoderGpuResources(enc);
        return false;
    }

    if (FAILED(mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, reinterpret_cast<ULONG_PTR>(enc->dxgiDevMgr)))) {
        ReleaseEncoderGpuResources(enc);
        return false;
    }

    if (FAILED(enc->d3dDevice->QueryInterface(IID_PPV_ARGS(&enc->videoDevice))) ||
        FAILED(enc->d3dCtx->QueryInterface(IID_PPV_ARGS(&enc->videoCtx)))) {
        mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
        ReleaseEncoderGpuResources(enc);
        return false;
    }

    D3D11_VIDEO_PROCESSOR_CONTENT_DESC vpDesc{};
    vpDesc.InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE;
    vpDesc.InputFrameRate.Numerator = static_cast<UINT>((std::max)(1, fps));
    vpDesc.InputFrameRate.Denominator = 1;
    vpDesc.InputWidth = static_cast<UINT>(evenW);
    vpDesc.InputHeight = static_cast<UINT>(evenH);
    vpDesc.OutputFrameRate = vpDesc.InputFrameRate;
    vpDesc.OutputWidth = static_cast<UINT>(evenW);
    vpDesc.OutputHeight = static_cast<UINT>(evenH);
    vpDesc.Usage = D3D11_VIDEO_USAGE_PLAYBACK_NORMAL;

    if (FAILED(enc->videoDevice->CreateVideoProcessorEnumerator(&vpDesc, &enc->vpEnum)) || !enc->vpEnum ||
        FAILED(enc->videoDevice->CreateVideoProcessor(enc->vpEnum, 0, &enc->vp)) || !enc->vp) {
        mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
        ReleaseEncoderGpuResources(enc);
        return false;
    }

    D3D11_TEXTURE2D_DESC inDesc{};
    inDesc.Width = static_cast<UINT>(evenW);
    inDesc.Height = static_cast<UINT>(evenH);
    inDesc.MipLevels = 1;
    inDesc.ArraySize = 1;
    inDesc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    inDesc.SampleDesc.Count = 1;
    inDesc.Usage = D3D11_USAGE_DEFAULT;
    inDesc.BindFlags = D3D11_BIND_SHADER_RESOURCE;

    D3D11_TEXTURE2D_DESC outDesc{};
    outDesc.Width = static_cast<UINT>(evenW);
    outDesc.Height = static_cast<UINT>(evenH);
    outDesc.MipLevels = 1;
    outDesc.ArraySize = 1;
    outDesc.Format = DXGI_FORMAT_NV12;
    outDesc.SampleDesc.Count = 1;
    outDesc.Usage = D3D11_USAGE_DEFAULT;
    outDesc.BindFlags = D3D11_BIND_RENDER_TARGET;

    if (FAILED(enc->d3dDevice->CreateTexture2D(&inDesc, nullptr, &enc->bgraUploadTex)) || !enc->bgraUploadTex ||
        FAILED(enc->d3dDevice->CreateTexture2D(&outDesc, nullptr, &enc->nv12Tex)) || !enc->nv12Tex) {
        mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
        ReleaseEncoderGpuResources(enc);
        return false;
    }

    D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC inViewDesc{};
    inViewDesc.ViewDimension = D3D11_VPIV_DIMENSION_TEXTURE2D;
    inViewDesc.Texture2D.MipSlice = 0;

    D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC outViewDesc{};
    outViewDesc.ViewDimension = D3D11_VPOV_DIMENSION_TEXTURE2D;
    outViewDesc.Texture2D.MipSlice = 0;

    if (FAILED(enc->videoDevice->CreateVideoProcessorInputView(enc->bgraUploadTex, enc->vpEnum, &inViewDesc, &enc->vpInView)) ||
        FAILED(enc->videoDevice->CreateVideoProcessorOutputView(enc->nv12Tex, enc->vpEnum, &outViewDesc, &enc->vpOutView))) {
        mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
        ReleaseEncoderGpuResources(enc);
        return false;
    }

    enc->pCreateDxgiSurfaceBuffer = pCreateDxgiBuf;
    enc->useGpuPipeline = true;
    return true;
}

void PumpAsyncEncoderEventsUntil(
    DpWinEncoder* enc,
    std::chrono::steady_clock::time_point deadline,
    bool stopOnNeedInput,
    bool stopOnHaveOutput
) {
    if (!enc || !enc->isAsync || !enc->eventGen) return;
    if (enc->asyncCallbackArmed) {
        std::unique_lock<std::mutex> evLock(enc->eventMutex);
        auto ready = [&]() {
            return enc->stopping.load(std::memory_order_acquire) ||
                (stopOnNeedInput && enc->pendingNeedInput > 0) ||
                (stopOnHaveOutput && enc->pendingHaveOutput > 0);
        };
        if (!ready()) {
            enc->eventCv.wait_until(evLock, deadline, ready);
        }
        return;
    }

    while (true) {
        bool drainedAny = false;
        while (true) {
            IMFMediaEvent* ev = nullptr;
            HRESULT hr = enc->eventGen->GetEvent(MF_EVENT_FLAG_NO_WAIT, &ev);
            if (FAILED(hr) || !ev) {
                break;
            }
            drainedAny = true;
            MediaEventType evType = MEUnknown;
            if (SUCCEEDED(ev->GetType(&evType))) {
                std::lock_guard<std::mutex> evLock(enc->eventMutex);
                if (evType == METransformNeedInput) {
                    enc->pendingNeedInput++;
                } else if (evType == METransformHaveOutput || evType == METransformDrainComplete) {
                    enc->pendingHaveOutput++;
                }
            }
            ev->Release();
        }

        {
            std::lock_guard<std::mutex> evLock(enc->eventMutex);
            if (stopOnNeedInput && enc->pendingNeedInput > 0) break;
            if (stopOnHaveOutput && enc->pendingHaveOutput > 0) break;
        }
        const auto now = std::chrono::steady_clock::now();
        if (now >= deadline) break;
        Sleep(drainedAny ? 0 : 1);
    }
}

void PumpAsyncEncoderEvents(DpWinEncoder* enc, DWORD maxWaitMs, bool stopOnNeedInput, bool stopOnHaveOutput) {
    PumpAsyncEncoderEventsUntil(enc, std::chrono::steady_clock::now() + std::chrono::milliseconds(maxWaitMs),
                               stopOnNeedInput, stopOnHaveOutput);
}

void ConfigureMftLowLatency(ICodecAPI* codecApi, int fps, int bitrateKbps) {
    if (!codecApi) return;

    VARIANT vLowLat{};
    vLowLat.vt = VT_BOOL;
    vLowLat.boolVal = VARIANT_TRUE;
    codecApi->SetValue(&CODECAPI_AVLowLatencyMode, &vLowLat);

    VARIANT vMode{};
    vMode.vt = VT_UI4;
    vMode.ulVal = eAVEncCommonRateControlMode_CBR;
    codecApi->SetValue(&CODECAPI_AVEncCommonRateControlMode, &vMode);

    const UINT32 meanBps = static_cast<UINT32>((std::max)(300, bitrateKbps) * 1000);
    VARIANT vRate{};
    vRate.vt = VT_UI4;
    vRate.ulVal = meanBps;
    codecApi->SetValue(&CODECAPI_AVEncCommonMeanBitRate, &vRate);

    VARIANT vMaxRate{};
    vMaxRate.vt = VT_UI4;
    vMaxRate.ulVal = static_cast<UINT32>(static_cast<uint64_t>(meanBps) * 120ULL / 100ULL);
    codecApi->SetValue(&CODECAPI_AVEncCommonMaxBitRate, &vMaxRate);

    VARIANT vVbv{};
    vVbv.vt = VT_UI4;
    vVbv.ulVal = static_cast<UINT32>((std::max)(40000, bitrateKbps * 125));
    codecApi->SetValue(&CODECAPI_AVEncCommonBufferSize, &vVbv);

    // Long GOP + on-demand IDR via CODECAPI_AVEncVideoForceKeyFrame avoids periodic 2s IDR spikes over WAN relay.
    VARIANT vGop{};
    vGop.vt = VT_UI4;
    vGop.ulVal = static_cast<UINT32>((std::clamp)(fps * 60, 600, 3600));
    codecApi->SetValue(&CODECAPI_AVEncMPVGOPSize, &vGop);
}

bool ConfigureMftMediaTypes(IMFTransform* mft, int evenW, int evenH, int fps, int bitrateKbps) {
    IMFMediaType* outType = nullptr;
    HRESULT hr = MFCreateMediaType(&outType);
    if (SUCCEEDED(hr) && outType) {
        outType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
        outType->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
        outType->SetUINT32(MF_MT_AVG_BITRATE, static_cast<UINT32>((std::max)(300, bitrateKbps) * 1000));
        MFSetAttributeSize(outType, MF_MT_FRAME_SIZE, static_cast<UINT32>(evenW), static_cast<UINT32>(evenH));
        MFSetAttributeRatio(outType, MF_MT_FRAME_RATE, static_cast<UINT32>((std::max)(1, fps)), 1);
        outType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
        outType->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Main);
        hr = mft->SetOutputType(0, outType, 0);
        outType->Release();
    }

    if (SUCCEEDED(hr)) {
        IMFMediaType* inType = nullptr;
        hr = MFCreateMediaType(&inType);
        if (SUCCEEDED(hr) && inType) {
            inType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
            inType->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
            MFSetAttributeSize(inType, MF_MT_FRAME_SIZE, static_cast<UINT32>(evenW), static_cast<UINT32>(evenH));
            MFSetAttributeRatio(inType, MF_MT_FRAME_RATE, static_cast<UINT32>((std::max)(1, fps)), 1);
            inType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
            hr = mft->SetInputType(0, inType, 0);
            inType->Release();
        }
    }
    return SUCCEEDED(hr);
}

// OpenUU 3490886d (MIT): some hardware MFTs publish Annex-B SPS/PPS on the
// output media type instead of including them in the encoded IDR sample.
size_t AnnexBStartCodeLength(const uint8_t* data, size_t length, size_t offset) {
    if (offset + 3 > length || data[offset] != 0 || data[offset + 1] != 0) return 0;
    if (data[offset + 2] == 1) return 3;
    return offset + 4 <= length && data[offset + 2] == 0 && data[offset + 3] == 1 ? 4 : 0;
}

struct H264SampleInfo {
    bool hasSps = false;
    bool hasPps = false;
    bool hasIdr = false;
    bool hasInter = false;
    bool multipleUnits = false;
};

H264SampleInfo ReadH264SampleInfo(DpWinEncoder* encoder, const uint8_t* data, size_t length) {
    H264SampleInfo info;
    for (size_t i = 0; i < length;) {
        const auto prefix = AnnexBStartCodeLength(data, length, i);
        if (!prefix || i + prefix == length) { ++i; continue; }
        const auto type = data[i + prefix] & 0x1f;
        size_t end = i + prefix + 1;
        while (end < length && !AnnexBStartCodeLength(data, length, end)) ++end;
        if (type == 7) {
            encoder->sps.assign(data + i, data + end);
            info.hasSps = true;
        } else if (type == 8) {
            encoder->pps.assign(data + i, data + end);
            info.hasPps = true;
        } else if (type == 5) {
            info.hasIdr = true;
        } else if (type == 1) {
            info.hasInter = true;
        } else if (type == 9 && (info.hasIdr || info.hasInter)) {
            info.multipleUnits = true;
        }
        i = end;
    }
    return info;
}

void CacheH264SequenceHeader(DpWinEncoder* encoder, IMFMediaType* mediaType) {
    UINT8* blob = nullptr;
    UINT32 length = 0;
    if (FAILED(mediaType->GetAllocatedBlob(MF_MT_MPEG_SEQUENCE_HEADER, &blob, &length))) return;
    ReadH264SampleInfo(encoder, blob, length);
    CoTaskMemFree(blob);
}

bool TryActivateH264EncoderMft(
    IMFActivate* act,
    int evenW,
    int evenH,
    int fps,
    int bitrateKbps,
    DpWinEncoder* encOut
) {
    IMFTransform* mft = nullptr;
    if (FAILED(act->ActivateObject(IID_PPV_ARGS(&mft))) || !mft) {
        return false;
    }

    bool isAsync = false;
    bool isHardware = false;
    IMFAttributes* attrs = nullptr;
    if (SUCCEEDED(mft->GetAttributes(&attrs)) && attrs) {
        UINT32 asyncVal = 0;
        if (SUCCEEDED(attrs->GetUINT32(MF_TRANSFORM_ASYNC, &asyncVal)) && asyncVal != 0) {
            if (FAILED(attrs->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE))) {
                attrs->Release();
                mft->Release();
                return false;
            }
            isAsync = true;
        }
        UINT32 hwLen = 0;
        if (SUCCEEDED(attrs->GetStringLength(MFT_ENUM_HARDWARE_URL_Attribute, &hwLen)) && hwLen > 0) {
            isHardware = true;
        }
        attrs->Release();
    }

    IMFMediaEventGenerator* eventGen = nullptr;
    if (isAsync) {
        if (FAILED(mft->QueryInterface(IID_PPV_ARGS(&eventGen))) || !eventGen) {
            mft->Release();
            return false;
        }
    }

    bool configuredOk = false;
    if (isHardware && encOut && TryInitEncoderGpuPipeline(encOut, mft, evenW, evenH, fps)) {
        if (ConfigureMftMediaTypes(mft, evenW, evenH, fps, bitrateKbps)) {
            configuredOk = true;
        } else {
            mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
            ReleaseEncoderGpuResources(encOut);
        }
    }
    if (!configuredOk) {
        configuredOk = ConfigureMftMediaTypes(mft, evenW, evenH, fps, bitrateKbps);
    }

    if (!configuredOk) {
        if (eventGen) eventGen->Release();
        mft->Release();
        return false;
    }

    ICodecAPI* codecApi = nullptr;
    mft->QueryInterface(IID_PPV_ARGS(&codecApi));
    ConfigureMftLowLatency(codecApi, fps, bitrateKbps);

    if (FAILED(mft->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0)) ||
        FAILED(mft->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0))) {
        if (encOut) {
            mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
            ReleaseEncoderGpuResources(encOut);
        }
        if (codecApi) codecApi->Release();
        if (eventGen) eventGen->Release();
        mft->Release();
        return false;
    }

    IMFMediaType* currentOutput = nullptr;
    if (SUCCEEDED(mft->GetOutputCurrentType(0, &currentOutput)) && currentOutput) {
        CacheH264SequenceHeader(encOut, currentOutput);
        currentOutput->Release();
    }

    encOut->mft = mft;
    encOut->eventGen = eventGen;
    encOut->codecApi = codecApi;
    encOut->isAsync = isAsync;
    encOut->isHardware = isHardware;
    return true;
}

} // namespace

DP_WIN_API int32_t dp_win_list_windows(char* out_json, int32_t out_cap) {
    if (!out_json || out_cap <= 2) return -1;
    EnumWindowsState st;
    st.ss << "[";
    EnumWindows(EnumTopWindowsProc, reinterpret_cast<LPARAM>(&st));
    st.ss << "]";
    std::string res = st.ss.str();
    if (static_cast<int32_t>(res.size()) >= out_cap) {
        return -2;
    }
    std::memcpy(out_json, res.data(), res.size());
    out_json[res.size()] = '\0';
    return static_cast<int32_t>(res.size());
}

DP_WIN_API uint64_t dp_win_get_foreground_hwnd(void) {
    HWND fg = GetForegroundWindow();
    return static_cast<uint64_t>(reinterpret_cast<uintptr_t>(fg));
}

DP_WIN_API int32_t dp_win_trim_capture_cache(uint32_t idle_ms) {
    bool pending = false;
    {
        std::lock_guard<std::mutex> lock(g_gdiPool.mutex);
        const auto now = GetTickCount64();
        for (auto& slot : g_gdiPool.slots) {
            if (!slot.memDc) continue;
            if (now - slot.lastUseMs >= idle_ms) slot.ReleaseUnlocked();
            else pending = true;
        }
    }
    {
        auto& cache = g_dxgiDuplicator;
        std::lock_guard<std::mutex> lock(cache.mutex);
        if (GetTickCount64() - cache.lastUseMs >= idle_ms) {
            cache.ResetUnlocked();
            std::vector<uint8_t>().swap(cache.cachedBgra);
        } else pending = true;
    }
#if DP_HAS_WGC_HEADERS
    {
        auto& cache = g_wgcWindowCapture;
        std::lock_guard<std::mutex> lock(cache.mutex);
        if (GetTickCount64() - cache.lastUseMs >= idle_ms) {
            cache.ReleaseAllUnlocked();
            std::vector<uint8_t>().swap(cache.cachedBgra);
        } else pending = true;
    }
#endif
    return pending ? 1 : 0;
}

DP_WIN_API int32_t dp_win_capture_window_bgra(
    uint64_t hwnd_val,
    uint8_t* out_bgra,
    int32_t max_bytes,
    int32_t* out_w,
    int32_t* out_h,
    uint64_t* out_hash
) {
    if (!hwnd_val || !out_bgra || !out_w || !out_h) return -1;
    HWND hwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(hwnd_val));
    if (!IsWindow(hwnd)) return DP_CAPTURE_WINDOW_GONE;
    if (IsIconic(hwnd)) return -6;

    RECT rc{};
    if (!GetWindowRect(hwnd, &rc)) return -3;
    int w = rc.right - rc.left;
    int h = rc.bottom - rc.top;
    if (w <= 0 || h <= 0) return -4;
    *out_w = w;
    *out_h = h;
    if (static_cast<int64_t>(w) * h > max_bytes / 4) return -2;

#if DP_HAS_WGC_HEADERS
    if (dp_win_is_secure_desktop_active() == 0) {
        const int wgcRc = g_wgcWindowCapture.CaptureWindow(hwnd, w, h, out_bgra, max_bytes, out_hash);
        if (wgcRc == 0 || wgcRc == DP_CAPTURE_UNCHANGED) {
            *out_w = w;
            *out_h = h;
            return wgcRc;
        }
    }
#endif

    HDC winDc = GetWindowDC(hwnd);
    if (!winDc) return -5;
    int rcCap = CaptureHdcToBgra(winDc, w, h, out_bgra, max_bytes, true, hwnd, out_hash);
    ReleaseDC(hwnd, winDc);
    if (rcCap != 0 && rcCap != DP_CAPTURE_UNCHANGED) return rcCap;

    *out_w = w;
    *out_h = h;
    return rcCap;
}

DP_WIN_API int32_t dp_win_capture_desktop_bgra(
    uint8_t* out_bgra,
    int32_t max_bytes,
    int32_t* out_w,
    int32_t* out_h,
    uint64_t* out_hash
) {
    if (!out_bgra || !out_w || !out_h) return -1;

    // Prefer DXGI Desktop Duplication on normal desktops for low-CPU GPU-backed capture and free wait-timeout caching.
    // On secure desktops (UAC / Winlogon lock screen), DXGI is access-denied so fall straight back to InputDesktopGuard + GDI.
    if (dp_win_is_secure_desktop_active() == 0) {
        const int dxgiRc = g_dxgiDuplicator.Capture(out_bgra, max_bytes, out_w, out_h, out_hash);
        if (dxgiRc == 0 || dxgiRc == DP_CAPTURE_UNCHANGED) {
            return dxgiRc;
        }
    } else {
        g_dxgiDuplicator.Reset();
    }

    InputDesktopGuard deskGuard;
    int w = GetSystemMetrics(SM_CXSCREEN);
    int h = GetSystemMetrics(SM_CYSCREEN);
    if (w <= 0 || h <= 0) return -2;

    HDC scrDc = GetDC(nullptr);
    if (!scrDc) return -3;
    int rc = CaptureHdcToBgra(scrDc, w, h, out_bgra, max_bytes, false, nullptr, out_hash);
    ReleaseDC(nullptr, scrDc);
    if (rc != 0 && rc != DP_CAPTURE_UNCHANGED) return rc;

    *out_w = w;
    *out_h = h;
    return rc;
}

DP_WIN_API DpWinEncoder* dp_win_encoder_create(int32_t width, int32_t height, int32_t fps, int32_t bitrate_kbps) {
    const int evenW = (std::max)(16, width & ~1);
    const int evenH = (std::max)(16, height & ~1);
    if (FAILED(MFStartup(MF_VERSION))) {
        return nullptr;
    }

    MFT_REGISTER_TYPE_INFO outInfo{MFMediaType_Video, MFVideoFormat_H264};
    IMFActivate** ppActivate = nullptr;
    UINT32 count = 0;
    HRESULT hr = MFTEnumEx(
        MFT_CATEGORY_VIDEO_ENCODER,
        MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_ASYNCMFT | MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER,
        nullptr,
        &outInfo,
        &ppActivate,
        &count
    );
    if (FAILED(hr) || count == 0) {
        if (ppActivate) CoTaskMemFree(ppActivate);
        ppActivate = nullptr;
        count = 0;
        hr = MFTEnumEx(
            MFT_CATEGORY_VIDEO_ENCODER,
            MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER,
            nullptr,
            &outInfo,
            &ppActivate,
            &count
        );
    }
    if (FAILED(hr) || count == 0) {
        if (ppActivate) CoTaskMemFree(ppActivate);
        MFShutdown();
        return nullptr;
    }

    auto* enc = new DpWinEncoder();
    enc->width = evenW;
    enc->height = evenH;
    enc->fps = (std::max)(1, fps);
    enc->mfStarted = true;

    // Pass 1: try hardware / async MFTs first; Pass 2: try remaining sync/software MFTs cleanly.
    bool activated = false;
    for (UINT32 i = 0; i < count && !activated; ++i) {
        if (TryActivateH264EncoderMft(ppActivate[i], evenW, evenH, fps, bitrate_kbps, enc)) {
            activated = true;
        }
    }
    for (UINT32 i = 0; i < count; ++i) {
        if (ppActivate[i]) ppActivate[i]->Release();
    }
    CoTaskMemFree(ppActivate);

    if (!activated || !enc->mft) {
        ReleaseEncoderGpuResources(enc);
        MFShutdown();
        delete enc;
        return nullptr;
    }

    enc->nv12Scratch.resize(static_cast<size_t>(evenW) * static_cast<size_t>(evenH) * 3 / 2);

    if (enc->isAsync && enc->eventGen) {
        enc->asyncCb = new DpMfAsyncCallback(enc);
        if (SUCCEEDED(enc->eventGen->BeginGetEvent(enc->asyncCb, nullptr))) {
            enc->asyncCallbackArmed = true;
        } else {
            enc->asyncCb->Detach();
            enc->asyncCb->Release();
            enc->asyncCb = nullptr;
        }
        PumpAsyncEncoderEvents(enc, 25, true, false);
    }

    return enc;
}

DP_WIN_API int32_t dp_win_encoder_encode_bgra(
    DpWinEncoder* enc,
    const uint8_t* bgra_data,
    int32_t width,
    int32_t height,
    int32_t force_keyframe,
    uint64_t timestamp_us,
    uint8_t* out_annexb,
    int32_t max_out_bytes,
    int32_t* out_len,
    int32_t* out_is_keyframe
) {
    if (!enc || !enc->mft || !bgra_data || !out_annexb || !out_len || !out_is_keyframe) return -1;
    if (width < enc->width || height < enc->height) return -2;

    std::lock_guard<std::mutex> lock(enc->mutex);
    *out_len = 0;
    *out_is_keyframe = 0;
    const DWORD frameBudgetMs = static_cast<DWORD>((std::max)(1, 1000 / (std::max)(1, enc->fps)));
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(frameBudgetMs);

    if (force_keyframe) enc->needsKeyframe = true;

    IMFSample* inSample = nullptr;
    bool builtGpuSample = false;
    if (enc->useGpuPipeline && width == enc->width && height == enc->height &&
        enc->d3dCtx && enc->videoCtx && enc->vp && enc->vpInView && enc->vpOutView &&
        enc->bgraUploadTex && enc->nv12Tex && enc->pCreateDxgiSurfaceBuffer) {
        enc->d3dCtx->UpdateSubresource(enc->bgraUploadTex, 0, nullptr, bgra_data, static_cast<UINT>(width * 4), 0);
        D3D11_VIDEO_PROCESSOR_STREAM vpStream{};
        vpStream.Enable = TRUE;
        vpStream.pInputSurface = enc->vpInView;
        if (SUCCEEDED(enc->videoCtx->VideoProcessorBlt(enc->vp, enc->vpOutView, 0, 1, &vpStream))) {
            IMFMediaBuffer* dxgiBuf = nullptr;
            if (SUCCEEDED(enc->pCreateDxgiSurfaceBuffer(
                    __uuidof(ID3D11Texture2D), enc->nv12Tex, 0, FALSE, &dxgiBuf)) && dxgiBuf) {
                dxgiBuf->SetCurrentLength(static_cast<DWORD>(enc->width) * static_cast<DWORD>(enc->height) * 3 / 2);
                if (SUCCEEDED(MFCreateSample(&inSample)) && inSample) {
                    inSample->AddBuffer(dxgiBuf);
                    builtGpuSample = true;
                }
                dxgiBuf->Release();
            }
        }
    }

    if (!builtGpuSample) {
        inSample = BuildCpuNv12InputSample(enc, bgra_data, width, timestamp_us);
        if (!inSample) return -3;
    } else {
        inSample->SetSampleTime(static_cast<LONGLONG>(timestamp_us * 10ULL));
        inSample->SetSampleDuration(static_cast<LONGLONG>(10000000ULL / (std::max)(1, enc->fps)));
    }

    auto feedInputSample = [&](IMFSample* sampleToFeed) -> HRESULT {
        if (enc->needsKeyframe && enc->codecApi) {
            VARIANT vKey{};
            vKey.vt = VT_UI4;
            vKey.ulVal = 1;
            enc->codecApi->SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &vKey);
        }

        HRESULT hr = enc->mft->ProcessInput(0, sampleToFeed, 0);
        sampleToFeed->Release();
        if (builtGpuSample && FAILED(hr) && hr != MF_E_NOTACCEPTING) {
            enc->mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
            ReleaseEncoderGpuResources(enc);
            builtGpuSample = false;
            IMFSample* cpuSample = BuildCpuNv12InputSample(enc, bgra_data, width, timestamp_us);
            if (!cpuSample) return E_OUTOFMEMORY;
            hr = enc->mft->ProcessInput(0, cpuSample, 0);
            cpuSample->Release();
        }
        return hr;
    };

    if (enc->isAsync) {
        PumpAsyncEncoderEventsUntil(enc, deadline, true, true);
        bool hasNeedInput = false;
        {
            std::lock_guard<std::mutex> evLock(enc->eventMutex);
            if (enc->pendingNeedInput > 0) {
                enc->pendingNeedInput--;
                hasNeedInput = true;
            }
        }
        if (!hasNeedInput) {
            inSample->Release();
            // Do not treat busy async queue as fatal error; let caller drain any pending output cleanly.
            PumpAsyncEncoderEventsUntil(enc, std::chrono::steady_clock::now(), false, false);
        } else {
            HRESULT hr = feedInputSample(inSample);
            if (FAILED(hr) && hr != MF_E_NOTACCEPTING) return -4;
        }
        PumpAsyncEncoderEventsUntil(enc, deadline, false, true);
        {
            std::lock_guard<std::mutex> evLock(enc->eventMutex);
            if (enc->pendingHaveOutput <= 0) {
                return 0;
            }
            enc->pendingHaveOutput--;
        }
    } else {
        HRESULT hr = feedInputSample(inSample);
        if (FAILED(hr) && hr != MF_E_NOTACCEPTING) return -4;
    }

    MFT_OUTPUT_STREAM_INFO streamInfo{};
    enc->mft->GetOutputStreamInfo(0, &streamInfo);

    int result = 0;
    for (int attempt = 0; attempt < 2; ++attempt) {
        IMFSample* outSample = nullptr;
        IMFMediaBuffer* outBuf = nullptr;
        if (!(streamInfo.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES)) {
            if (FAILED(MFCreateSample(&outSample)) ||
                FAILED(MFCreateMemoryBuffer((std::max)(DWORD(262144), streamInfo.cbSize), &outBuf)) ||
                FAILED(outSample->AddBuffer(outBuf))) {
                if (outSample) outSample->Release();
                if (outBuf) outBuf->Release();
                return -6;
            }
        }

        MFT_OUTPUT_DATA_BUFFER outData{0, outSample, 0, nullptr};
        DWORD status = 0;
        HRESULT hr = enc->mft->ProcessOutput(0, 1, &outData, &status);

        if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
            if (outData.pSample && outData.pSample != outSample) outData.pSample->Release();
            if (outSample) outSample->Release();
            if (outBuf) outBuf->Release();
            if (outData.pEvents) outData.pEvents->Release();

            IMFMediaType* newOutType = nullptr;
            if (SUCCEEDED(enc->mft->GetOutputAvailableType(0, 0, &newOutType)) && newOutType) {
                if (SUCCEEDED(enc->mft->SetOutputType(0, newOutType, 0))) {
                    enc->sps.clear();
                    enc->pps.clear();
                    enc->needsKeyframe = true;
                    CacheH264SequenceHeader(enc, newOutType);
                    IMFMediaType* currentOutput = nullptr;
                    if (SUCCEEDED(enc->mft->GetOutputCurrentType(0, &currentOutput)) && currentOutput) {
                        CacheH264SequenceHeader(enc, currentOutput);
                        currentOutput->Release();
                    }
                }
                newOutType->Release();
            }
            enc->mft->GetOutputStreamInfo(0, &streamInfo);
            if (enc->isAsync) {
                PumpAsyncEncoderEventsUntil(enc, deadline, false, true);
                std::lock_guard<std::mutex> evLock(enc->eventMutex);
                if (enc->pendingHaveOutput <= 0) {
                    break;
                }
                enc->pendingHaveOutput--;
            }
            continue;
        }

        if (hr == S_OK && outData.pSample) {
            IMFMediaBuffer* contiguous = nullptr;
            if (SUCCEEDED(outData.pSample->ConvertToContiguousBuffer(&contiguous))) {
                BYTE* pBytes = nullptr;
                DWORD curLen = 0;
                if (SUCCEEDED(contiguous->Lock(&pBytes, nullptr, &curLen))) {
                    const auto info = ReadH264SampleInfo(enc, pBytes, curLen);
                    const bool keyframe = info.hasIdr;
                    if (keyframe && (enc->sps.empty() || enc->pps.empty())) {
                        IMFMediaType* outputType = nullptr;
                        if (SUCCEEDED(enc->mft->GetOutputCurrentType(0, &outputType)) && outputType) {
                            CacheH264SequenceHeader(enc, outputType);
                            outputType->Release();
                        }
                    }

                    // Use an ordered SPS/PPS pair if the sample carries only one of them.
                    // Preserve the complete MFT sample, including any in-band parameter sets.
                    const bool needsHeader = keyframe && (!info.hasSps || !info.hasPps);
                    const size_t headerLength = needsHeader ? enc->sps.size() + enc->pps.size() : 0;
                    const size_t total = headerLength + curLen;
                    if (max_out_bytes <= 0 || total > static_cast<size_t>(max_out_bytes) ||
                        info.multipleUnits || (info.hasIdr && info.hasInter)) {
                        enc->needsKeyframe = true;
                        result = -7; // Drop the sample as a unit, including on insufficient capacity.
                    } else if (keyframe && (enc->sps.empty() || enc->pps.empty())) {
                        enc->needsKeyframe = true;
                    } else if (keyframe || (info.hasInter && !enc->needsKeyframe)) {
                        if (needsHeader) {
                            std::memcpy(out_annexb, enc->sps.data(), enc->sps.size());
                            std::memcpy(out_annexb + enc->sps.size(), enc->pps.data(), enc->pps.size());
                        }
                        std::memcpy(out_annexb + headerLength, pBytes, curLen);
                        *out_len = static_cast<int32_t>(total);
                        *out_is_keyframe = keyframe ? 1 : 0;
                        if (keyframe) enc->needsKeyframe = false;
                    }
                    contiguous->Unlock();
                }
                contiguous->Release();
            }
        }

        if (outData.pSample && outData.pSample != outSample) outData.pSample->Release();
        if (outSample) outSample->Release();
        if (outBuf) outBuf->Release();
        if (outData.pEvents) outData.pEvents->Release();
        break;
    }

    return result;
}

DP_WIN_API int32_t dp_win_encoder_set_bitrate(DpWinEncoder* enc, int32_t bitrate_kbps) {
    if (!enc || !enc->mft) return -1;
    std::lock_guard<std::mutex> lock(enc->mutex);
    if (!enc->codecApi) return -2;

    const UINT32 meanBps = static_cast<UINT32>((std::max)(300, bitrate_kbps) * 1000);
    VARIANT vRate{};
    vRate.vt = VT_UI4;
    vRate.ulVal = meanBps;
    if (FAILED(enc->codecApi->SetValue(&CODECAPI_AVEncCommonMeanBitRate, &vRate))) {
        return -3;
    }
    VARIANT vMaxRate{};
    vMaxRate.vt = VT_UI4;
    vMaxRate.ulVal = static_cast<UINT32>(static_cast<uint64_t>(meanBps) * 120ULL / 100ULL);
    enc->codecApi->SetValue(&CODECAPI_AVEncCommonMaxBitRate, &vMaxRate);
    VARIANT vVbv{};
    vVbv.vt = VT_UI4;
    vVbv.ulVal = static_cast<UINT32>((std::max)(40000, bitrate_kbps * 125));
    enc->codecApi->SetValue(&CODECAPI_AVEncCommonBufferSize, &vVbv);
    return 0;
}

DP_WIN_API void dp_win_encoder_destroy(DpWinEncoder* enc) {
    if (!enc) return;
    enc->stopping.store(true, std::memory_order_release);
    if (enc->asyncCb) {
        enc->asyncCb->Detach();
    }
    enc->eventCv.notify_all();
    {
        std::lock_guard<std::mutex> lock(enc->mutex);
        if (enc->mft) {
            enc->mft->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
            enc->mft->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
            enc->mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
        }
        ReleaseEncoderGpuResources(enc);
        if (enc->asyncCb) {
            enc->asyncCb->Release();
            enc->asyncCb = nullptr;
        }
        if (enc->eventGen) {
            enc->eventGen->Release();
            enc->eventGen = nullptr;
        }
        if (enc->codecApi) {
            enc->codecApi->Release();
            enc->codecApi = nullptr;
        }
        if (enc->mft) {
            enc->mft->Release();
            enc->mft = nullptr;
        }
        if (enc->mfStarted) {
            MFShutdown();
            enc->mfStarted = false;
        }
    }
    delete enc;
}

DP_WIN_API int32_t dp_win_audio_start_loopback(dp_win_audio_callback_t cb, void* user_ctx) {
    if (!cb) return -1;
    dp_win_audio_stop();
    g_audioRunning.store(true);
    g_audioThread = std::thread([cb, user_ctx]() {
        AudioLoopbackWorker(cb, user_ctx);
    });
    return 0;
}

DP_WIN_API void dp_win_audio_stop(void) {
    if (g_audioRunning.exchange(false)) {
        if (g_audioThread.joinable()) {
            g_audioThread.join();
        }
    }
}

DP_WIN_API int32_t dp_win_set_topmost(uint64_t hwnd_val, int32_t topmost) {
    HWND hwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(hwnd_val));
    if (!IsWindow(hwnd)) return -1;
    BOOL ok = SetWindowPos(
        hwnd,
        topmost ? HWND_TOPMOST : HWND_NOTOPMOST,
        0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE
    );
    return ok ? 0 : -2;
}

DP_WIN_API int32_t dp_win_set_keep_awake(int32_t enabled) {
    EXECUTION_STATE st = enabled
        ? (ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED)
        : ES_CONTINUOUS;
    SetThreadExecutionState(st);
    return 0;
}

DP_WIN_API int32_t dp_win_wake_display(void) {
    SetThreadExecutionState(ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED);
    INPUT inp{};
    inp.type = INPUT_MOUSE;
    inp.mi.dwFlags = MOUSEEVENTF_MOVE;
    inp.mi.dx = 0;
    inp.mi.dy = 0;
    SendInput(1, &inp, sizeof(INPUT));
    return 0;
}

DP_WIN_API int32_t dp_win_lock_workstation(void) {
    return LockWorkStation() ? 0 : -1;
}

DP_WIN_API int32_t dp_win_inject_mouse(
    uint64_t hwnd_val,
    float nx,
    float ny,
    uint8_t event_type,
    uint32_t button,
    uint32_t click_count,
    uint32_t modifiers
) {
    InputDesktopGuard deskGuard;
    RECT targetRect{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
    HWND hwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(hwnd_val));
    if (hwnd) {
        if (!IsWindow(hwnd) || !GetWindowRect(hwnd, &targetRect)) return -1;
        if (event_type == 1) {
            SetForegroundWindow(hwnd);
        }
    }

    // RECT right/bottom are exclusive. A click at 100% must stay on the target display.
    const auto offset = [](float fraction, LONG extent) {
        extent = (std::max)(1L, extent);
        return (std::min)(extent - 1, static_cast<LONG>(std::clamp(fraction, 0.0f, 1.0f) * extent));
    };
    const int px = targetRect.left + offset(nx, targetRect.right - targetRect.left);
    const int py = targetRect.top + offset(ny, targetRect.bottom - targetRect.top);

    const int vLeft = GetSystemMetrics(SM_XVIRTUALSCREEN);
    const int vTop = GetSystemMetrics(SM_YVIRTUALSCREEN);
    const int vW = (std::max)(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
    const int vH = (std::max)(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));

    LONG absX = static_cast<LONG>(((px - vLeft) * 65535.0) / vW);
    LONG absY = static_cast<LONG>(((py - vTop) * 65535.0) / vH);

    DWORD flags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
    if (event_type == 1) {
        flags |= (button == 1) ? MOUSEEVENTF_RIGHTDOWN : (button == 2 ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_LEFTDOWN);
    } else if (event_type == 2) {
        flags |= (button == 1) ? MOUSEEVENTF_RIGHTUP : (button == 2 ? MOUSEEVENTF_MIDDLEUP : MOUSEEVENTF_LEFTUP);
    }

    (void)click_count;
    (void)modifiers;

    INPUT inp{};
    inp.type = INPUT_MOUSE;
    inp.mi.dx = absX;
    inp.mi.dy = absY;
    inp.mi.dwFlags = flags;
    SendInput(1, &inp, sizeof(INPUT));
    return 0;
}

DP_WIN_API int32_t dp_win_inject_scroll(
    uint64_t hwnd_val,
    float nx,
    float ny,
    float delta_x,
    float delta_y,
    uint32_t modifiers
) {
    if (dp_win_inject_mouse(hwnd_val, nx, ny, 0, 0, 0, modifiers) != 0) return -1;
    if (std::abs(delta_y) > 0.01f) {
        INPUT inp{};
        inp.type = INPUT_MOUSE;
        inp.mi.dwFlags = MOUSEEVENTF_WHEEL;
        inp.mi.mouseData = static_cast<DWORD>(static_cast<int32_t>(delta_y * 4.0f));
        SendInput(1, &inp, sizeof(INPUT));
    }
    if (std::abs(delta_x) > 0.01f) {
        INPUT inp{};
        inp.type = INPUT_MOUSE;
        inp.mi.dwFlags = MOUSEEVENTF_HWHEEL;
        inp.mi.mouseData = static_cast<DWORD>(static_cast<int32_t>(delta_x * 4.0f));
        SendInput(1, &inp, sizeof(INPUT));
    }
    return 0;
}

DP_WIN_API int32_t dp_win_inject_key(
    uint64_t hwnd_val,
    uint32_t key_code,
    int32_t is_down,
    int32_t is_repeat,
    uint32_t modifiers
) {
    (void)is_repeat;
    InputDesktopGuard deskGuard;
    HWND hwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(hwnd_val));
    if (hwnd && !IsWindow(hwnd)) return -1;
    if (hwnd && is_down) {
        SetForegroundWindow(hwnd);
    }

    const bool modShift = (modifiers & 1U) != 0;
    const bool modCtrl = (modifiers & 2U) != 0 || (modifiers & 8U) != 0; // Map macOS Cmd/Ctrl -> Ctrl shortcuts on Windows
    const bool modAlt = (modifiers & 4U) != 0;

    if (is_down) {
        if (modShift) SendModifierKey(VK_SHIFT, false);
        if (modCtrl) SendModifierKey(VK_CONTROL, false);
        if (modAlt) SendModifierKey(VK_MENU, false);
    }

    INPUT inp{};
    inp.type = INPUT_KEYBOARD;
    inp.ki.wVk = MapCrossPlatformKeyCodeToVk(key_code);
    inp.ki.dwFlags = is_down ? 0 : KEYEVENTF_KEYUP;
    SendInput(1, &inp, sizeof(INPUT));

    if (!is_down) {
        if (modAlt) SendModifierKey(VK_MENU, true);
        if (modCtrl) SendModifierKey(VK_CONTROL, true);
        if (modShift) SendModifierKey(VK_SHIFT, true);
    }
    return 0;
}

DP_WIN_API int32_t dp_win_inject_text(uint64_t hwnd_val, const char* utf8_text) {
    if (!utf8_text || !*utf8_text) return 0;
    InputDesktopGuard deskGuard;
    HWND hwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(hwnd_val));
    if (hwnd) {
        if (!IsWindow(hwnd)) return -1;
        if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
        if (!SetForegroundWindow(hwnd)) {
            HWND fg = GetForegroundWindow();
            DWORD fgThread = fg ? GetWindowThreadProcessId(fg, nullptr) : 0;
            DWORD myThread = GetCurrentThreadId();
            bool attached = (fgThread != 0 && fgThread != myThread)
                ? (AttachThreadInput(myThread, fgThread, TRUE) != FALSE)
                : false;
            BringWindowToTop(hwnd);
            SetForegroundWindow(hwnd);
            if (attached) AttachThreadInput(myThread, fgThread, FALSE);
        }
    }

    std::wstring wide = Utf8ToWide(utf8_text);
    if (wide.empty()) return 0;

    auto flushBatch = [](std::vector<INPUT>& batch) {
        if (batch.empty()) return;
        SendInput(static_cast<UINT>(batch.size()), batch.data(), sizeof(INPUT));
        batch.clear();
    };

    auto pushVkTap = [&](WORD vk) {
        INPUT down{};
        down.type = INPUT_KEYBOARD;
        down.ki.wVk = vk;
        INPUT up{};
        up.type = INPUT_KEYBOARD;
        up.ki.wVk = vk;
        up.ki.dwFlags = KEYEVENTF_KEYUP;
        std::vector<INPUT> tap = { down, up };
        SendInput(2, tap.data(), sizeof(INPUT));
    };

    std::vector<INPUT> inputs;
    inputs.reserve(48);
    constexpr size_t kMaxBatchChars = 24;
    size_t batchChars = 0;

    for (size_t i = 0; i < wide.size(); ++i) {
        wchar_t ch = wide[i];
        if (ch == L'\r' || ch == L'\n') {
            if (ch == L'\r' && i + 1 < wide.size() && wide[i + 1] == L'\n') ++i;
            flushBatch(inputs);
            batchChars = 0;
            pushVkTap(VK_RETURN);
            Sleep(4);
            continue;
        }
        if (ch == L'\t') {
            flushBatch(inputs);
            batchChars = 0;
            pushVkTap(VK_TAB);
            Sleep(2);
            continue;
        }

        INPUT down{};
        down.type = INPUT_KEYBOARD;
        down.ki.wScan = ch;
        down.ki.dwFlags = KEYEVENTF_UNICODE;
        inputs.push_back(down);

        INPUT up{};
        up.type = INPUT_KEYBOARD;
        up.ki.wScan = ch;
        up.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
        inputs.push_back(up);
        ++batchChars;

        // Avoid splitting a UTF-16 surrogate pair across SendInput batches.
        bool isHighSurrogate = (ch >= 0xD800 && ch <= 0xDBFF);
        if (batchChars >= kMaxBatchChars && !isHighSurrogate) {
            flushBatch(inputs);
            batchChars = 0;
            Sleep(2);
        }
    }
    flushBatch(inputs);
    return 0;
}

DP_WIN_API int32_t dp_win_is_secure_desktop_active(void) {
    HDESK desk = OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS);
    if (!desk) {
        return GetLastError() == ERROR_ACCESS_DENIED ? 1 : 0;
    }
    wchar_t name[128] = {};
    DWORD needed = 0;
    int32_t isSecure = 0;
    if (GetUserObjectInformationW(desk, UOI_NAME, name, sizeof(name), &needed)) {
        if (_wcsicmp(name, L"Winlogon") == 0 || _wcsicmp(name, L"Screen-saver") == 0) {
            isSecure = 1;
        }
    }
    CloseDesktop(desk);
    return isSecure;
}

DP_WIN_API int32_t dp_win_send_sas(void) {
    using SendSasFn = void(WINAPI*)(BOOL asUser);
    HMODULE hSas = LoadLibraryW(L"sas.dll");
    if (!hSas) return -1;
    auto fn = reinterpret_cast<SendSasFn>(GetProcAddress(hSas, "SendSAS"));
    int32_t rc = -2;
    if (fn) {
        fn(FALSE);
        rc = 0;
    }
    FreeLibrary(hSas);
    return rc;
}

DP_WIN_API int32_t dp_win_get_window_placement_info(
    uint64_t hwnd_val,
    int32_t* out_x,
    int32_t* out_y,
    int32_t* out_w,
    int32_t* out_h,
    int32_t* out_is_minimized,
    int32_t* out_is_maximized,
    int32_t* out_work_x,
    int32_t* out_work_y,
    int32_t* out_work_w,
    int32_t* out_work_h
) {
    HWND hwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(hwnd_val));
    if (!IsWindow(hwnd)) return -1;
    RECT rc{};
    if (!GetWindowRect(hwnd, &rc)) return -2;
    if (out_x) *out_x = rc.left;
    if (out_y) *out_y = rc.top;
    if (out_w) *out_w = rc.right - rc.left;
    if (out_h) *out_h = rc.bottom - rc.top;
    if (out_is_minimized) *out_is_minimized = IsIconic(hwnd) ? 1 : 0;
    if (out_is_maximized) *out_is_maximized = IsZoomed(hwnd) ? 1 : 0;

    HMONITOR mon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (mon && GetMonitorInfoW(mon, &mi)) {
        if (out_work_x) *out_work_x = mi.rcWork.left;
        if (out_work_y) *out_work_y = mi.rcWork.top;
        if (out_work_w) *out_work_w = mi.rcWork.right - mi.rcWork.left;
        if (out_work_h) *out_work_h = mi.rcWork.bottom - mi.rcWork.top;
    } else {
        if (out_work_x) *out_work_x = 0;
        if (out_work_y) *out_work_y = 0;
        if (out_work_w) *out_work_w = GetSystemMetrics(SM_CXSCREEN);
        if (out_work_h) *out_work_h = GetSystemMetrics(SM_CYSCREEN);
    }
    return 0;
}

DP_WIN_API int32_t dp_win_set_window_rect(
    uint64_t hwnd_val,
    int32_t x,
    int32_t y,
    int32_t width,
    int32_t height,
    int32_t restore_if_minimized
) {
    HWND hwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(hwnd_val));
    if (!IsWindow(hwnd)) return -1;
    if (restore_if_minimized != 0 && (IsIconic(hwnd) || IsZoomed(hwnd))) {
        ShowWindow(hwnd, SW_RESTORE);
    }
    BOOL ok = SetWindowPos(
        hwnd,
        nullptr,
        x,
        y,
        (std::max)(240, width),
        (std::max)(200, height),
        SWP_NOZORDER | SWP_NOACTIVATE
    );
    return ok ? 0 : -2;
}

DP_WIN_API int32_t dp_win_inject_scroll_phased(
    uint64_t hwnd_val,
    float nx,
    float ny,
    float delta_x,
    float delta_y,
    int32_t is_continuous,
    uint32_t modifiers,
    uint32_t scroll_phase,
    uint32_t momentum_phase
) {
    (void)momentum_phase;
    InputDesktopGuard deskGuard;

    bool shouldWarp = false;
    int32_t sendDx = 0;
    int32_t sendDy = 0;
    {
        std::lock_guard<std::mutex> lock(g_scrollRemainderMutex);
        const ULONGLONG nowMs = GetTickCount64();
        const bool movedEnough = (g_lastScrollWarpNx < 0.0f) ||
            (std::abs(nx - g_lastScrollWarpNx) > 0.004f) ||
            (std::abs(ny - g_lastScrollWarpNy) > 0.004f);
        shouldWarp = (scroll_phase == 1) ||
            (hwnd_val != g_lastScrollWarpHwnd) ||
            movedEnough ||
            (nowMs - g_lastScrollWarpTickMs > 250ULL);
        if (shouldWarp) {
            g_lastScrollWarpHwnd = hwnd_val;
            g_lastScrollWarpNx = nx;
            g_lastScrollWarpNy = ny;
            g_lastScrollWarpTickMs = nowMs;
        }
        if (is_continuous == 0 || scroll_phase == 1) {
            g_scrollRemainderX = 0.0f;
            g_scrollRemainderY = 0.0f;
        }
        const float scale = (is_continuous != 0) ? 4.0f : 120.0f;
        const float accX = delta_x * scale + g_scrollRemainderX;
        const float accY = delta_y * scale + g_scrollRemainderY;
        sendDx = static_cast<int32_t>(std::trunc(accX));
        sendDy = static_cast<int32_t>(std::trunc(accY));
        g_scrollRemainderX = (is_continuous != 0) ? (accX - static_cast<float>(sendDx)) : 0.0f;
        g_scrollRemainderY = (is_continuous != 0) ? (accY - static_cast<float>(sendDy)) : 0.0f;
    }

    if (shouldWarp && dp_win_inject_mouse(hwnd_val, nx, ny, 0, 0, 0, modifiers) != 0) return -1;

    if (sendDy != 0) {
        INPUT inp{};
        inp.type = INPUT_MOUSE;
        inp.mi.dwFlags = MOUSEEVENTF_WHEEL;
        inp.mi.mouseData = static_cast<DWORD>(sendDy);
        SendInput(1, &inp, sizeof(INPUT));
    }
    if (sendDx != 0) {
        INPUT inp{};
        inp.type = INPUT_MOUSE;
        inp.mi.dwFlags = MOUSEEVENTF_HWHEEL;
        inp.mi.mouseData = static_cast<DWORD>(sendDx);
        SendInput(1, &inp, sizeof(INPUT));
    }
    return 0;
}

#else
// Non-Windows fallback stub for static parsing
int32_t dp_win_list_windows(char*, int32_t) { return -1; }
int32_t dp_win_encoder_set_bitrate(DpWinEncoder*, int32_t) { return -1; }
#endif
