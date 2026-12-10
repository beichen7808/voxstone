using System.Text;
using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace VoxStone.Core.Services;

/// <summary>
/// 中文标点补全：和 Mac 版使用同一份 ONNX 模型（CT-Transformer）。
/// 中文 Whisper 输出经常没有标点，这里按字符级别预测逗号/句号/问号/顿号再拼回去。
/// 模型或运行库不可用时原样返回，绝不阻塞出字。
/// </summary>
public sealed class PunctuationRestorer : IDisposable
{
    private const int SegmentSize = 200;

    private readonly string _modelPath;
    private readonly object _lock = new();
    private InferenceSession? _session;
    private string[] _idToToken = Array.Empty<string>();
    private Dictionary<string, int> _tokenToId = new(StringComparer.Ordinal);
    private string[] _punctuations = Array.Empty<string>();
    private int _unkId;
    private int _underscoreId = -1;
    private int _dotId = -1;
    private int _commaId = -1;
    private int _questId = -1;
    private string _inputIds = string.Empty;
    private string _inputLength = string.Empty;
    private string _output = string.Empty;

    public PunctuationRestorer(string modelPath)
    {
        _modelPath = modelPath;
    }

    public string ModelPath => _modelPath;

    /// <summary>给一段没有标点的中文补标点；任何异常都返回原文。</summary>
    public string Restore(string text)
    {
        if (string.IsNullOrWhiteSpace(text) || !File.Exists(_modelPath))
        {
            return text;
        }

        lock (_lock)
        {
            try
            {
                _session ??= Load();

                var cleaned = StripPunctuation(text);
                var tokens = Tokenize(cleaned);
                if (tokens.Count == 0)
                {
                    return text;
                }

                var ids = new int[tokens.Count];
                for (var i = 0; i < tokens.Count; i++)
                {
                    ids[i] = tokens[i].Id;
                }

                var classes = new int[tokens.Count];
                var resultLength = Predict(ids, classes);
                if (resultLength <= 0)
                {
                    return text;
                }

                return Assemble(tokens, classes, resultLength);
            }
            catch (Exception ex)
            {
                AppLog.Warn($"标点补全失败，使用原文：{ex.Message}");
                return text;
            }
        }
    }

    public void Dispose()
    {
        lock (_lock)
        {
            _session?.Dispose();
            _session = null;
        }
    }

    private InferenceSession Load()
    {
        var session = new InferenceSession(_modelPath);
        try
        {
            var metadata = session.ModelMetadata.CustomMetadataMap;
            var tokens = metadata["tokens"].Split('|');
            var puncts = metadata["punctuations"].Split('|');
            var unk = metadata["unk_symbol"];

            _idToToken = tokens;
            _tokenToId = new Dictionary<string, int>(tokens.Length, StringComparer.Ordinal);
            for (var i = 0; i < tokens.Length; i++)
            {
                _tokenToId[tokens[i]] = i;
            }

            _unkId = _tokenToId.TryGetValue(unk, out var unkId) ? unkId : 0;
            _punctuations = puncts;
            for (var i = 0; i < puncts.Length; i++)
            {
                switch (puncts[i])
                {
                    case "_":
                        _underscoreId = i;
                        break;
                    case "。":
                        _dotId = i;
                        break;
                    case "，":
                        _commaId = i;
                        break;
                    case "？":
                        _questId = i;
                        break;
                }
            }

            var inputs = session.InputMetadata.Keys.ToArray();
            _inputIds = inputs[0];
            _inputLength = inputs[1];
            _output = session.OutputMetadata.Keys.First();
            return session;
        }
        catch
        {
            session.Dispose();
            throw;
        }
    }

    private int Predict(int[] ids, int[] classes)
    {
        var session = _session!;
        var resultLength = 0;
        var last = -1;
        var segments = (ids.Length + SegmentSize - 1) / SegmentSize;
        var segmentClasses = new int[SegmentSize];

        for (var s = 0; s < segments; s++)
        {
            var start = s * SegmentSize;
            var end = Math.Min(start + SegmentSize, ids.Length);
            if (last != -1)
            {
                start = last;
            }

            var n = end - start;
            if (n <= 0)
            {
                break;
            }

            RunSegment(session, ids, start, n, segmentClasses);

            var dotIndex = -1;
            var commaIndex = -1;
            for (var k = n - 1; k > 1; k--)
            {
                if (_dotId >= 0 && (segmentClasses[k] == _dotId || segmentClasses[k] == _questId))
                {
                    dotIndex = k;
                    break;
                }

                if (commaIndex == -1 && _commaId >= 0 && segmentClasses[k] == _commaId)
                {
                    commaIndex = k;
                }
            }

            if (dotIndex == -1 && n >= SegmentSize && commaIndex != -1)
            {
                dotIndex = commaIndex;
                segmentClasses[dotIndex] = _dotId;
            }

            if (dotIndex == -1)
            {
                if (last == -1)
                {
                    last = start;
                }

                if (s == segments - 1)
                {
                    dotIndex = n - 1;
                }
            }
            else
            {
                last = start + dotIndex + 1;
            }

            if (dotIndex == -1)
            {
                continue;
            }

            Array.Copy(segmentClasses, 0, classes, resultLength, dotIndex + 1);
            resultLength += dotIndex + 1;
        }

        return resultLength;
    }

