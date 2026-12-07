using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VoxStone.Core.Models;
using VoxStone.Core.Services;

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
        AppWindow.Resize(new Windows.Graphics.SizeInt32(680, 800));
        AppWindow.Closing += OnClosing;
        RootGrid.Loaded += (_, _) => Populate();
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

            StartupToggle.IsOn = StartupService.IsEnabled();
            OverlayToggle.IsOn = _app.Settings.ShowOverlay;
            ClipboardToggle.IsOn = _app.Settings.UseClipboardPaste;
        }
        finally
        {
            _initializing = false;
        }

        RefreshModelStatus();

        if (_app.HotkeyError is not null)
        {
            ShowStatus(_app.HotkeyError, InfoBarSeverity.Error);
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
        if (ModelCombo.SelectedItem is not WhisperModelInfo model)
        {
            return;
        }

        var available = _app.Whisper.IsModelAvailable(model.FileName);
        DownloadButton.IsEnabled = !available;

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
}
