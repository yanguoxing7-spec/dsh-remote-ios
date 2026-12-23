# DSH phone-remote direct input helper (Windows PowerShell 5.1+).
# Reads one JSON event per stdin line, executes it with Win32 APIs, writes one JSON ack.
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

public static class DshInputNative {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll", SetLastError = true)] public static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll", SetLastError = true)] public static extern void mouse_event(uint dwFlags, uint dx, uint dy, int dwData, UIntPtr dwExtraInfo);
    [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint uCode, uint uMapType);

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public UIntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Explicit, Size = 40)]
    public struct INPUT {
        [FieldOffset(0)] public uint type;
        [FieldOffset(8)] public KEYBDINPUT ki;
    }

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint nInputs, ref INPUT pInputs, int cbSize);

    public static void MouseButton(uint flags) {
        mouse_event(flags, 0, 0, 0, UIntPtr.Zero);
    }

    public static void Wheel(int notches) {
        mouse_event(0x0800, 0, 0, notches * 120, UIntPtr.Zero);
    }

    // SetCursorPos is normally enough. Some remote/DPI desktop states reject it
    // transiently, so fall back to an absolute mouse_event and verify the position.
    public static bool MoveTo(int x, int y, int left, int top, int width, int height) {
        if (SetCursorPos(x, y)) return true;
        int nx = width > 1 ? (int)Math.Round((x - left) * 65535.0 / (width - 1)) : 0;
        int ny = height > 1 ? (int)Math.Round((y - top) * 65535.0 / (height - 1)) : 0;
        nx = Math.Max(0, Math.Min(65535, nx));
        ny = Math.Max(0, Math.Min(65535, ny));
        mouse_event(0x8001, (uint)nx, (uint)ny, 0, UIntPtr.Zero);
        Thread.Sleep(10);
        POINT current;
        if (GetCursorPos(out current) && Math.Abs(current.X - x) <= 2 && Math.Abs(current.Y - y) <= 2) return true;
        mouse_event(0x0001, 1, 1, 0, UIntPtr.Zero);
        Thread.Sleep(5);
        return SetCursorPos(x, y);
    }

    public static void KeyDown(byte vk) {
        byte scan = (byte)MapVirtualKey(vk, 0);
        keybd_event(vk, scan, 0, UIntPtr.Zero);
    }

    public static void KeyUp(byte vk) {
        byte scan = (byte)MapVirtualKey(vk, 0);
        keybd_event(vk, scan, 0x0002, UIntPtr.Zero);
    }

    public static void PressKey(byte vk) {
        KeyDown(vk);
        Thread.Sleep(18);
        KeyUp(vk);
    }

    private static void UnicodeKey(ushort scan, uint flags) {
        INPUT input = new INPUT();
        input.type = 1; // INPUT_KEYBOARD
        input.ki.wVk = 0;
        input.ki.wScan = scan;
        input.ki.dwFlags = flags;
        input.ki.time = 0;
        input.ki.dwExtraInfo = UIntPtr.Zero;
        SendInput(1, ref input, Marshal.SizeOf(typeof(INPUT)));
    }

    // Type arbitrary Unicode text into the foreground window; Enter/Tab are real key presses.
    public static void TypeText(string text) {
        if (text == null) return;
        foreach (char ch in text) {
            if (ch == '\r') continue;
            if (ch == '\n') { PressKey(0x0D); continue; }
            if (ch == '\t') { PressKey(0x09); continue; }
            UnicodeKey(ch, 0x0004); // KEYEVENTF_UNICODE, key down
            Thread.Sleep(1);
            UnicodeKey(ch, 0x0004 | 0x0002); // key up
        }
    }
}
'@

[DshInputNative]::SetProcessDPIAware() | Out-Null