    private void RunSegment(InferenceSession session, int[] ids, int offset, int n, int[] classes)
    {
        var idsTensor = new DenseTensor<int>(new[] { 1, n });
        for (var i = 0; i < n; i++)
        {
            idsTensor[0, i] = ids[offset + i];
        }

        var lengthTensor = new DenseTensor<int>(new[] { 1 });
        lengthTensor[0] = n;

        var inputs = new[]
        {
            NamedOnnxValue.CreateFromTensor(_inputIds, idsTensor),
            NamedOnnxValue.CreateFromTensor(_inputLength, lengthTensor),
        };

        using var results = session.Run(inputs);
        var output = results.First().AsTensor<float>();
        var dimensions = output.Dimensions;
        var classCount = dimensions[dimensions.Length - 1];

        for (var i = 0; i < n; i++)
        {
            var best = 0;
            var bestValue = output[0, i, 0];
            for (var c = 1; c < classCount; c++)
            {
                var value = output[0, i, c];
                if (value > bestValue)
                {
                    bestValue = value;
                    best = c;
                }
            }

            classes[i] = best;
        }
    }

    private string Assemble(List<(int Id, string Token)> tokens, int[] classes, int length)
    {
        var builder = new StringBuilder();
        var previousAscii = false;

        for (var i = 0; i < length; i++)
        {
            var token = tokens[i].Token;
            var ascii = token.Length > 0 && token[0] < 0x80;
            if (builder.Length > 0 && previousAscii && ascii)
            {
                builder.Append(' ');
            }

            builder.Append(token);

            var mark = classes[i];
            if (mark != _underscoreId && mark >= 0 && mark < _punctuations.Length)
            {
                builder.Append(_punctuations[mark]);
            }

            previousAscii = ascii;
        }

        return builder.ToString();
    }

    /// <summary>模型只预测标点，输入里原有的标点先去掉，否则会被当成未知字符。</summary>
    private static string StripPunctuation(string text)
    {
        var builder = new StringBuilder(text.Length);
        foreach (var ch in text)
        {
            if (ch is '，' or '。' or '？' or '！' or '、' or '；' or '：' or '…'
                or ',' or '.' or '?' or '!' or ';' or ':')
            {
                continue;
            }

            builder.Append(ch);
        }

        return builder.ToString();
    }

    /// <summary>复刻模型训练时的切词：连续汉字逐字，连续 ASCII 作为一个整体。</summary>
    private List<(int Id, string Token)> Tokenize(string text)
    {
        var result = new List<(int, string)>();
        var index = 0;

        while (index < text.Length)
        {
            while (index < text.Length && char.IsWhiteSpace(text[index]))
            {
                index++;
            }

            if (index >= text.Length)
            {
                break;
            }

            var groupStart = index;
            bool? previousWide = null;

            while (index < text.Length && !char.IsWhiteSpace(text[index]))
            {
                var wide = text[index] >= 0x80;
                if (previousWide.HasValue && wide != previousWide.Value)
                {
                    Emit(result, text, groupStart, index, previousWide.Value);
                    groupStart = index;
                }

                previousWide = wide;
                index++;
            }

            if (previousWide.HasValue && index > groupStart)
            {
                Emit(result, text, groupStart, index, previousWide.Value);
            }
        }

        return result;
    }

    private void Emit(List<(int Id, string Token)> result, string text, int start, int end, bool wide)
    {
        if (wide)
        {
            for (var i = start; i < end; i++)
            {
                var token = text[i].ToString();
                result.Add((Lookup(token), token));
            }

            return;
        }

        var ascii = text[start..end];
        if (ascii.Length > 255)
        {
            ascii = ascii[..255];
        }

        result.Add((Lookup(ascii), ascii));
    }

    private int Lookup(string token) => _tokenToId.TryGetValue(token, out var id) ? id : _unkId;
}
