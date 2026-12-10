using Microsoft.UI.Dispatching;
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

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hwnd);

    [DllImport("user32.dll")]
    private static extern IntPtr CreateRoundRectRgn(int left, int top, int right, int bottom, int width, int height);

    [DllImport("user32.dll")]
    private static extern int SetWindowRgn(IntPtr hwnd, IntPtr region, bool redraw);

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
        SystemBackdrop = new DesktopAcrylicBackdrop();

        // 把窗口本身裁成胶囊：否则圆角外面那圈磨砂背景会露出白边
        var region = CreateRoundRectRgn(0, 0, width + 1, height + 1, height, height);
        SetWindowRgn(hwnd, region, true);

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
