using System;
using System.ComponentModel;
using System.Drawing;
using System.IO;
using System.Windows.Forms;

namespace DingPin.Windows.Services;

/// <summary>
/// Manages the Windows System Tray icon (<c>DingPinTrayLight.ico</c> / <c>DingPinTrayDark.ico</c>)
/// and localized quick menu for Tally Agent.
/// </summary>
public sealed class TrayIconService : IDisposable
{
    private readonly NotifyIcon _notifyIcon;
    private readonly ContextMenuStrip _menu;
    private readonly Icon _ownedIcon;
    private readonly bool _ownsIconHandle;
    private readonly PropertyChangedEventHandler _l10nHandler;
    private readonly ToolStripMenuItem _openHomeItem = new();
    private readonly ToolStripMenuItem _capsuleItem = new();
    private readonly ToolStripMenuItem _privacyItem = new();
    private readonly ToolStripMenuItem _settingsItem = new();
    private readonly ToolStripMenuItem _quitItem = new();

    public event Action? OpenHomeRequested;
    public event Action? RemindersRequested;
    public event Action? ToggleCapsuleRequested;
    public event Action? TogglePrivacyCurtainRequested;
    public event Action? OpenSettingsRequested;
    public event Action? QuitRequested;

    public TrayIconService()
    {
        (_ownedIcon, _ownsIconHandle) = LoadTrayIcon();
        _notifyIcon = new NotifyIcon
        {
            Visible = true,
            Text = "Tally Agent",
            Icon = _ownedIcon
        };

        _menu = new ContextMenuStrip();
        _openHomeItem.Click += (_, _) => OpenHomeRequested?.Invoke();
        _capsuleItem.Click += (_, _) => ToggleCapsuleRequested?.Invoke();
        _privacyItem.Click += (_, _) => TogglePrivacyCurtainRequested?.Invoke();
        _settingsItem.Click += (_, _) => OpenSettingsRequested?.Invoke();
        _quitItem.Click += (_, _) => QuitRequested?.Invoke();

        _menu.Items.AddRange(new ToolStripItem[]
        {
            _openHomeItem,
            _capsuleItem,
            _privacyItem,
            new ToolStripSeparator(),
            _settingsItem,
            _quitItem
        });

        _notifyIcon.ContextMenuStrip = _menu;
        _notifyIcon.BalloonTipClicked += (_, _) => RemindersRequested?.Invoke();
        _notifyIcon.DoubleClick += (_, _) => OpenHomeRequested?.Invoke();

        _l10nHandler = (_, _) => RefreshLabels();
        L10nService.Instance.PropertyChanged += _l10nHandler;
        RefreshLabels();
    }

    internal void AgentNotice(string message) => _notifyIcon.ShowBalloonTip(5000, "Tally Agent", message, ToolTipIcon.Info);

    public void SetCapsuleVisible(bool visible) => _capsuleItem.Checked = visible;

    public void RefreshLabels()
    {
        var l10n = L10nService.Instance;
        _openHomeItem.Text = l10n.Get("bot.home", "Tally Agent");
        _capsuleItem.Text = l10n.Get("settings.compact.show_capsule", "Show Desktop Capsule");
        _privacyItem.Text = l10n["menubar.privacy_curtain"];
        _settingsItem.Text = l10n["menubar.settings"];
        _quitItem.Text = l10n["menubar.quit"];
    }

    private static (Icon Icon, bool Owned) LoadTrayIcon()
    {
        var isDarkTaskbar = ThemeService.IsWindowsDarkModePreferred();
        var iconName = isDarkTaskbar ? "DingPinTrayLight.ico" : "DingPinTrayDark.ico";
        var path = Path.Combine(AppContext.BaseDirectory, "Resources", iconName);
        if (File.Exists(path))
        {
            return (new Icon(path), true);
        }
        var fallback = Path.Combine(AppContext.BaseDirectory, "Resources", "DingPin.ico");
        if (File.Exists(fallback))
        {
            return (new Icon(fallback), true);
        }
        return (SystemIcons.Application, false);
    }

    public void Dispose()
    {
        L10nService.Instance.PropertyChanged -= _l10nHandler;
        _notifyIcon.Visible = false;
        _notifyIcon.ContextMenuStrip = null;
        _notifyIcon.Dispose();
        _menu.Dispose();
        if (_ownsIconHandle)
        {
            _ownedIcon.Dispose();
        }
    }
}
