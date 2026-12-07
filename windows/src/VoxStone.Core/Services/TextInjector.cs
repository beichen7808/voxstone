using System.Runtime.InteropServices;
using VoxStone.Core.Native;

namespace VoxStone.Core.Services;

/// <summary>
/// 把识别文本送进当前焦点窗口。优先使用 SendInput + KEYEVENTF_UNICODE（不污染剪贴板），
/// 可选回退到“写剪贴板 + Ctrl+V”。
/// </summary>
public sealed class TextInjector
{
    public static IntPtr GetForegroundWindow() =>
        OperatingSystem.IsWindows() ? Win32.GetForegroundWindow() : IntPtr.Zero;

    public async Task<bool> InjectAsync(
        string text,
        IntPtr targetWindow,
        bool useClipboard,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrEmpty(text) || !OperatingSystem.IsWindows())
        {
            return false;
        }

        if (targetWindow != IntPtr.Zero && Win32.GetForegroundWindow() != targetWindow)
        {
            var restored = Win32.SetForegroundWindow(targetWindow);
            AppLog.Info($"恢复目标窗口：0x{targetWindow.ToInt64():X}，结果={restored}");
            await Task.Delay(80, cancellationToken).ConfigureAwait(false);
        }

        var injected = useClipboard
            ? await PasteFromClipboardAsync(text, cancellationToken).ConfigureAwait(false)
            : SendUnicode(text);

        AppLog.Info($"文本上屏：{text.Length} 字符，方式={(useClipboard ? "clipboard" : "sendinput")}，结果={injected}");
        return injected;
    }

    /// <summary>模拟一次回车键，用于「说完自动发送」。</summary>
    public bool SendEnter()
    {
        if (!OperatingSystem.IsWindows())
        {
            return false;
        }

        var inputs = new[]
        {
            CreateVirtualKeyInput(0x0D, keyUp: false), // Enter
            CreateVirtualKeyInput(0x0D, keyUp: true),
        };

        var sent = Win32.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Win32.INPUT>());
        if (sent != inputs.Length)
        {
            AppLog.Error($"发送回车失败：{sent}/{inputs.Length}，错误码 {Marshal.GetLastWin32Error()}");
            return false;
        }

        return true;
    }

    private static bool SendUnicode(string text)
    {
        const int chunkSize = 128;

        for (var offset = 0; offset < text.Length; offset += chunkSize)
        {
            var length = Math.Min(chunkSize, text.Length - offset);
            var inputs = new Win32.INPUT[length * 2];

            for (var i = 0; i < length; i++)
            {
                var scanCode = text[offset + i];
                inputs[i * 2] = CreateUnicodeInput(scanCode, keyUp: false);
                inputs[i * 2 + 1] = CreateUnicodeInput(scanCode, keyUp: true);
            }

            var sent = Win32.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Win32.INPUT>());
            if (sent != inputs.Length)
            {
                AppLog.Error($"SendInput 部分失败：{sent}/{inputs.Length}，错误码 {Marshal.GetLastWin32Error()}");
                return false;
            }
        }

        return true;
    }

    private static Win32.INPUT CreateUnicodeInput(ushort scanCode, bool keyUp) => new()
    {
        type = Win32.INPUT_KEYBOARD,
        U = new Win32.InputUnion
        {
            ki = new Win32.KEYBDINPUT
            {
                wVk = 0,
                wScan = scanCode,
                dwFlags = Win32.KEYEVENTF_UNICODE | (keyUp ? Win32.KEYEVENTF_KEYUP : 0),
            },
        },
    };

    private static Win32.INPUT CreateVirtualKeyInput(ushort virtualKey, bool keyUp) => new()
    {
        type = Win32.INPUT_KEYBOARD,
        U = new Win32.InputUnion
        {
            ki = new Win32.KEYBDINPUT
            {
                wVk = virtualKey,
                wScan = 0,
                dwFlags = keyUp ? Win32.KEYEVENTF_KEYUP : 0,
            },
        },
    };

    private static async Task<bool> PasteFromClipboardAsync(string text, CancellationToken cancellationToken)
    {
        var previous = Win32.TryGetClipboardText();
        if (!Win32.SetClipboardText(text))
        {
            AppLog.Error("写入剪贴板失败");
            return false;
        }

        try
        {
            var inputs = new[]
            {
                CreateVirtualKeyInput(0x11, keyUp: false), // Ctrl
                CreateVirtualKeyInput(0x56, keyUp: false), // V
                CreateVirtualKeyInput(0x56, keyUp: true),
                CreateVirtualKeyInput(0x11, keyUp: true),
            };
            var sent = Win32.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Win32.INPUT>());
            if (sent != inputs.Length)
            {
                AppLog.Error($"发送粘贴快捷键失败：{sent}/{inputs.Length}，错误码 {Marshal.GetLastWin32Error()}");
            }

            // 给目标应用一点时间完成粘贴，再恢复原剪贴板内容。
            await Task.Delay(200, cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            if (previous is null)
            {
                Win32.ClearClipboard();
            }
            else
            {
                Win32.SetClipboardText(previous);
            }
        }

        return true;
    }
}
