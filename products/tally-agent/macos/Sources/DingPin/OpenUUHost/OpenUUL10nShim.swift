import Foundation

/// Isolated Simplified-Chinese localization shim for vendored OpenUU (MIT) Host files,
/// avoiding collision with `DingPinCore.L10n`.
enum OpenUUL10n {
    private static let table: [String: String] = [
        "log.level.debug": "全部 (DEBUG+)",
        "log.level.info": "常规 (INFO+)",
        "log.level.warn": "警告 (WARN+)",
        "log.level.error": "仅错误 (ERROR)",
        "tier.lan": "局域网直连",
        "tier.tailscale": "Tailscale 直连",
        "tier.wan_direct": "P2P 直连",
        "tier.wan_relay": "中继保底",
        "device.remote_window": "远程窗口",
        "device.remote_desktop_title": "远程桌面 - %@",
        "power.assertion_reason": "Tally 正在共享远程窗口",
        "log.clipboard_synced_files": "已同步对端文件到剪贴板，可直接 ⌘V 粘贴: %@",
        "log.clipboard_synced_text": "已同步对端文本剪贴板 (%d 字)",
        "log.clipboard_synced_image": "已同步对端图片剪贴板 (%d KB)",
        "log.host_no_main_display": "未找到可共享的主显示器",
        "log.host_desktop_started": "开始传输整台电脑桌面 (%d×%d)",
        "log.host_desktop_failed": "启动整屏桌面传输失败: %@",
        "log.host_desktop_stopped": "已停止整台电脑桌面传输",
        "log.host_window_started": "开始传输窗口: %@ - %@",
        "log.input_pasted_files": "已粘贴拖入文件: %@",
        "log.input_no_ax": "拦截：未授予辅助功能权限，无法执行远程点击/输入",
        "log.input_window_missing": "收到远程输入，但目标窗口不存在 (win=%u)",
        "log.input_injected_text": "注入文本: %@",
        "log.input_closed_preview_esc": "已通过 Esc 原生关闭微信预览窗口 win=%u",
        "log.input_closed_win": "已精准关闭远端窗口 win=%u",
        "log.input_closed_cmdw": "已通过 ⌘W 关闭远端焦点窗口 win=%u",
        "log.input_closed_preview_safe": "已通过 Esc 安全关闭远端预览窗口 win=%u",
        "log.input_injected_click": "注入点击 (%.0f, %.0f) win=%u",
    ]

    static func t(_ key: String) -> String {
        table[key] ?? key
    }

    static func f(_ key: String, _ args: CVarArg...) -> String {
        let template = t(key)
        return withVaList(args) { ptr in
            NSString(format: template, locale: Locale(identifier: "zh_CN"), arguments: ptr) as String
        }
    }
}