$modMap = @{ ctrl = 0x11; alt = 0x12; shift = 0x10; win = 0x5B }
$keyMap = @{
    escape = 0x1B; esc = 0x1B; tab = 0x09; backspace = 0x08; delete = 0x2E; insert = 0x2D
    enter = 0x0D; return = 0x0D; space = 0x20
    up = 0x26; down = 0x28; left = 0x25; right = 0x27
    home = 0x24; end = 0x23; pageup = 0x21; pagedown = 0x22; win = 0x5B
}
for ($i = 1; $i -le 12; $i++) { $keyMap["f$i"] = 0x6F + $i }
$buttons = @{
    left = @(0x0002, 0x0004)
    right = @(0x0008, 0x0010)
    middle = @(0x0020, 0x0040)
}

function Reply($value) {
    [Console]::Out.WriteLine(($value | ConvertTo-Json -Compress))
    [Console]::Out.Flush()
}

while ($null -ne ($line = [Console]::In.ReadLine())) {
    $id = $null
    try {
        $e = $line | ConvertFrom-Json
        $id = $e.id
        switch ([string]$e.type) {
            'move' {
                $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
                $x = [int][Math]::Round($b.Left + [double]$e.x * [Math]::Max(0, $b.Width - 1))
                $y = [int][Math]::Round($b.Top + [double]$e.y * [Math]::Max(0, $b.Height - 1))
                if (-not [DshInputNative]::MoveTo($x, $y, $b.Left, $b.Top, $b.Width, $b.Height)) { throw 'pointer move failed' }
            }
            'button' {
                $pair = $buttons[[string]$e.button]
                if ($null -eq $pair) { throw 'invalid button' }
                $down = [uint32]$pair[0]
                $up = [uint32]$pair[1]
                switch ([string]$e.action) {
                    'down' { [DshInputNative]::MouseButton($down) }
                    'up' { [DshInputNative]::MouseButton($up) }
                    'click' {
                        [DshInputNative]::MouseButton($down)
                        Start-Sleep -Milliseconds 18
                        [DshInputNative]::MouseButton($up)
                    }
                    'double' {
                        [DshInputNative]::MouseButton($down)
                        Start-Sleep -Milliseconds 18
                        [DshInputNative]::MouseButton($up)
                        Start-Sleep -Milliseconds 75
                        [DshInputNative]::MouseButton($down)
                        Start-Sleep -Milliseconds 18
                        [DshInputNative]::MouseButton($up)
                    }
                    default { throw 'invalid mouse action' }
                }
            }
            'wheel' { [DshInputNative]::Wheel([int]$e.deltaY) }
            'text' { [DshInputNative]::TypeText([string]$e.text) }
            'key' {
                $k = [string]$e.key
                $vk = $null
                if ($keyMap.ContainsKey($k)) { $vk = [int]$keyMap[$k] }
                elseif ($k.Length -eq 1 -and $k -match '^[a-z0-9]$') { $vk = [int][Char]::ToUpperInvariant($k[0]) }
                else { throw 'invalid key' }

                $mods = New-Object System.Collections.Generic.List[byte]
                foreach ($name in @($e.modifiers)) {
                    $canonical = [string]$name
                    if (-not $modMap.ContainsKey($canonical)) { throw 'invalid modifier' }
                    if (-not $mods.Contains([byte]$modMap[$canonical])) { $mods.Add([byte]$modMap[$canonical]) }
                }
                foreach ($mf in $mods) { [DshInputNative]::KeyDown($mf) }
                if ($mods.Count -gt 0) { Start-Sleep -Milliseconds 25 }
                [DshInputNative]::PressKey([byte]$vk)
                for ($mi = $mods.Count - 1; $mi -ge 0; $mi--) { [DshInputNative]::KeyUp($mods[$mi]) }
            }
            default { throw 'unsupported input type' }
        }
        Reply ([ordered]@{ ok = $true; id = $id })
    } catch {
        Reply ([ordered]@{ ok = $false; id = $id; error = $_.Exception.Message })
    }
}
