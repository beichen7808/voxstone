using System.Diagnostics;
using System.Text;
using VoxStone.Core.Models;
using VoxStone.Core.Services;

// 模型自测 / 测速小工具：不依赖 WinUI，可以在没有桌面的会话里直接跑，
// 用来确认某个模型在 Vulkan 后端能否加载、转写要多久。
//
//   VoxWhisperProbe --models <模型目录> [--model <文件名>] [--audio <wav>] [--cpu]
//
// 原生崩溃会直接带走进程，所以建议一个模型跑一次，由外部脚本收集退出码。

Console.OutputEncoding = Encoding.UTF8;

string? modelsDir = null;
string? onlyModel = null;
string? audioPath = null;
var forceCpu = false;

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
    }
}

modelsDir ??= Path.Combine(
    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
    "VoxStone",
    "models");

WhisperService.ForceCpuBackend = forceCpu;

byte[]? wav = null;
var audioSeconds = 0.0;
if (!string.IsNullOrEmpty(audioPath) && File.Exists(audioPath))
{
    wav = File.ReadAllBytes(audioPath);
    audioSeconds = Math.Max(0, wav.Length - 44) / 32000.0;
}

Console.WriteLine($"PROBE models={modelsDir} cpu={forceCpu} audio={audioPath ?? "none"} {audioSeconds:F1}s");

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

        watch.Restart();
        var raw = service.TranscribeAsync(wav).GetAwaiter().GetResult();
        var decodeMs = watch.ElapsedMilliseconds;

        watch.Restart();
        var text = PunctuationService.TryRestore(TextPostProcessor.Clean(raw));
        var punctMs = watch.ElapsedMilliseconds;

        var rtf = audioSeconds > 0 ? decodeMs / 1000.0 / audioSeconds : 0;
        Console.WriteLine(
            $"RUN {name} audio={audioSeconds:F1}s decode={decodeMs}ms punct={punctMs}ms " +
            $"chars={text.Length} rtf={rtf:F2}x");
        Console.WriteLine($"TEXT {text}");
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
