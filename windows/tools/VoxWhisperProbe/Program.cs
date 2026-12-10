using System.Diagnostics;
using System.Text;
using VoxStone.Core.Models;
using VoxStone.Core.Services;

// 模型自测 / 测速小工具：不依赖 WinUI，可以在没有桌面的会话里直接跑，
// 用来确认某个模型在 Vulkan 后端能否加载、转写要多久。
//
//   VoxWhisperProbe --models <模型目录> [--model <文件名>] [--audio <wav>] [--cpu]
//   VoxWhisperProbe --models <模型目录> --audio <wav> --sense [--sense-dir <目录>]
//
// 原生崩溃会直接带走进程，所以建议一个模型跑一次，由外部脚本收集退出码。

Console.OutputEncoding = Encoding.UTF8;

string? modelsDir = null;
string? onlyModel = null;
string? audioPath = null;
string? senseDir = null;
var forceCpu = false;
var sense = false;

for (var i = 0; i < args.Length; i++)
{
    switch (args[i])
    {
        case "--models":
            modelsDir = ++i < args.Length ? args[i] : null;
            break;
        case "--model":
            onlyModel = ++i < args.Length ? args[i] : null;
            break;
        case "--audio":
            audioPath = ++i < args.Length ? args[i] : null;
            break;
        case "--cpu":
            forceCpu = true;
            break;
        case "--sense":
            sense = true;
            break;
        case "--sense-dir":
            senseDir = ++i < args.Length ? args[i] : null;
            break;
    }
}

modelsDir ??= Path.Combine(
    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
    "VoxStone",
    "models");

WhisperService.ForceCpuBackend = forceCpu;
if (forceCpu)
{
    Whisper.net.LibraryLoader.RuntimeOptions.RuntimeLibraryOrder =
        new List<Whisper.net.LibraryLoader.RuntimeLibrary>
        {
            Whisper.net.LibraryLoader.RuntimeLibrary.Cpu,
        };
}

byte[]? wav = null;
var audioSeconds = 0.0;
if (!string.IsNullOrEmpty(audioPath) && File.Exists(audioPath))
{
    wav = File.ReadAllBytes(audioPath);
    audioSeconds = Math.Max(0, wav.Length - 44) / 32000.0;
}

Console.WriteLine($"PROBE models={modelsDir} cpu={forceCpu} audio={audioPath ?? "none"} {audioSeconds:F1}s");

// SenseVoice 自测：加载耗时、整段耗时、以及 5 秒预览窗口的耗时（决定悬浮条刷新节奏）
if (sense)
{
    var dir = senseDir ?? Path.Combine(modelsDir, "sensevoice");
    var voice = new SenseVoiceService(dir);
    Console.WriteLine($"SENSE dir={dir} available={voice.IsModelAvailable()}");
    if (!voice.IsModelAvailable())
    {
        Console.WriteLine("SENSE-SKIP not-found");
        return;
    }

    try
    {
        var loadWatch = Stopwatch.StartNew();
        await voice.LoadAsync();
        Console.WriteLine($"SENSE-LOAD {loadWatch.ElapsedMilliseconds}ms");

        if (wav is not null && wav.Length > 44)
        {
            var pcm = new byte[wav.Length - 44];
            Buffer.BlockCopy(wav, 44, pcm, 0, pcm.Length);

            for (var pass = 1; pass <= 2; pass++)
            {
                var runWatch = Stopwatch.StartNew();
                var text = TextPostProcessor.Clean(await voice.TranscribePcmAsync(pcm));
                var ms = runWatch.ElapsedMilliseconds;
                var rtf = audioSeconds > 0 ? ms / 1000.0 / audioSeconds : 0;
                Console.WriteLine(
                    $"SENSE-RUN pass={pass} audio={audioSeconds:F1}s decode={ms}ms chars={text.Length} rtf={rtf:F3}x");
                if (pass == 2)
                {
                    Console.WriteLine($"SENSE-TEXT {text}");
                }
            }

            var windowBytes = Math.Min(pcm.Length, 32000 * 5);
            var slice = pcm[^windowBytes..];
            for (var run = 1; run <= 3; run++)
            {
                var previewWatch = Stopwatch.StartNew();
                var text = TextPostProcessor.Clean(await voice.TranscribePcmAsync(slice));
                Console.WriteLine(
                    $"SENSE-PREVIEW run={run} audio={windowBytes / 32000.0:F1}s " +
                    $"decode={previewWatch.ElapsedMilliseconds}ms chars={text.Length}");
            }
        }
    }
    catch (Exception ex)
    {
        Console.WriteLine($"SENSE-FAIL {ex.GetType().Name}: {ex.Message}");
    }
    finally
    {
        voice.Dispose();
    }

    Console.WriteLine("PROBE-DONE");
    return;
}

var targets = onlyModel is not null
    ? new[] { onlyModel }
    : ModelCatalog.All.Select(m => m.FileName).ToArray();

foreach (var name in targets)
{
    var path = Path.Combine(modelsDir, name);
    if (!File.Exists(path))
    {
        Console.WriteLine($"SKIP {name} not-found");
        continue;
    }

    var service = new WhisperService(modelsDir);
    try
    {
        var watch = Stopwatch.StartNew();
        service.LoadAsync(name, "zh").GetAwaiter().GetResult();
        Console.WriteLine(
            $"LOAD {name} backend={Whisper.net.LibraryLoader.RuntimeOptions.LoadedLibrary} {watch.ElapsedMilliseconds}ms");

        if (wav is null)
        {
            continue;
        }

        // 同一段音频连跑两遍：第一次包含 Vulkan 着色器编译（很贵），
        // 第二遍才是真正的稳态出字速度。
        for (var pass = 1; pass <= 2; pass++)
        {
            watch.Restart();
            var raw = service.TranscribeAsync(wav).GetAwaiter().GetResult();
            var decodeMs = watch.ElapsedMilliseconds;

            var rtf = audioSeconds > 0 ? decodeMs / 1000.0 / audioSeconds : 0;
            var clean = TextPostProcessor.Clean(raw);
            Console.WriteLine(
                $"RUN {name} pass={pass} audio={audioSeconds:F1}s decode={decodeMs}ms " +
                $"chars={clean.Length} rtf={rtf:F2}x");

            if (pass == 2)
            {
                watch.Restart();
                var text = PunctuationService.TryRestore(clean);
                Console.WriteLine($"PUNCT {name} {watch.ElapsedMilliseconds}ms");
                Console.WriteLine($"TEXT {text}");
            }
        }
    }
    catch (Exception ex)
    {
        Console.WriteLine($"FAIL {name} {ex.GetType().Name}: {ex.Message}");
    }
    finally
    {
        service.Dispose();
    }
}

Console.WriteLine("PROBE-DONE");
