using System;
using System.IO;

namespace XlaBoot;

/// <summary>
/// Masks the game session token in logs. The token is a launch argument (DEV.TestSID=...), so Wine's log and Dalamud's
/// injector log both record it. Works on bytes, so a log of any size streams through and everything else stays exact.
/// </summary>
public sealed class LogRedactor
{
    private static ReadOnlySpan<byte> Key => "TestSID="u8;
    private static ReadOnlySpan<byte> Mask => "***"u8;

    // Both carry over between calls: a token can straddle two reads.
    private int _matched;
    private bool _inToken;

    public static void Copy(Stream input, Stream output)
    {
        var redactor = new LogRedactor();
        var buffer = new byte[81920];
        using var masked = new MemoryStream();
        int read;
        while ((read = input.Read(buffer)) > 0)
        {
            masked.SetLength(0);
            redactor.Write(buffer.AsSpan(0, read), masked);
            output.Write(masked.GetBuffer(), 0, (int)masked.Length);
        }
    }

    public static byte[] Redact(ReadOnlySpan<byte> log)
    {
        using var masked = new MemoryStream(log.Length);
        new LogRedactor().Write(log, masked);
        return masked.ToArray();
    }

    private void Write(ReadOnlySpan<byte> log, MemoryStream output)
    {
        while (!log.IsEmpty)
        {
            if (!_inToken && _matched == 0)
            {
                // Nearly all of a log is this: copied whole up to the next place the key could start.
                var start = log.IndexOf(Key[0]);
                if (start != 0)
                {
                    var plain = start < 0 ? log.Length : start;
                    output.Write(log[..plain]);
                    log = log[plain..];
                    continue;
                }
            }

            var b = log[0];
            if (_inToken && char.IsAsciiLetterOrDigit((char)b))
            {
                log = log[1..];
                continue;
            }

            _inToken = false;
            output.WriteByte(b);
            log = log[1..];
            // The key's first letter appears nowhere else in it, so a mismatch can only restart at that letter.
            _matched = b == Key[_matched] ? _matched + 1 : b == Key[0] ? 1 : 0;
            if (_matched < Key.Length)
                continue;
            output.Write(Mask);
            _matched = 0;
            _inToken = true;
        }
    }
}
