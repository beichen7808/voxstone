using System.Runtime.InteropServices;
using H.NotifyIcon;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using VoxStone.App.Services;
using VoxStone.Core.Models;
using VoxStone.Core.Native;
using VoxStone.Core.Services;

namespace VoxStone.App;

public partial class App : Application
{
    private static Mutex? _instanceMutex;
    private TaskbarIcon? _trayIcon;
    private HotkeyService? _hotkey;
    private MainWindow? _mainWindow;
    private OverlayWindow? _overlay;
    private DispatcherQueue _dispatcherQueue = null!;
    private DateTime _messageUntilUtc;
    private IntPtr _trayMenuWindow;
    private Win32.WndProcDelegate? _trayMenuProc;
    private string? _previewModelName;

    public static App Instance => (App)Current;

    public SettingsStore SettingsStore { get; private set; } = null!;

    public AppSettings Settings { get; private set; } = null!;

    public AudioCaptureService Audio { get; private set; } = null!;

    public WhisperService Whisper { get; private set; } = null!;

    public WhisperService? PreviewWhisper { get; private set; }

    /// <summary>主识别引擎：SenseVoice（sherpa-onnx，CPU）。</summary>
    public SenseVoiceService SenseVoice { get; private set; } = null!;

    public TextInjector Injector { get; private set; } = null!;

    public UsageStatsStore Stats { get; private set; } = null!;

    public RecordingController Controller { get; private set; } = null!;

    public bool IsQuitting { get; private set; }

    public string? HotkeyError { get; private set; }

