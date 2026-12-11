using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using VoxStone.Core.Models;
using VoxStone.Core.Native;
using VoxStone.Core.Services;
using Windows.System;
using Windows.UI.Core;

namespace VoxStone.App;

public sealed partial class MainWindow : Window
{
    private readonly App _app;
    private readonly List<AudioDeviceInfo> _devices = new();
    private bool _initializing;
    private bool _populated;
    private CancellationTokenSource? _downloadCts;

    public MainWindow()
    {
        InitializeComponent();

        _app = App.Instance;
        Title = "语砚 VoxStone";
        LoadBrandIcons();
        AppWindow.Closing += OnClosing;
        _app.Controller.StatsChanged += () => DispatcherQueue.TryEnqueue(RefreshStats);
        RootGrid.Loaded += (_, _) =>
        {
            ApplyDefaultSize();
            Populate();
        };
    }

    /// <summary>
    /// AppWindow.Resize 收的是物理像素，而构造时窗口还没上屏，GetDpiForWindow 会返回 96，
    /// 125% 缩放下窗口逻辑宽度会被压到 688 导致右侧卡片被裁。等到 Loaded 再用
    /// XamlRoot 上的实际缩放率换算。
    /// </summary>
    private void ApplyDefaultSize()
    {
        var scale = RootGrid.XamlRoot?.RasterizationScale ?? 1.0;
        if (scale <= 0)
        {
            scale = 1.0;
        }

        // 工作区是物理像素，先按缩放率折成逻辑尺寸，再取设计尺寸和屏幕余量的较小值，
        // 避免 900 高的窗口在 1080p/125% 的屏幕上顶出屏幕底部
        var work = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var width = Math.Min(860, work.Width / scale - 32);
        var height = Math.Min(900, work.Height / scale - 32);

        AppWindow.Resize(new Windows.Graphics.SizeInt32(
            (int)Math.Round(width * scale),
            (int)Math.Round(height * scale)));
    }

    /// <summary>从发布目录的 Assets 加载品牌图标，顶栏和关于页共用。</summary>
    private void LoadBrandIcons()
    {
        try
        {
            var path = Path.Combine(AppContext.BaseDirectory, "Assets", "app-icon.png");
            if (!File.Exists(path))
            {
                return;
            }

            var bitmap = new BitmapImage(new Uri(path));
            BrandIcon.Source = bitmap;
            AboutBigIcon.Source = bitmap;
        }
        catch (Exception ex)
        {
            AppLog.Warn($"加载品牌图标失败：{ex.Message}");
        }
    }

    private void Populate()
    {
        if (_populated)
        {
            return;
        }

        _populated = true;
        _initializing = true;

        try
        {
            HotkeyText.Text = _app.Settings.Hotkey;
            HotkeyPillText.Text = _app.Settings.Hotkey;
            var version = typeof(App).Assembly.GetName().Version?.ToString() ?? "-";
            AboutVersionText.Text = "版本 " + version;
            FooterVersionText.Text = version;

            try
            {
                AboutModelPathText.Text = _app.SenseVoice.ModelDirectory;
            }
            catch (Exception ex)
            {
                AppLog.Warn($"读取 SenseVoice 目录失败：{ex.Message}");
                AboutModelPathText.Text = "（无法读取）";
            }

            AboutLogPathText.Text = AppLog.DirectoryPath;

            ModelCombo.DisplayMemberPath = nameof(WhisperModelInfo.DisplayName);
            ModelCombo.ItemsSource = ModelCatalog.All;
            ModelCombo.SelectedItem = ModelCatalog.Find(_app.Settings.ModelName) ?? ModelCatalog.Default;

            _devices.Clear();
            _devices.AddRange(_app.Audio.GetDevices());

            var deviceNames = new List<string> { "系统默认" };
            deviceNames.AddRange(_devices.Select(device => device.Name));
            DeviceCombo.ItemsSource = deviceNames;

            var deviceIndex = 0;
            if (_app.Settings.InputDeviceNumber >= 0)
            {
                var found = _devices.FindIndex(device => device.Number == _app.Settings.InputDeviceNumber);
                if (found >= 0)
                {
                    deviceIndex = found + 1;
                }
            }

            DeviceCombo.SelectedIndex = deviceIndex;
            DeviceCountText.Text = $"{_devices.Count} 个可用输入设备";

            StartupToggle.IsOn = StartupService.IsEnabled();
            OverlayToggle.IsOn = _app.Settings.ShowOverlay;
            ClipboardToggle.IsOn = _app.Settings.UseClipboardPaste;
            AutoSendToggle.IsOn = _app.Settings.AutoSend;
        }
        finally
        {
            _initializing = false;
        }

        RefreshModelStatus();
        RefreshStats();
        ApplyTabSelection("overview");

        if (_app.HotkeyError is not null)
        {
            ShowStatus(_app.HotkeyError, InfoBarSeverity.Error);
        }
    }

