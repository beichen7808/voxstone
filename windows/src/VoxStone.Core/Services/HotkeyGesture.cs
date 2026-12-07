using VoxStone.Core.Native;

namespace VoxStone.Core.Services;

/// <summary>可解析为 Win32 RegisterHotKey 参数的快捷键组合。</summary>
public readonly record struct HotkeyGesture(uint Modifiers, uint VirtualKey)
{
    public static bool TryParse(string? text, out HotkeyGesture gesture)
    {
        gesture = default;
        if (string.IsNullOrWhiteSpace(text))
        {
            return false;
        }

        var parts = text.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (parts.Length < 2)
        {
            return false;
        }

        uint modifiers = 0;
        for (var i = 0; i < parts.Length - 1; i++)
        {
            switch (parts[i].ToLowerInvariant())
            {
                case "ctrl":
                case "control":
                    modifiers |= Win32.MOD_CONTROL;
                    break;
                case "alt":
                case "option":
                    modifiers |= Win32.MOD_ALT;
                    break;
                case "shift":
                    modifiers |= Win32.MOD_SHIFT;
                    break;
                case "win":
                case "windows":
                case "cmd":
                case "meta":
                    modifiers |= Win32.MOD_WIN;
                    break;
                default:
                    return false;
            }
        }

        if (modifiers == 0 || !TryParseKey(parts[^1], out var virtualKey))
        {
            return false;
        }

        gesture = new HotkeyGesture(modifiers, virtualKey);
        return true;
    }

    private static bool TryParseKey(string token, out uint virtualKey)
    {
        virtualKey = 0;

        if (token.Length == 1)
        {
            var key = char.ToUpperInvariant(token[0]);
            if (key is >= 'A' and <= 'Z' or >= '0' and <= '9')
            {
                virtualKey = key;
                return true;
            }

            virtualKey = key switch
            {
                '`' => 0xC0,
                '-' => 0xBD,
                '=' => 0xBB,
                '[' => 0xDB,
                ']' => 0xDD,
                '\\' => 0xDC,
                ';' => 0xBA,
                '\'' => 0xDE,
                ',' => 0xBC,
                '.' => 0xBE,
                '/' => 0xBF,
                _ => 0,
            };

            return virtualKey != 0;
        }

        if ((token.Length is 2 or 3) && char.ToUpperInvariant(token[0]) == 'F'
            && int.TryParse(token.AsSpan(1), out var number)
            && number is >= 1 and <= 24)
        {
            virtualKey = (uint)(0x6F + number);
            return true;
        }

        virtualKey = token.ToLowerInvariant() switch
        {
            "space" or "空格" => 0x20,
            "enter" or "return" or "回车" => 0x0D,
            "tab" => 0x09,
            "esc" or "escape" => 0x1B,
            "backspace" => 0x08,
            "delete" or "del" => 0x2E,
            "insert" => 0x2D,
            "home" => 0x24,
            "end" => 0x23,
            "pageup" => 0x21,
            "pagedown" => 0x22,
            "up" => 0x26,
            "down" => 0x28,
            "left" => 0x25,
            "right" => 0x27,
            _ => 0,
        };

        return virtualKey != 0;
    }

    private static string KeyName(uint virtualKey)
    {
        if (virtualKey is >= 'A' and <= 'Z' or >= '0' and <= '9')
        {
            return ((char)virtualKey).ToString();
        }

        if (virtualKey is >= 0x70 and <= 0x87)
        {
            return "F" + (virtualKey - 0x6F);
        }

        return virtualKey switch
        {
            0x20 => "Space",
            0x0D => "Enter",
            0x09 => "Tab",
            0x1B => "Esc",
            0x08 => "Backspace",
            0x2E => "Delete",
            0x2D => "Insert",
            0x24 => "Home",
            0x23 => "End",
            0x21 => "PageUp",
            0x22 => "PageDown",
            0x26 => "Up",
            0x28 => "Down",
            0x25 => "Left",
            0x27 => "Right",
            0xC0 => "`",
            0xBD => "-",
            0xBB => "=",
            0xDB => "[",
            0xDD => "]",
            0xDC => "\\",
            0xBA => ";",
            0xDE => "'",
            0xBC => ",",
            0xBE => ".",
            0xBF => "/",
            _ => "0x" + virtualKey.ToString("X2"),
        };
    }

    public override string ToString()
    {
        var builder = new System.Text.StringBuilder();
        if ((Modifiers & Win32.MOD_CONTROL) != 0) builder.Append("Ctrl+");
        if ((Modifiers & Win32.MOD_ALT) != 0) builder.Append("Alt+");
        if ((Modifiers & Win32.MOD_SHIFT) != 0) builder.Append("Shift+");
        if ((Modifiers & Win32.MOD_WIN) != 0) builder.Append("Win+");
        builder.Append(KeyName(VirtualKey));
        return builder.ToString();
    }
}