    public App()
    {
        _instanceMutex = new Mutex(initiallyOwned: true, @"Local\VoxStone.SingleInstance", out var isFirstInstance);
        if (!isFirstInstance)
        {
            Win32.MessageBoxW(IntPtr.Zero,
                "语砚已经在运行，请在系统托盘中查看。",
                "语砚 VoxStone",
                0x00000040);
            Environment.Exit(0);
            return;
        }

        InitializeComponent();

        AppLog.Info($"App 启动：版本 {typeof(App).Assembly.GetName().Version}，OS {Environment.OSVersion.VersionString}，架构 {RuntimeInformation.ProcessArchitecture}");
        UnhandledException += (_, e) => AppLog.Error("WinUI 未处理异常", e.Exception);
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
            AppLog.Error("AppDomain 未处理异常", e.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, e) =>
        {
            AppLog.Error("未观察的任务异常", e.Exception);
            e.SetObserved();
        };
        AppDomain.CurrentDomain.ProcessExit += (_, _) => AppLog.Info("进程退出");
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _dispatcherQueue = DispatcherQueue.GetForCurrentThread();

        SettingsStore = new SettingsStore();
        Settings = SettingsStore.Load();

        // 高精度档从 fp16 的 1.5 GB 换成了 540 MB 的量化 weights，旧配置要跟着迁移，
        // 否则用户设置里存的还是已经下架的 ggml-medium.bin。
        var migratedModel = ModelCatalog.Migrate(Settings.ModelName);
        if (!string.Equals(migratedModel, Settings.ModelName, StringComparison.Ordinal))
        {
            AppLog.Info($"模型迁移：{Settings.ModelName} -> {migratedModel}");
            Settings.ModelName = migratedModel;
            SettingsStore.Save(Settings);
        }

        AppLog.Info($"设置：模型={Settings.ModelName}，语言={Settings.Language}，热键={Settings.Hotkey}，输入设备={Settings.InputDeviceNumber}，剪贴板粘贴={Settings.UseClipboardPaste}，悬浮条={Settings.ShowOverlay}");

        Audio = new AudioCaptureService();
        Whisper = new WhisperService(Settings.ModelDirectory is { Length: > 0 } directory ? directory : null);
        AppLog.Info($"模型目录：{Whisper.ModelDirectory}");

        // 主引擎 SenseVoice 的模型放在独立子目录，和 Whisper 的 ggml 文件并列
        SenseVoice = new SenseVoiceService(Settings.ModelDirectory is { Length: > 0 } senseRoot
            ? Path.Combine(senseRoot, "sensevoice")
            : null);

        // auto 模式会把呼吸声、键盘声识别成韩文/日文，必须按用户设置锁定语种
        SenseVoice.SpeechLanguage = Settings.Language;

        // 预览用的模型：tiny 中文识别质量太差（实测全是错字），
        // 按 small → base → tiny 的顺序挑第一个已下载的。
        // SenseVoice 在就不建 Whisper 预览：一个 190MB 的备胎只会在内存里白占地方。
        var previewCandidates = new[] { "ggml-small-q5_1.bin", "ggml-base-q5_1.bin", "ggml-tiny-q5_1.bin" };
        var previewModel = SenseVoice.IsModelAvailable()
            ? null
            : previewCandidates.FirstOrDefault(Whisper.IsModelAvailable);
        if (previewModel is not null)
        {
            PreviewWhisper = new WhisperService(Whisper.ModelDirectory);
            _previewModelName = previewModel;
        }
        else
        {
            // 一个多余模型都没有时不预览：拿主模型做预览会把 GPU 占死
            AppLog.Info("本次不启用 Whisper 实时预览（SenseVoice 或缺小模型）");
            PreviewWhisper = null;
        }

        Injector = new TextInjector();
        Stats = new UsageStatsStore();
        Controller = new RecordingController(Audio, Whisper, Injector, Settings, Stats, PreviewWhisper, SenseVoice);

        Controller.StateChanged += state => _dispatcherQueue.TryEnqueue(() => ApplyState(state));
        Controller.LevelChanged += level => _dispatcherQueue.TryEnqueue(() => _overlay?.SetLevel(level));
        Controller.Message += message => _dispatcherQueue.TryEnqueue(() => ShowMessage(message));
        Controller.PartialText += text => _dispatcherQueue.TryEnqueue(() => _overlay?.ShowPartialText(text));

        try
        {
            _overlay = new OverlayWindow();
            _overlay.StopRequested += () => _ = Controller.ToggleAsync();
        }
        catch (Exception ex)
        {
            // XAML 资源缺失等问题不应该让整个 App 闪退，至少保留托盘和热键并留下日志
            AppLog.Error($"悬浮条创建失败 HRESULT=0x{ex.HResult:X8}", ex);
            _overlay = null;
        }
        CreateTrayIcon();
        RegisterHotkey();
        PrepareRecognitionEngine();
        EnsurePunctuationModel();

        var silent = args.Arguments?.Contains("--silent", StringComparison.OrdinalIgnoreCase) == true;
        if (!silent || (!SenseVoice.IsModelAvailable() && !Whisper.IsModelAvailable(Settings.ModelName)))
        {
            ShowSettings();
        }
    }

    public void ShowSettings()
    {
        if (_mainWindow is null)
        {
            try
            {
                _mainWindow = new MainWindow();
            }
            catch (Exception ex)
            {
                AppLog.Error($"设置窗口创建失败 HRESULT=0x{ex.HResult:X8}", ex);
                return;
            }
        }

        _mainWindow.AppWindow.Show(true);
        _mainWindow.Activate();
    }

    private void CreateTrayIcon()
    {
        _trayIcon = new TaskbarIcon
        {
            ToolTipText = "语砚 VoxStone",
            IconSource = new BitmapImage(new Uri("ms-appx:///Assets/tray.ico")),
            NoLeftClickDelay = true,
            LeftClickCommand = new RelayCommand(ShowSettings),
            RightClickCommand = new RelayCommand(ShowTrayMenu),
        };

        try
        {
            _trayIcon.ForceCreate();
            AppLog.Info("托盘图标已创建");
        }
        catch (Exception ex)
        {
            AppLog.Error("创建托盘图标失败", ex);
        }
    }

    /// <summary>托盘右键菜单用原生 Win32 弹出，WinUI 的 MenuFlyout 在托盘窗口里点不动。</summary>
    private void ShowTrayMenu()
    {
        var owner = EnsureTrayMenuWindow();
        if (owner == IntPtr.Zero)
        {
            AppLog.Warn("托盘菜单窗口创建失败");
            return;
        }

        var choice = Win32.ShowPopupMenu(owner, new[] { "设置…", "开始 / 停止录音", "退出" });
        AppLog.Info($"托盘菜单选择：{choice}");

        switch (choice)
        {
            case 1:
                ShowSettings();
                break;
            case 2:
                _ = Controller.ToggleAsync();
                break;
            case 3:
                Quit();
                break;
        }
    }

