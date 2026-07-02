#requires -version 5.1
<#
.SYNOPSIS
    Streaming scan of a large binary (e.g. an installer) for embedded archive/installer signatures.

.DESCRIPTION
    Reads the file in 4 MB chunks with an overlap so matches that straddle a chunk boundary are
    not missed; this replaced a first attempt that loaded the whole ~900 MB installer into memory
    with ReadAllBytes and timed out. Reports the first N offsets of each signature.

    Typical use: find where an NSIS installer's 7z payload starts, then carve it with
    Save-PayloadFromOffset.ps1.

.EXAMPLE
    .\Find-EmbeddedSignature.ps1 -Path .\setup.exe
.EXAMPLE
    .\Find-EmbeddedSignature.ps1 -Path .\module_payload.bin -Extra @{ GvReadI2C = 'GvReadI2C' } -Max 5
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [int]$Max = 20,
    # extra ASCII strings to look for, name => text
    [hashtable]$Extra = @{}
)

$ErrorActionPreference = 'Stop'

if (-not ('BinScan' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
public static class BinScan {
  public static long[] Find(string path, byte[] pattern, int max) {
    var results = new List<long>();
    int chunkSize = 4 * 1024 * 1024;
    int overlap = Math.Max(pattern.Length - 1, 0);
    byte[] buffer = new byte[chunkSize + overlap];
    int carry = 0;
    long baseOffset = 0;
    using (var fs = File.OpenRead(path)) {
      while (true) {
        int read = fs.Read(buffer, carry, chunkSize);
        if (read == 0) break;
        int total = carry + read;
        for (int i = 0; i <= total - pattern.Length; i++) {
          bool ok = true;
          for (int j = 0; j < pattern.Length; j++) { if (buffer[i + j] != pattern[j]) { ok = false; break; } }
          if (ok) {
            long off = baseOffset - carry + i;
            if (off >= 0) results.Add(off);
            if (results.Count >= max) return results.ToArray();
          }
        }
        carry = Math.Min(overlap, total);
        if (carry > 0) Buffer.BlockCopy(buffer, total - carry, buffer, 0, carry);
        baseOffset += read;
      }
    }
    return results.ToArray();
  }
}
'@
}

$ascii = [Text.Encoding]::ASCII
$patterns = [ordered]@{
    MZ            = [byte[]](0x4D, 0x5A)
    SevenZip      = [byte[]](0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C)
    Zip           = [byte[]](0x50, 0x4B, 0x03, 0x04)
    Cab           = $ascii.GetBytes('MSCF')
    Msi           = [byte[]](0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1)
    Inno          = $ascii.GetBytes('Inno Setup')
    Nullsoft      = $ascii.GetBytes('Nullsoft')
    InstallShield = $ascii.GetBytes('InstallShield')
    WindowsServer = $ascii.GetBytes('Windows Server')
}
foreach ($k in $Extra.Keys) { $patterns[$k] = $ascii.GetBytes([string]$Extra[$k]) }

$full = (Resolve-Path -LiteralPath $Path).Path
foreach ($kv in $patterns.GetEnumerator()) {
    $hits = [BinScan]::Find($full, $kv.Value, $Max)
    [pscustomobject]@{ Pattern = $kv.Key; Count = $hits.Count; FirstOffsets = ($hits -join ', ') }
}
