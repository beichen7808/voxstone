namespace VoxStone.Core.Models;

/// <summary>持久化的用户设置，落在 %APPDATA%\VoxStone\settings.json。</summary>
public sealed class AppSettings
{
    /// <summary>全局快捷键，例如 "Ctrl+Alt+K"。</summary>
    public string Hotkey { get; set; } = "Ctrl+Alt+K";

    /// <summary>Whisper 识别语言，锁定中文以避免幻听成日文。</summary>
    public string Language { get; set; } = "zh";

    /// <summary>当前使用的模型文件名。</summary>
    public string ModelName { get; set; } = "ggml-small-q5_1.bin";

    /// <summary>自定义模型目录；为空时使用 %LOCALAPPDATA%\VoxStone\models。</summary>
    public string? ModelDirectory { get; set; }

    /// <summary>输入设备编号，-1 表示系统默认。</summary>
    public int InputDeviceNumber { get; set; } = -1;

    /// <summary>是否随 Windows 登录启动（HKCU\Run）。</summary>
    public bool LaunchAtStartup { get; set; }

    /// <summary>录音时是否显示悬浮提示条。</summary>
    public bool ShowOverlay { get; set; } = true;

    /// <summary>用剪贴板粘贴代替 Unicode 键入，兼容部分不接收 Unicode 输入的应用。</summary>
    public bool UseClipboardPaste { get; set; }

    /// <summary>识别上屏后是否模拟回车，直接发送内容。</summary>
    public bool AutoSend { get; set; }
}