    /// <summary>顶栏标签切换：和 Mac 版一样是同一窗口内换页，不弹新窗口。</summary>
    private void Tab_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button button || button.Tag is not string tag)
        {
            return;
        }

        ApplyTabSelection(tag);
    }

    private void ApplyTabSelection(string tag)
    {
        OverviewPage.Visibility = tag == "overview" ? Visibility.Visible : Visibility.Collapsed;
        VoicePage.Visibility = tag == "voice" ? Visibility.Visible : Visibility.Collapsed;
        AboutPage.Visibility = tag == "about" ? Visibility.Visible : Visibility.Collapsed;

        // 选中态对齐 Mac：中性灰底（ink.opacity(0.07)）+ 深色粗体字，强调色只用于图标和数字
        // 注意：这个画刷定义在 RootGrid.Resources 里，不在 Application.Resources，
        // 从 Application.Current.Resources 取会抛 KeyNotFound 直接崩掉窗口
        var selectedBg = (Brush)RootGrid.Resources["TabSelectedBackgroundBrush"];
        var normal = (Brush)Application.Current.Resources["TextFillColorPrimaryBrush"];
        var transparent = new SolidColorBrush(Windows.UI.Color.FromArgb(0, 0, 0, 0));

        foreach (var (button, key) in new[] { (TabOverview, "overview"), (TabVoice, "voice"), (TabAbout, "about") })
        {
            var active = string.Equals(key, tag, StringComparison.Ordinal);
            button.Background = active ? selectedBg : transparent;
            button.Foreground = normal;
            button.FontWeight = active
                ? Microsoft.UI.Text.FontWeights.SemiBold
                : Microsoft.UI.Text.FontWeights.Normal;
        }
    }

    private void ModelCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing || ModelCombo.SelectedItem is not WhisperModelInfo model)
        {
            return;
        }

        if (!string.Equals(_app.Settings.ModelName, model.FileName, StringComparison.Ordinal))
        {
            _app.Settings.ModelName = model.FileName;
            _app.SettingsStore.Save(_app.Settings);
            _app.Whisper.Unload();

            if (_app.Whisper.IsModelAvailable(model.FileName))
            {
                LoadModelInBackground(model.FileName);
            }
        }

        RefreshModelStatus();
    }

    private void DeviceCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing)
        {
            return;
        }

        var index = DeviceCombo.SelectedIndex;
        var number = index <= 0 || index - 1 >= _devices.Count ? -1 : _devices[index - 1].Number;
        _app.Settings.InputDeviceNumber = number;
        _app.SettingsStore.Save(_app.Settings);
    }

    private void StartupToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_initializing)
        {
            return;
        }

        try
        {
            StartupService.SetEnabled(StartupToggle.IsOn);
            _app.Settings.LaunchAtStartup = StartupToggle.IsOn;
            _app.SettingsStore.Save(_app.Settings);
        }
        catch (Exception ex)
        {
            ShowStatus("设置开机启动失败：" + ex.Message, InfoBarSeverity.Error);
        }
    }

    private void OverlayToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_initializing)
        {
            return;
        }

        _app.Settings.ShowOverlay = OverlayToggle.IsOn;
        _app.SettingsStore.Save(_app.Settings);
    }

    private void ClipboardToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_initializing)
        {
            return;
        }

        _app.Settings.UseClipboardPaste = ClipboardToggle.IsOn;
        _app.SettingsStore.Save(_app.Settings);
    }

    private void AutoSendToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_initializing)
        {
            return;
        }

        _app.Settings.AutoSend = AutoSendToggle.IsOn;
        _app.SettingsStore.Save(_app.Settings);
    }

    private void RefreshStats()
    {
        var stats = _app.Stats.Load();
        var today = stats.Day(DateTime.Now);

        var avgPerUse = stats.TotalCount > 0 ? stats.TotalChars / stats.TotalCount : 0;
        var activeDays = stats.Days.Count(day => day.Chars > 0);

        TotalCharsText.Text = stats.TotalChars.ToString();
        TotalCharsCaption.Text = $"平均每次 {avgPerUse} 字";
        TotalSavedText.Text = FormatSaved(UsageStats.SavedSeconds(stats.TotalChars));

        TodayCountText.Text = (today?.Count ?? 0).ToString();
        TodayCountCaption.Text = $"累计 {stats.TotalCount} 次";
        TodayCharsText.Text = (today?.Chars ?? 0).ToString();

        ActiveDaysText.Text = activeDays.ToString();
        AvgPerUseText.Text = avgPerUse.ToString();
        AvgPerUseCaption.Text = $"累计 {stats.TotalCount} 次";
        FooterCountText.Text = $"累计使用 {stats.TotalCount} 次";

        HeroSummaryText.Text = (today?.Count ?? 0) > 0
            ? $"{today!.Count} 次语音输入 · 平均每次 {today.Chars / Math.Max(1, today.Count)} 字"
            : "今天还没有语音输入";

        RefreshWeekChart(stats);
    }

    /// <summary>最近 7 天柱状图，今天的柱子用满不透明度的强调色。</summary>
    private void RefreshWeekChart(UsageStats stats)
    {
        var bars = new[] { Bar1, Bar2, Bar3, Bar4, Bar5, Bar6, Bar7 };
        var labels = new[] { Day1, Day2, Day3, Day4, Day5, Day6, Day7 };
        var weekNames = new[] { "日", "一", "二", "三", "四", "五", "六" };
        var today = DateTime.Now.Date;

        var points = new List<UsageDay?>();
        for (var offset = 6; offset >= 0; offset--)
        {
            var date = today.AddDays(-offset);
            var key = date.ToString("yyyy-MM-dd");
            points.Add(stats.Days.FirstOrDefault(day => day.Date == key));
        }

        var max = Math.Max(1, points.Max(point => point?.Chars ?? 0));
        long weekTotal = 0;

        for (var index = 0; index < bars.Length; index++)
        {
            var chars = points[index]?.Chars ?? 0;
            weekTotal += chars;

            // 最少留 4px 的底座，有数据时按比例长到 56px
            bars[index].Height = chars > 0 ? 6 + chars / (double)max * 50 : 4;
            bars[index].Opacity = index == bars.Length - 1 ? 1.0 : 0.28;

            var date = today.AddDays(index - 6);
            labels[index].Text = index == bars.Length - 1
                ? "今天"
                : weekNames[(int)date.DayOfWeek];
        }

        WeekTotalText.Text = $"共 {weekTotal} 字";
    }

    private static string FormatSaved(double seconds)
    {
        if (seconds <= 0)
        {
            return "0 分钟";
        }

        var minutes = (int)Math.Round(seconds / 60, MidpointRounding.AwayFromZero);
        if (minutes < 1)
        {
            return "<1 分钟";
        }

        if (minutes < 60)
        {
            return $"{minutes} 分钟";
        }

        var hours = minutes / 60;
        var rest = minutes % 60;
        return rest == 0 ? $"{hours} 小时" : $"{hours} 小时 {rest} 分";
    }

    private async void DownloadButton_Click(object sender, RoutedEventArgs e)
    {
        if (ModelCombo.SelectedItem is not WhisperModelInfo model || _app.Whisper.IsModelAvailable(model.FileName))
        {
            return;
        }

        _downloadCts?.Cancel();
        _downloadCts = new CancellationTokenSource();

        DownloadButton.IsEnabled = false;
        DownloadProgress.Visibility = Visibility.Visible;
        DownloadProgress.IsIndeterminate = true;

        var progress = new Progress<double>(value =>
        {
            DownloadProgress.IsIndeterminate = false;
            DownloadProgress.Value = value * 100;
        });

        try
        {
            await _app.Whisper.DownloadModelAsync(model, progress, _downloadCts.Token);
            await _app.Whisper.LoadAsync(model.FileName, _app.Settings.Language);
            ShowStatus("模型下载完成并已加载。", InfoBarSeverity.Success);
        }
        catch (OperationCanceledException)
        {
            ShowStatus("下载已取消。", InfoBarSeverity.Warning);
        }
        catch (Exception ex)
        {
            ShowStatus("下载失败：" + ex.Message, InfoBarSeverity.Error);
        }
        finally
        {
            DownloadProgress.Visibility = Visibility.Collapsed;
            DownloadButton.IsEnabled = true;
            RefreshModelStatus();
        }
    }

    private async void LoadModelInBackground(string fileName)
    {
        try
        {
            await Task.Run(() => _app.Whisper.LoadAsync(fileName, _app.Settings.Language));
            RefreshModelStatus();
        }
        catch (Exception ex)
        {
            ShowStatus("模型加载失败：" + ex.Message, InfoBarSeverity.Error);
        }
    }

    private void RefreshModelStatus()
    {
        // SenseVoice 是主引擎，这里的 Whisper 档位只是模型缺失时的备用，不下载也能正常用
        var senseReady = false;
        try
        {
            senseReady = _app.SenseVoice.IsLoaded;
        }
        catch (Exception ex)
        {
            // 托管程序集没跟上时不能把整个窗口带崩，退化成 Whisper 状态显示
            AppLog.Warn($"读取 SenseVoice 状态失败：{ex.Message}");
        }

        EngineText.Text = senseReady
            ? $"SenseVoice（已就绪）· {_app.SenseVoice.ModelDirectory}"
            : "Whisper（SenseVoice 未就绪，临时回退）";

        // SenseVoice 就绪时把 Whisper 档位整组收起来，避免误以为还在用旧模型
        WhisperFallbackPanel.Visibility = senseReady ? Visibility.Collapsed : Visibility.Visible;

        if (ModelCombo.SelectedItem is not WhisperModelInfo model)
        {
            return;
        }

        var available = _app.Whisper.IsModelAvailable(model.FileName);
        DownloadButton.IsEnabled = !available;

        if (senseReady)
        {
            ModelStatusText.Text = available
                ? "这个 Whisper 模型仅作备用。"
                : "下面的 Whisper 模型可以不下载。";
            return;
        }

        if (!available)
        {
            ModelStatusText.Text = $"尚未下载（约 {model.ApproxBytes / 1024 / 1024} MB）。";
            return;
        }

        ModelStatusText.Text = _app.Whisper.IsModelLoadedFor(model.FileName)
            ? "模型已加载，可以开始使用。"
            : "模型已就绪，将在首次录音时加载。";
    }

    private void ShowStatus(string message, InfoBarSeverity severity)
    {
        StatusBar.Severity = severity;
        StatusBar.Message = message;
        StatusBar.IsOpen = true;
    }

    private void OnClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (_app.IsQuitting)
        {
            return;
        }

        args.Cancel = true;
        sender.Hide();
    }

    private void QuitButton_Click(object sender, RoutedEventArgs e)
    {
        _app.Quit();
    }

    private async void HotkeyButton_Click(object sender, RoutedEventArgs e)
    {
        var captured = new TextBox
        {
            IsReadOnly = true,
            PlaceholderText = "点这里，然后按下想用的组合键",
            FontFamily = new FontFamily("Consolas"),
            FontSize = 16,
        };

        var hint = new TextBlock
        {
            Text = "需要至少一个修饰键：Ctrl / Alt / Shift / Win。",
            Opacity = 0.65,
            TextWrapping = TextWrapping.Wrap,
        };

        var panel = new StackPanel { Spacing = 12 };
        panel.Children.Add(captured);
        panel.Children.Add(hint);

        var dialog = new ContentDialog
        {
            XamlRoot = RootGrid.XamlRoot,
            Title = "修改全局快捷键",
            Content = panel,
            PrimaryButtonText = "保存",
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Primary,
            IsPrimaryButtonEnabled = false,
        };

        HotkeyGesture? candidate = null;

        captured.PreviewKeyDown += (_, args) =>
        {
            args.Handled = true;

            if (IsModifierKey(args.Key))
            {
                return;
            }

            var modifiers = CurrentModifiers();
            if (modifiers == 0)
            {
                hint.Text = "至少要按住 Ctrl / Alt / Shift / Win 之一。";
                candidate = null;
                dialog.IsPrimaryButtonEnabled = false;
                return;
            }

            var gesture = new HotkeyGesture(modifiers, (uint)args.Key);
            var text = gesture.ToString();
            if (!HotkeyGesture.TryParse(text, out var parsed) || parsed != gesture)
            {
                hint.Text = "这个键暂时不支持，换一个试试。";
                candidate = null;
                dialog.IsPrimaryButtonEnabled = false;
                return;
            }

            candidate = gesture;
            captured.Text = text;
            hint.Text = "需要至少一个修饰键：Ctrl / Alt / Shift / Win。";
            dialog.IsPrimaryButtonEnabled = true;
        };

        dialog.Opened += (_, _) => captured.Focus(FocusState.Programmatic);

        if (await dialog.ShowAsync() != ContentDialogResult.Primary || candidate is null)
        {
            return;
        }

        if (_app.TryApplyHotkey(candidate.Value, out var error))
        {
            HotkeyText.Text = candidate.Value.ToString();
            HotkeyPillText.Text = candidate.Value.ToString();
            ShowStatus("全局快捷键已更新为 " + candidate.Value, InfoBarSeverity.Success);
        }
        else
        {
            ShowStatus(error, InfoBarSeverity.Error);
        }
    }

    private static bool IsModifierKey(VirtualKey key) =>
        key is VirtualKey.Control or VirtualKey.Menu or VirtualKey.Shift
            or VirtualKey.LeftWindows or VirtualKey.RightWindows;

    private static uint CurrentModifiers()
    {
        uint modifiers = 0;
        if (IsKeyDown(VirtualKey.Control))
        {
            modifiers |= Win32.MOD_CONTROL;
        }

        if (IsKeyDown(VirtualKey.Menu))
        {
            modifiers |= Win32.MOD_ALT;
        }

        if (IsKeyDown(VirtualKey.Shift))
        {
            modifiers |= Win32.MOD_SHIFT;
        }

        if (IsKeyDown(VirtualKey.LeftWindows) || IsKeyDown(VirtualKey.RightWindows))
        {
            modifiers |= Win32.MOD_WIN;
        }

        return modifiers;
    }

    private static bool IsKeyDown(VirtualKey key) =>
        (InputKeyboardSource.GetKeyStateForCurrentThread(key) & CoreVirtualKeyStates.Down) != 0;
}
