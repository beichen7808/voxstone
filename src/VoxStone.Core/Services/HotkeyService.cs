using System.Runtime.InteropServices;
using VoxStone.Core.Native;

namespace VoxStone.Core.Services;

/// <summary>
/// 基于 RegisterHotKey 的全局快捷键。内部线程创建 message-only 窗口并跑消息循环，
/// 触发时在后台线程抛出 <see cref="HotkeyPressed"/>，调用方需自行切回 UI 线程。
/// </summary>
public sealed class HotkeyService : IDisposable
{
    private const int HotkeyId = 0x5653; // 'VS'

    private readonly ManualResetEventSlim _ready = new(false);
    private Thread? _thread;
    private IntPtr _hwnd;
    private IntPtr _hInstance;
    private Win32.WndProcDelegate? _wndProc;
    private string? _className;
    private bool _disposed;

    public event EventHandler? HotkeyPressed;

    /// <summary>注册失败时的 Win32 错误码；0 表示成功。</summary>
    public int LastError { get; private set; }

    public bool IsRunning => _thread is { IsAlive: true };

    public bool Start(HotkeyGesture gesture)
    {
        if (!OperatingSystem.IsWindows())
        {
            return false;
        }

        Stop();
        LastError = 0;
        _ready.Reset();

        _thread = new Thread(() => Run(gesture))
        {
            IsBackground = true,
            Name = "VoxStone.Hotkey",
        };
        _thread.Start();

        if (!_ready.Wait(TimeSpan.FromSeconds(5)))
        {
            LastError = -1;
            return false;
        }

        return LastError == 0;
    }

    private void Run(HotkeyGesture gesture)
    {
        _className = "VoxStoneHotkey_" + Guid.NewGuid().ToString("N");
        _wndProc = WndProc;
        _hInstance = Win32.GetModuleHandleW(null);

        var windowClass = new Win32.WNDCLASSEX
        {
            cbSize = (uint)Marshal.SizeOf<Win32.WNDCLASSEX>(),
            lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_wndProc),
            hInstance = _hInstance,
            lpszClassName = _className,
        };

        if (Win32.RegisterClassExW(ref windowClass) == 0)
        {
            LastError = Marshal.GetLastWin32Error();
            _ready.Set();
            return;
        }

        _hwnd = Win32.CreateWindowExW(
            0, _className, string.Empty, 0,
            0, 0, 0, 0,
            Win32.HWND_MESSAGE, IntPtr.Zero, _hInstance, IntPtr.Zero);

        if (_hwnd == IntPtr.Zero)
        {
            LastError = Marshal.GetLastWin32Error();
            CleanupClass();
            _ready.Set();
            return;
        }

        if (!Win32.RegisterHotKey(_hwnd, HotkeyId, gesture.Modifiers | Win32.MOD_NOREPEAT, gesture.VirtualKey))
        {
            LastError = Marshal.GetLastWin32Error();
            Win32.DestroyWindow(_hwnd);
            _hwnd = IntPtr.Zero;
            CleanupClass();
            _ready.Set();
            return;
        }

        _ready.Set();

        while (Win32.GetMessageW(out var message, IntPtr.Zero, 0, 0) > 0)
        {
            Win32.TranslateMessage(ref message);
            Win32.DispatchMessageW(ref message);
        }

        Win32.UnregisterHotKey(_hwnd, HotkeyId);
        Win32.DestroyWindow(_hwnd);
        _hwnd = IntPtr.Zero;
        CleanupClass();
    }

    private IntPtr WndProc(IntPtr hWnd, uint message, IntPtr wParam, IntPtr lParam)
    {
        if (message == Win32.WM_HOTKEY && wParam.ToInt32() == HotkeyId)
        {
            try
            {
                HotkeyPressed?.Invoke(this, EventArgs.Empty);
            }
            catch
            {
                // 热键回调中的异常不应终止消息循环。
            }

            return IntPtr.Zero;
        }

        if (message == Win32.WM_CLOSE)
        {
            Win32.PostQuitMessage(0);
            return IntPtr.Zero;
        }

        return Win32.DefWindowProcW(hWnd, message, wParam, lParam);
    }

    private void CleanupClass()
    {
        if (_className is not null)
        {
            Win32.UnregisterClassW(_className, _hInstance);
            _className = null;
        }
    }

    public void Stop()
    {
        var thread = _thread;
        if (thread is null)
        {
            return;
        }

        if (_hwnd != IntPtr.Zero)
        {
            Win32.PostMessageW(_hwnd, Win32.WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
        }

        thread.Join(TimeSpan.FromSeconds(2));
        _thread = null;
        _hwnd = IntPtr.Zero;
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }

        _disposed = true;
        Stop();
        _ready.Dispose();
    }
}
