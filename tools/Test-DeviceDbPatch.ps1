#requires -version 5.1
<#
.SYNOPSIS
    Dry-run the device.db patch on a COPY of the database, using the SQLite assembly that
    ships inside GCC itself (so the target machine needs no Python or sqlite3.exe).

.DESCRIPTION
    1. Copies device.db to a scratch file.
    2. Loads System.Data.SQLite.dll (+ SQLite.Interop.dll beside it) from -SqliteDir.
    3. Clones the JSON entry of a template key (a sibling model of the same GPU), sets the
       model / marketing names, and adds it under the missing target key.
    4. Reads the entry back to prove the round trip works.

    This is the test that proved the approach before it went into
    Install-GCC-Server2019-Ryzen7700.ps1. The real script detects the key from the machine's
    PCI IDs instead of taking it as a parameter.

.EXAMPLE
    .\Test-DeviceDbPatch.ps1 -DeviceDb .\extracted\device.db -SqliteDir .\extracted_sqlite `
        -TargetKey 10DE_1458_41BC_2D04 -TemplateKey 10DE_1458_418F_2D04 `
        -ModelName 'GV-N506TWF2MAX OC-8GD' -MarketingName 'GeForce RTX 5060 Ti WINDFORCE MAX OC 8G'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$DeviceDb,
    [Parameter(Mandatory = $true)][string]$SqliteDir,
    [Parameter(Mandatory = $true)][string]$TargetKey,
    [Parameter(Mandatory = $true)][string]$TemplateKey,
    [Parameter(Mandatory = $true)][string]$ModelName,
    [Parameter(Mandatory = $true)][string]$MarketingName,
    [string]$ScratchCopy = (Join-Path $PWD 'device_patch_test.db')
)

$ErrorActionPreference = 'Stop'
Copy-Item -LiteralPath $DeviceDb -Destination $ScratchCopy -Force
$db = (Resolve-Path -LiteralPath $ScratchCopy).Path

Push-Location (Resolve-Path -LiteralPath $SqliteDir).Path
try {
    Unblock-File -LiteralPath '.\System.Data.SQLite.dll' -ErrorAction SilentlyContinue
    Unblock-File -LiteralPath '.\SQLite.Interop.dll' -ErrorAction SilentlyContinue
    Add-Type -Path '.\System.Data.SQLite.dll' -ErrorAction SilentlyContinue

    $con = New-Object System.Data.SQLite.SQLiteConnection("Data Source=$db;Version=3;")
    $con.Open()
    try {
        $cmd = $con.CreateCommand()
        $cmd.CommandText = 'select info from devicelist limit 1'
        $data = ([string]$cmd.ExecuteScalar()) | ConvertFrom-Json

        $template = $data.PSObject.Properties[$TemplateKey]
        if (-not $template) { throw "Template key $TemplateKey not found." }

        $entry = $template.Value | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $entry.ModelName = $ModelName
        $entry.MKTName = $MarketingName
        $data | Add-Member -NotePropertyName $TargetKey -NotePropertyValue $entry -Force

        $upd = $con.CreateCommand()
        $upd.CommandText = 'update devicelist set info = @info'
        $p = $upd.Parameters.Add('@info', [System.Data.DbType]::String)
        $p.Value = $data | ConvertTo-Json -Depth 30
        [void]$upd.ExecuteNonQuery()
        Write-Output "Patched $TargetKey from $TemplateKey in scratch copy $db"

        $check = $con.CreateCommand()
        $check.CommandText = 'select info from devicelist limit 1'
        $roundTrip = ([string]$check.ExecuteScalar()) | ConvertFrom-Json
        $roundTrip.PSObject.Properties[$TargetKey].Value | Format-List
    } finally { $con.Close(); $con.Dispose() }
} finally { Pop-Location }