    private IntPtr EnsureTrayMenuWindow()
    {
        if (_trayMenuWindow != IntPtr.Zero)
        {
            return _trayMenuWindow;
        }

        const string className = "VoxStoneTrayMenu";
        var instance = Win32.GetModuleHandleW(null);
        _trayMenuProc = (hwnd, msg, wParam, lParam) => Win32.DefWindowProcW(hwnd, msg, wParam, lParam);

        var windowClass = new Win32.WNDCLASSEX
        {
            cbSize = (uint)Marshal.SizeOf<Win32.WNDCLASSEX>(),
            lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_trayMenuProc),
            hInstance = instance,
            lpszClassName = className,
        };

        Win32.RegisterClassExW(ref windowClass);
        _trayMenuWindow = Win32.CreateWindowExW(
            0, className, string.Empty, 0,
            0, 0, 0, 0,
            IntPtr.Zero, IntPtr.Zero, instance, IntPtr.Zero);

        return _trayMenuWindow;
    }

    private void RegisterHotkey()
    {
        if (!HotkeyGesture.TryParse(Settings.Hotkey, out var gesture))
        {
            gesture = new HotkeyGesture(Win32.MOD_CONTROL | Win32.MOD_ALT, 0x4B);
            Settings.Hotkey = gesture.ToString();
            SettingsStore.Save(Settings);
        }

        StartHotkey(gesture);
    }

    private bool StartHotkey(HotkeyGesture gesture)
    {
        _hotkey = new HotkeyService();
        _hotkey.HotkeyPressed += (_, _) => _dispatcherQueue.TryEnqueue(() => _ = Controller.ToggleAsync());
        AppLog.Info($"注册全局快捷键：{gesture}");

        if (!_hotkey.Start(gesture))
        {
            HotkeyError = $"全局快捷键 {gesture} 注册失败（可能被其他程序占用，错误码 {_hotkey.LastError}）。";
            AppLog.Error(HotkeyError);
            _hotkey.Dispose();
            _hotkey = null;
            return false;
        }

        HotkeyError = null;
        AppLog.Info("全局快捷键注册成功");
        return true;
    }

    /// <summary>更换全局快捷键；注册失败时自动恢复原来的组合。</summary>
    public bool TryApplyHotkey(HotkeyGesture gesture, out string error)
    {
        error = string.Empty;

        if (HotkeyGesture.TryParse(Settings.Hotkey, out var current) && current == gesture)
        {
            return true;
        }

        var previous = Settings.Hotkey;
        _hotkey?.Dispose();
        _hotkey = null;

        if (StartHotkey(gesture))
        {
            Settings.Hotkey = gesture.ToString();
            SettingsStore.Save(Settings);
            return true;
        }

        error = HotkeyError ?? "快捷键注册失败。";
        if (HotkeyGesture.TryParse(previous, out var fallback))
        {
            StartHotkey(fallback);
        }

        return false;
    }

    /// <summary>
    /// 识别引擎：有 SenseVoice 就用它（快、准、自带标点），没有就先按老路子跑 Whisper，
    /// 同时后台把 SenseVoice 的 239MB 模型拉下来，下次启动自动换成它。
    /// </summary>
    private void PrepareRecognitionEngine()
    {
        if (SenseVoice.IsModelAvailable())
        {
            AppLog.Info("识别引擎：SenseVoice");
            _ = Task.Run(async () =>
            {
                try
                {
                    await SenseVoice.LoadAsync().ConfigureAwait(false);
                    await SenseVoice.WarmupAsync().ConfigureAwait(false);
                }
                catch (Exception ex)
                {
                    AppLog.Error("SenseVoice 加载失败，回退 Whisper", ex);
                    PreloadModel();
                }
            });
            return;
        }

        AppLog.Info("SenseVoice 模型缺失，先用 Whisper，后台下载 SenseVoice");
        PreloadModel();

        _ = Task.Run(async () =>
        {
            var ok = await SenseVoice.EnsureModelAsync().ConfigureAwait(false);
            if (!ok)
            {
                AppLog.Warn("SenseVoice 模型下载失败，继续使用 Whisper");
                return;
            }

            try
            {
                await SenseVoice.LoadAsync().ConfigureAwait(false);
                AppLog.Info("SenseVoice 已就绪，下一次录音生效");
            }
            catch (Exception ex)
            {
                AppLog.Error("SenseVoice 加载失败，继续使用 Whisper", ex);
            }
        });
    }

    private void PreloadModel()
    {
        if (!Whisper.IsModelAvailable(Settings.ModelName))
        {
            AppLog.Warn($"模型尚未下载：{Settings.ModelName}");
            LoadPreviewModel();
            return;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                await Whisper.LoadAsync(Settings.ModelName, Settings.Language).ConfigureAwait(false);
                AppLog.Info($"模型预加载完成：{Settings.ModelName}");
                // Vulkan 首次推理要编译着色器，先在这里付掉
                await Whisper.WarmupAsync().ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                // 加载失败会在设置窗口显示状态，这里不打断启动。
                AppLog.Error($"模型预加载失败：{Settings.ModelName}", ex);
            }
            finally
            {
                LoadPreviewModel();
            }
        });
    }

    /// <summary>主模型就绪后再建预览模型，避免两个 whisper_init 撞在 Vulkan 初始化上。</summary>
    private void LoadPreviewModel()
    {
        var preview = PreviewWhisper;
        var name = _previewModelName;
        if (preview is null || name is null || ReferenceEquals(preview, Whisper))
        {
            return;
        }

        _previewModelName = null;
        var language = Settings.Language;
        _ = Task.Run(async () =>
        {
            try
            {
                await preview.LoadAsync(name, language, threads: 2).ConfigureAwait(false);
                AppLog.Info($"预览模型已就绪：{name}");
            }
            catch (Exception ex)
            {
                AppLog.Warn($"预览模型加载失败：{ex.Message}");
            }
        });
    }

    /// <summary>标点模型缺失时后台下载，不阻塞启动；失败则标点功能自动跳过。</summary>
    private void EnsurePunctuationModel()
    {
        if (PunctuationService.IsModelAvailable())
        {
            AppLog.Info("标点模型已就绪");
            // 首次补标点要现场建 ONNX 会话（约半秒），提前在后台做掉
            _ = Task.Run(() => PunctuationService.Warmup());
            return;
        }

        _ = Task.Run(async () =>
        {
            var ok = await PunctuationService.EnsureModelAsync().ConfigureAwait(false);
            AppLog.Info(ok ? "标点模型下载完成" : "标点模型下载失败，本次跳过标点");
        });
    }

    private void ApplyState(RecordingState state)
    {
        switch (state)
        {
            case RecordingState.Recording:
                if (Settings.ShowOverlay)
                {
                    _overlay?.ShowRecording();
                }

                break;
            case RecordingState.Transcribing:
                if (Settings.ShowOverlay)
                {
                    _overlay?.ShowTranscribing();
                }

                break;
            default:
                if (DateTime.UtcNow >= _messageUntilUtc)
                {
                    _overlay?.HideOverlay();
                }

                break;
        }
    }

    private void ShowMessage(string message)
    {
        if (!Settings.ShowOverlay)
        {
            return;
        }

        _messageUntilUtc = DateTime.UtcNow.AddSeconds(1.8);
        _overlay?.ShowMessage(message);
    }

    public void Quit()
    {
        AppLog.Info("用户退出 App");
        IsQuitting = true;

        try
        {
            _hotkey?.Dispose();
        }
        catch
        {
            // 退出流程尽量不抛异常。
        }

        try
        {
            _trayIcon?.Dispose();
        }
        catch
        {
            // 同上。
        }

        _overlay?.Close();
        _mainWindow?.Close();
        Exit();
    }
}
