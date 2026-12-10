using Microsoft.UI.Dispatching;
using Microsoft.UI.Composition;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using System.Runtime.InteropServices;
using VoxStone.Core.Native;
using VoxStone.Core.Services;
using Windows.Graphics;
using Windows.Graphics.Imaging;
using Windows.Storage;
using Windows.Storage.Streams;
using WinRT;
using WinRT.Interop;

namespace VoxStone.App;

/// <summary>
/// 不抢焦点的录音悬浮条：深色磨砂玻璃胶囊 + 九宫格声波闪烁 + 居中文字 + 停止按钮，
/// 外观与 Mac 版对齐。录音时显示在屏幕底部中央，转写结束自动隐藏。
/// </summary>
public sealed partial class OverlayWindow : Window
{
    private readonly DispatcherTimer _timer;
    private readonly Ellipse[] _dots;
    private DispatcherTimer? _hideTimer;
    private float _level;
    private int _diagnosticCaptures;
    private int _framePixelLogs;
    private DesktopAcrylicController? _acrylicController;
    private SystemBackdropConfiguration? _acrylicConfig;

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hwnd);

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);

    [DllImport("user32.dll")]
    private static extern IntPtr GetDC(IntPtr hwnd);

    [DllImport("user32.dll")]
    private static extern int ReleaseDC(IntPtr hwnd, IntPtr hdc);

    [DllImport("gdi32.dll")]
    private static extern uint GetPixel(IntPtr hdc, int x, int y);

    public OverlayWindow()
    {
        InitializeComponent();

        Title = "VoxStone Overlay";

        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsAlwaysOnTop = true;
        presenter.IsResizable = false;
        presenter.IsMaximizable = false;
        presenter.IsMinimizable = false;
        AppWindow.SetPresenter(presenter);
        AppWindow.IsShownInSwitchers = false;

        // 窗口就是胶囊本身：整块窗口铺磨砂背景，避免胶囊外面露出一圈白的。
        // 尺寸按系统缩放换算成物理像素，否则 125% / 150% 缩放下会被裁掉。
        var hwnd = WindowNative.GetWindowHandle(this);
        var scale = GetDpiForWindow(hwnd) / 96.0;
        var width = (int)(440 * scale);
        var height = (int)Math.Round(64 * scale);
        AppWindow.Resize(new SizeInt32(width, height));

        // 磨砂必须是深色的：默认磨砂跟随系统浅色主题，胶囊圆角外那圈会发白。
        EnableDarkAcrylic(hwnd);

        // 系统圆角，让窗口外框也跟着收一点
        var dark = 1;
        DwmSetWindowAttribute(hwnd, 20, ref dark, sizeof(int));
        var corner = 2;
        DwmSetWindowAttribute(hwnd, 33, ref corner, sizeof(int));

        var extendedStyle = Win32.GetWindowLongPtrW(hwnd, Win32.GWL_EXSTYLE).ToInt64();
        Win32.SetWindowLongPtrW(
            hwnd,
            Win32.GWL_EXSTYLE,
            new IntPtr(extendedStyle | Win32.WS_EX_NOACTIVATE | Win32.WS_EX_TOOLWINDOW));

        var rounded = 2; // DWMWCP_ROUND
        Win32.DwmSetWindowAttribute(hwnd, 33, ref rounded, sizeof(int));

        _dots = new[] { Dot1, Dot2, Dot3, Dot4, Dot5, Dot6, Dot7, Dot8, Dot9 };
        _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(120) };
        _timer.Tick += (_, _) => Tick();

        Closed += (_, _) =>
        {
            _acrylicController?.Dispose();
            _acrylicController = null;
        };
    }

    /// <summary>点了悬浮条上的「停止」按钮。</summary>
    public event Action? StopRequested;

    public void ShowRecording()
    {
        _hideTimer?.Stop();
        Label.Text = "正在聆听…";
        Dots.Visibility = Visibility.Visible;
        _level = 0;
        _timer.Start();
        ShowOverlay();
    }

    public void ShowTranscribing()
    {
        _hideTimer?.Stop();
        Label.Text = "正在识别…";
        Dots.Visibility = Visibility.Collapsed;
        _timer.Stop();
        ShowOverlay();
    }

    /// <summary>显示录音中的实时识别文字。</summary>
    public void ShowPartialText(string text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return;
        }

        Label.Text = text;
        Dots.Visibility = Visibility.Visible;
        if (!_timer.IsEnabled)
        {
            _timer.Start();
        }

        ShowOverlay();
        RootGrid.UpdateLayout();
        var scale = RootGrid.XamlRoot?.RasterizationScale ?? 1;
        AppLog.Info(
            $"悬浮条显示实时文字：{text.Length} 字符，窗口 {AppWindow.Size.Width}x{AppWindow.Size.Height}，" +
            $"缩放 {scale:F2}，胶囊 {Pill.ActualWidth:F0}x{Pill.ActualHeight:F0}，" +
            $"文字 {Label.ActualWidth:F0}x{Label.ActualHeight:F0}");
        _ = CaptureForDiagnosticsAsync();
        LogFramePixels();
    }

    public void ShowMessage(string message)
    {
        Label.Text = message;
        Dots.Visibility = Visibility.Collapsed;
        _timer.Stop();
        ShowOverlay();

        _hideTimer?.Stop();
        _hideTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.8) };
        _hideTimer.Tick += (sender, _) =>
        {
            if (sender is DispatcherTimer timer)
            {
                timer.Stop();
            }

            HideOverlay();
        };
        _hideTimer.Start();
    }

    /// <summary>录入音量（0~1），用来控制九宫格闪烁的亮度。</summary>
    public void SetLevel(float level)
    {
        _level = Math.Clamp(level, 0f, 1f);
    }

    public void HideOverlay()
    {
        _hideTimer?.Stop();
        _timer.Stop();
        foreach (var dot in _dots)
        {
            dot.Opacity = 0.3;
        }

        AppWindow.Hide();
    }

    private void Tick()
    {
        var ceiling = 0.5 + 0.5 * _level;
        foreach (var dot in _dots)
        {
            dot.Opacity = 0.15 + 0.85 * Random.Shared.NextDouble() * ceiling;
        }
    }

    private void StopButton_Click(object sender, RoutedEventArgs e)
    {
        StopRequested?.Invoke();
    }

    /// <summary>
    /// 目录里存在 capture.flag 时，把悬浮条渲染成 PNG 存到日志目录，
    /// 用来确认实时文字究竟有没有画出来（最多 3 张）。
    /// </summary>
    private async Task CaptureForDiagnosticsAsync()
    {
        if (_diagnosticCaptures >= 3 ||
            !File.Exists(System.IO.Path.Combine(AppContext.BaseDirectory, "capture.flag")))
        {
            return;
        }

        var index = ++_diagnosticCaptures;
        try
        {
            var bitmap = new RenderTargetBitmap();
            await bitmap.RenderAsync(RootGrid);
            var buffer = await bitmap.GetPixelsAsync();

            var bytes = new byte[buffer.Length];
            using (var reader = DataReader.FromBuffer(buffer))
            {
                reader.ReadBytes(bytes);
            }

            var directory = System.IO.Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "VoxStone", "logs");
            Directory.CreateDirectory(directory);
            var file = System.IO.Path.Combine(directory, $"overlay-{DateTime.Now:HHmmss}-{index}.png");

            File.WriteAllBytes(file, Array.Empty<byte>());
            using var stream = await FileRandomAccessStream.OpenAsync(file, FileAccessMode.ReadWrite);
            var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
            encoder.SetPixelData(
                BitmapPixelFormat.Bgra8,
                BitmapAlphaMode.Premultiplied,
                (uint)bitmap.PixelWidth,
                (uint)bitmap.PixelHeight,
                96,
                96,
                bytes);
            await encoder.FlushAsync();

            AppLog.Info($"诊断截图：{file}（{bitmap.PixelWidth}x{bitmap.PixelHeight}）");
        }
        catch (Exception ex)
        {
            AppLog.Warn($"诊断截图失败：{ex.Message}");
        }
    }

    private void ShowOverlay()
    {
        PositionBottomCenter();
        AppWindow.Show(false);
    }

    /// <summary>
    /// 用深色磨砂：默认的 DesktopAcrylicBackdrop 跟随系统浅色主题，
    /// 胶囊圆角外露出的那圈磨砂就是白的。这里显式指定深色主题。
    /// </summary>
    private void EnableDarkAcrylic(IntPtr hwnd)
    {
        try
        {
            if (DesktopAcrylicController.IsSupported())
            {
                _acrylicConfig = new SystemBackdropConfiguration
                {
                    IsInputActive = true,
                    Theme = SystemBackdropTheme.Dark,
                };
                _acrylicController = new DesktopAcrylicController();
                _acrylicController.SetSystemBackdropConfiguration(_acrylicConfig);
                _acrylicController.AddSystemBackdropTarget(this.As<ICompositionSupportsSystemBackdrop>());
                AppLog.Info("悬浮条使用深色磨砂背景");
                return;
            }
        }
        catch (Exception ex)
        {
            AppLog.Warn($"深色磨砂失败，回退系统磨砂：{ex.Message}");
            _acrylicController?.Dispose();
            _acrylicController = null;
        }

        SystemBackdrop = new DesktopAcrylicBackdrop();
    }

    /// <summary>把窗口四个位置的屏幕像素记到日志，用来确认那圈白框有没有真的消失。</summary>
    private void LogFramePixels()
    {
        if (_framePixelLogs >= 2)
        {
            return;
        }

        var hwnd = WindowNative.GetWindowHandle(this);
        if (!GetWindowRect(hwnd, out var rect))
        {
            return;
        }

        var hdc = GetDC(IntPtr.Zero);
        if (hdc == IntPtr.Zero)
        {
            return;
        }

        try
        {
            var middleX = (rect.Left + rect.Right) / 2;
            var middleY = (rect.Top + rect.Bottom) / 2;
            var samples = new (string Name, int X, int Y)[]
            {
                ("左上", rect.Left + 1, rect.Top + 1),
                ("上边", middleX, rect.Top + 1),
                ("中心", middleX, middleY),
                ("左边", rect.Left + 1, middleY),
            };

            var parts = samples.Select(sample =>
            {
                var pixel = GetPixel(hdc, sample.X, sample.Y);
                var red = (int)(pixel & 0xFF);
                var green = (int)((pixel >> 8) & 0xFF);
                var blue = (int)((pixel >> 16) & 0xFF);
                return $"{sample.Name}=({red},{green},{blue})";
            });

            _framePixelLogs++;
            AppLog.Info("窗口像素：" + string.Join("，", parts));
        }
        finally
        {
            ReleaseDC(IntPtr.Zero, hdc);
        }
    }

    private void PositionBottomCenter()
    {
        var display = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary);
        var workArea = display.WorkArea;
        var size = AppWindow.Size;

        AppWindow.Move(new PointInt32(
            workArea.X + (workArea.Width - size.Width) / 2,
            workArea.Y + workArea.Height - size.Height - 40));
    }
}
