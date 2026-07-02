#requires -version 5.1
<#
.SYNOPSIS
    Copy everything from a byte offset to the end of a file into a new file ("carving").

.DESCRIPTION
    Used to lift the 7z stream out of an NSIS installer once Find-EmbeddedSignature.ps1 had
    located it. Streams with FileStream.CopyTo, so it works on files larger than memory.

    Note: NSIS stores its payload in its own variant of the 7z container, so a carved stream
    may be rejected by strict 7z readers (Windows tar, py7zr). Full 7-Zip (7z.exe + 7z.dll,
    not the standalone 7za.exe) can open the NSIS installer directly and is the reliable route.

.EXAMPLE
    .\Save-PayloadFromOffset.ps1 -Path .\setup.exe -Offset 29205679 -Destination .\payload.7z
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][long]$Offset,
    [Parameter(Mandatory = $true)][string]$Destination
)

$ErrorActionPreference = 'Stop'
$in = [IO.File]::OpenRead((Resolve-Path -LiteralPath $Path).Path)
try {
    if ($Offset -ge $in.Length) { throw "Offset $Offset is beyond end of file ($($in.Length) bytes)." }
    $out = [IO.File]::Create([IO.Path]::GetFullPath($Destination))
    try {
        $in.Position = $Offset
        $in.CopyTo($out)
    } finally { $out.Dispose() }
} finally { $in.Dispose() }

Get-Item -LiteralPath $Destination | Select-Object FullName, Length
