using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using VoxStone.Core.Native;
using Windows.Graphics;
using WinRT.Interop;

namespace VoxStone.App;

/// <summary>
/// 不抢焦点的录音悬浮条：WS_EX_NOACTIVATE + AppWindow.Show(false)，
/// 录音时显示在屏幕底部中央，转写结束自动隐藏。
/// </summary>
public sealed partial class OverlayWindow : Window
{
    private readonly DispatcherTimer _timer;
    private readonly Rectangle[] _bars;
    private DispatcherTimer? _hideTimer;
    private int _pulse;
    private bool _expanded;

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
        AppWindow.Resize(new SizeInt32(288, 76));

        SystemBackdrop = new DesktopAcrylicBackdrop();

        var hwnd = WindowNative.GetWindowHandle(this);
        var extendedStyle = Win32.GetWindowLongPtrW(hwnd, Win32.GWL_EXSTYLE).ToInt64();
        Win32.SetWindowLongPtrW(
            hwnd,
            Win32.GWL_EXSTYLE,
            new IntPtr(extendedStyle | Win32.WS_EX_NOACTIVATE | Win32.WS_EX_TOOLWINDOW));

        var rounded = 2; // DWMWCP_ROUND
        Win32.DwmSetWindowAttribute(hwnd, 33, ref rounded, sizeof(int));

        _bars = new[] { Bar1, Bar2, Bar3, Bar4, Bar5 };
        _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(70) };
        _timer.Tick += (_, _) => Tick();
    }

    public void ShowRecording()
    {
        _hideTimer?.Stop();
        StatusText.Text = "正在聆听…";
        Dot.Visibility = Visibility.Visible;
        PartialText.Text = string.Empty;
        PartialText.Visibility = Visibility.Collapsed;
        SetExpanded(false);
        _pulse = 0;
        _timer.Start();
        ShowOverlay();
    }

    public void ShowTranscribing()
    {
        _hideTimer?.Stop();
        StatusText.Text = "正在识别…";
        Dot.Visibility = Visibility.Collapsed;
        _timer.Stop();
        ResetBars();
        ShowOverlay();
    }

    /// <summary>显示录音中的实时识别文字，并把悬浮条展开成两行。</summary>
    public void ShowPartialText(string text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return;
        }

        PartialText.Text = text;
        PartialText.Visibility = Visibility.Visible;
        SetExpanded(true);
        ShowOverlay();
    }

    public void ShowMessage(string message)
    {
        StatusText.Text = message;
        PartialText.Text = string.Empty;
        PartialText.Visibility = Visibility.Collapsed;
        SetExpanded(false);
        _timer.Stop();
        ResetBars();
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

    public void SetLevel(float level)
    {
        for (var i = 0; i < _bars.Length; i++)
        {
            var factor = Math.Clamp(level - i * 0.1f, 0f, 1f);
            _bars[i].Height = 6 + 18 * factor;
        }
    }

    public void HideOverlay()
    {
        _hideTimer?.Stop();
        _timer.Stop();
        ResetBars();
        PartialText.Text = string.Empty;
        PartialText.Visibility = Visibility.Collapsed;
        SetExpanded(false);
        AppWindow.Hide();
    }

    private void Tick()
    {
        _pulse = (_pulse + 1) % 10;
        Dot.Opacity = 0.45 + 0.55 * Math.Abs(5 - _pulse) / 5.0;
    }

    private void ResetBars()
    {
        foreach (var bar in _bars)
        {
            bar.Height = 6;
        }

        Dot.Opacity = 1;
    }

    private void ShowOverlay()
    {
        PositionBottomCenter();
        AppWindow.Show(false);
    }

    /// <summary>有实时文字时把悬浮条加宽加高，收起时恢复成胶囊尺寸。</summary>
    private void SetExpanded(bool expanded)
    {
        if (_expanded == expanded)
        {
            return;
        }

        _expanded = expanded;
        AppWindow.Resize(expanded ? new SizeInt32(560, 116) : new SizeInt32(288, 76));
        PositionBottomCenter();
    }

    private void PositionBottomCenter()
    {
        var display = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary);
        var workArea = display.WorkArea;
        var size = AppWindow.Size;

        AppWindow.Move(new PointInt32(
            workArea.X + (workArea.Width - size.Width) / 2,
            workArea.Y + workArea.Height - size.Height - 110));
    }
}
