#requires -version 5.1
[CmdletBinding()]
param(
    [string]$PackageZip = (Join-Path $PSScriptRoot 'GCC_26.03.31.01.zip'),
    [string]$GpuModelName = 'GV-N506TWF2MAX OC-8GD',
    [string]$GpuMarketingName = 'GeForce RTX 5060 Ti WINDFORCE MAX OC 8G',
    [switch]$Silent,
    [switch]$SkipInstall,
    [switch]$NoDatabasePatch,
    [switch]$EnableServerFeatures,
    [switch]$LaunchGcc,
    [switch]$KeepStage
)

$ErrorActionPreference = 'Stop'
$script:TranscriptStarted = $false
$script:StagePath = $null

function Write-Step {
    param([string]$Message)
    Write-Host "[GCC Server 2019] $Message" -ForegroundColor Cyan
}

function Write-SoftWarning {
    param([string]$Message)
    Write-Warning "[GCC Server 2019] $Message"
}

function Assert-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this script from an elevated PowerShell window: right-click PowerShell, then Run as administrator.'
    }
}

function Set-AppCompatLayer {
    param([Parameter(Mandatory=$true)][string]$FilePath)

    if (-not (Test-Path -LiteralPath $FilePath)) {
        return
    }

    $layersPath = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
    New-Item -Path $layersPath -Force | Out-Null
    New-ItemProperty -Path $layersPath -Name $FilePath -Value '~ RUNASADMIN WIN10RTM' -PropertyType String -Force | Out-Null
    Write-Step "Set Windows 10 compatibility + Run as administrator for: $FilePath"
}

function Join-ProcessArguments {
    param([string[]]$Arguments)

    $quoted = foreach ($arg in $Arguments) {
        if ($arg -match '[\s"]') {
            '"' + ($arg -replace '"', '\"') + '"'
        } else {
            $arg
        }
    }
    return ($quoted -join ' ')
}

function Invoke-ProcessWait {
    param(
        [Parameter(Mandatory=$true)][string]$FilePath,
        [string[]]$Arguments = @()
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = Join-ProcessArguments -Arguments $Arguments
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = Split-Path -Parent $FilePath

    Write-Step "Running: $FilePath $($psi.Arguments)"
    $process = [System.Diagnostics.Process]::Start($psi)
    $process.WaitForExit()
    Write-Step "Process exit code: $($process.ExitCode)"
    return $process.ExitCode
}

function Enable-ServerGamingFeatures {
    if (-not (Get-Command Get-WindowsFeature -ErrorAction SilentlyContinue)) {
        Write-SoftWarning 'Get-WindowsFeature is unavailable. Skipping Windows Server feature checks.'
        return
    }

    $mediaFeature = Get-WindowsFeature -Name Server-Media-Foundation -ErrorAction SilentlyContinue
    if ($mediaFeature -and -not $mediaFeature.Installed) {
        Write-Step 'Installing Server-Media-Foundation. A reboot can be required on Server 2019.'
        $result = Install-WindowsFeature -Name Server-Media-Foundation
        $result | Format-List
    } elseif ($mediaFeature) {
        Write-Step 'Server-Media-Foundation is already installed.'
    }

    foreach ($serviceName in @('AudioEndpointBuilder', 'Audiosrv')) {
        $svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
        if ($svc) {
            try {
                Set-Service -Name $serviceName -StartupType Automatic
                if ($svc.Status -ne 'Running') {
                    Start-Service -Name $serviceName
                }
                Write-Step "Audio service ready: $serviceName"
            } catch {
                Write-SoftWarning "Could not configure ${serviceName}: $($_.Exception.Message)"
            }
        }
    }
}

function Get-NvidiaDisplayDevices {
    $devices = Get-CimInstance Win32_PnPEntity |
        Where-Object { $_.PNPClass -eq 'Display' -and $_.PNPDeviceID -like 'PCI\VEN_10DE*' }

    foreach ($device in $devices) {
        $pnp = [string]$device.PNPDeviceID
        if ($pnp -match 'VEN_(?<ven>[0-9A-Fa-f]{4}).*DEV_(?<dev>[0-9A-Fa-f]{4}).*SUBSYS_(?<subsys>[0-9A-Fa-f]{8})') {
            $subsys = $matches['subsys'].ToUpperInvariant()
            $subsystemId = $subsys.Substring(0, 4)
            $subVendorId = $subsys.Substring(4, 4)
            $vendor = $matches['ven'].ToUpperInvariant()
            $deviceId = $matches['dev'].ToUpperInvariant()

            [pscustomobject]@{
                Name = $device.Name
                PnpDeviceId = $pnp
                Vendor = $vendor
                DeviceId = $deviceId
                SubVendorId = $subVendorId
                SubsystemId = $subsystemId
                GccKey = "$vendor`_$subVendorId`_$subsystemId`_$deviceId"
            }
        }
    }
}

function Get-TargetGigabyteGpu {
    $gpus = @(Get-NvidiaDisplayDevices)
    if ($gpus.Count -eq 0) {
        Write-SoftWarning 'No NVIDIA display adapter was found through Win32_PnPEntity.'
        return $null
    }

    Write-Step 'Detected NVIDIA display adapter(s):'
    $gpus | Format-Table Name, DeviceId, SubVendorId, SubsystemId, GccKey -AutoSize

    $gigabyteGpus = @($gpus | Where-Object { $_.SubVendorId -eq '1458' })
    if ($gigabyteGpus.Count -eq 0) {
        Write-SoftWarning 'No GIGABYTE NVIDIA display adapter was found. Expected SubVendorId 1458.'
        return $null
    }

    $target = $gigabyteGpus |
        Sort-Object @{ Expression = { if ($_.SubsystemId -eq '41BC') { 0 } else { 1 } } }, Name |
        Select-Object -First 1

    if ($target.SubsystemId -ne '41BC') {
        Write-SoftWarning "The detected GIGABYTE GPU subsystem ID is $($target.SubsystemId), not 41BC. The script will use the detected key $($target.GccKey), not a hard-coded key."
    }

    return $target
}

function Expand-GccPackage {
    param([Parameter(Mandatory=$true)][string]$ZipPath)

    if (-not (Test-Path -LiteralPath $ZipPath)) {
        throw "Could not find package zip: $ZipPath"
    }

    Unblock-File -LiteralPath $ZipPath -ErrorAction SilentlyContinue
    $stage = Join-Path $env:TEMP ("GCC_Server2019_{0}" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    Write-Step "Expanding GCC package to: $stage"
    Expand-Archive -LiteralPath $ZipPath -DestinationPath $stage -Force

    $setup = Get-ChildItem -LiteralPath $stage -File -Filter '*.exe' |
        Sort-Object Length -Descending |
        Select-Object -First 1

    if (-not $setup) {
        throw "No setup executable was found inside $ZipPath"
    }

    Unblock-File -LiteralPath $setup.FullName -ErrorAction SilentlyContinue
    $script:StagePath = $stage
    return $setup.FullName
}

function Find-GccInstall {
    $roots = @(
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)}
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }

    $candidateRelPaths = @(
        'GIGABYTE\Control Center\GCC.exe',
        'Gigabyte\Control Center\GCC.exe'
    )

    foreach ($root in $roots) {
        foreach ($rel in $candidateRelPaths) {
            $candidate = Join-Path $root $rel
            if (Test-Path -LiteralPath $candidate) {
                return [pscustomobject]@{
                    Exe = $candidate
                    Dir = Split-Path -Parent $candidate
                }
            }
        }
    }

    foreach ($root in $roots) {
        try {
            $found = Get-ChildItem -Path $root -Filter GCC.exe -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -like '*GIGABYTE*Control Center*' -or $_.FullName -like '*Gigabyte*Control Center*' } |
                Select-Object -First 1
            if ($found) {
                return [pscustomobject]@{
                    Exe = $found.FullName
                    Dir = $found.DirectoryName
                }
            }
        } catch {
            Write-SoftWarning "Search skipped under ${root}: $($_.Exception.Message)"
        }
    }

    return $null
}

function Stop-GccProcesses {
    $names = @(
        'GCC',
        'gcupd',
        'DrvUpd',
        'ApCent',
        'GIGABYTE Control Center',
        'InstUpd'
    )

    foreach ($name in $names) {
        Get-Process -Name $name -ErrorAction SilentlyContinue | ForEach-Object {
            Write-Step "Stopping process: $($_.ProcessName) ($($_.Id))"
            Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
        }
    }
}

function Set-JsonProperty {
    param(
        [Parameter(Mandatory=$true)]$Object,
        [Parameter(Mandatory=$true)][string]$Name,
        [AllowNull()]$Value
    )

    if ($Object.PSObject.Properties[$Name]) {
        $Object.$Name = $Value
    } else {
        $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value
    }
}

function Patch-GccDeviceDatabase {
    param(
        [Parameter(Mandatory=$true)][string]$GccDir,
        [Parameter(Mandatory=$true)]$TargetGpu,
        [Parameter(Mandatory=$true)][string]$ModelName,
        [Parameter(Mandatory=$true)][string]$MarketingName
    )

    $dbPath = Join-Path $GccDir 'device.db'
    if (-not (Test-Path -LiteralPath $dbPath)) {
        $dbFile = Get-ChildItem -Path $GccDir -Filter device.db -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($dbFile) {
            $dbPath = $dbFile.FullName
        }
    }

    if (-not (Test-Path -LiteralPath $dbPath)) {
        throw "Could not find GCC device.db under $GccDir"
    }

    $sqliteDll = Join-Path $GccDir 'System.Data.SQLite.dll'
    if (-not (Test-Path -LiteralPath $sqliteDll)) {
        $sqliteDllFile = Get-ChildItem -Path $GccDir -Filter System.Data.SQLite.dll -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($sqliteDllFile) {
            $sqliteDll = $sqliteDllFile.FullName
        }
    }

    if (-not (Test-Path -LiteralPath $sqliteDll)) {
        throw "Could not find System.Data.SQLite.dll under $GccDir"
    }

    $sqliteDir = Split-Path -Parent $sqliteDll
    $interop = Join-Path $sqliteDir 'SQLite.Interop.dll'
    if (-not (Test-Path -LiteralPath $interop)) {
        Write-SoftWarning "SQLite.Interop.dll was not found beside System.Data.SQLite.dll. Loading SQLite may fail: $sqliteDir"
    }

    Stop-GccProcesses

    $backup = "$dbPath.bak_$(Get-Date -Format 'yyyyMMdd_HHmmss')"
    Copy-Item -LiteralPath $dbPath -Destination $backup -Force
    Write-Step "Backed up device DB to: $backup"

    Unblock-File -LiteralPath $sqliteDll -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $interop) {
        Unblock-File -LiteralPath $interop -ErrorAction SilentlyContinue
    }

    Push-Location $sqliteDir
    $connection = $null
    try {
        Add-Type -Path $sqliteDll -ErrorAction SilentlyContinue
        $connection = New-Object System.Data.SQLite.SQLiteConnection("Data Source=$dbPath;Version=3;")
        $connection.Open()

        $select = $connection.CreateCommand()
        $select.CommandText = 'select info from devicelist limit 1'
        $json = [string]$select.ExecuteScalar()
        if ([string]::IsNullOrWhiteSpace($json)) {
            throw 'device.db devicelist.info is empty.'
        }

        $data = $json | ConvertFrom-Json
        if ($data.PSObject.Properties[$TargetGpu.GccKey]) {
            Write-Step "GCC device DB already contains key $($TargetGpu.GccKey). No DB patch needed."
            return
        }

        $sameDevicePattern = "$($TargetGpu.Vendor)_$($TargetGpu.SubVendorId)_*_$($TargetGpu.DeviceId)"
        $sameDeviceProps = @($data.PSObject.Properties | Where-Object { $_.Name -like $sameDevicePattern })

        $templateProp = $sameDeviceProps |
            Where-Object { $_.Value.ModelName -like '*N506TWF2*' } |
            Select-Object -First 1

        if (-not $templateProp) {
            $templateProp = $sameDeviceProps |
                Where-Object { $_.Value.ModelName -like '*N506T*' -or $_.Value.MKTName -like '*5060 Ti*' } |
                Select-Object -First 1
        }

        if (-not $templateProp) {
            $templateProp = $data.PSObject.Properties['10DE_1458_418F_2D04']
        }

        if (-not $templateProp) {
            throw "Could not find a suitable RTX 5060 Ti template entry in device.db. Detected key was $($TargetGpu.GccKey)."
        }

        $newEntry = $templateProp.Value | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        Set-JsonProperty -Object $newEntry -Name 'ModelName' -Value $ModelName
        Set-JsonProperty -Object $newEntry -Name 'MKTName' -Value $MarketingName
        Set-JsonProperty -Object $newEntry -Name 'Version' -Value '1.0'

        $data | Add-Member -NotePropertyName $TargetGpu.GccKey -NotePropertyValue $newEntry -Force
        $newJson = $data | ConvertTo-Json -Depth 30

        $update = $connection.CreateCommand()
        $update.CommandText = 'update devicelist set info = @info'
        $parameter = $update.Parameters.Add('@info', [System.Data.DbType]::String)
        $parameter.Value = $newJson
        $affected = $update.ExecuteNonQuery()

        Write-Step "Patched device.db entry $($TargetGpu.GccKey) from template $($templateProp.Name). Rows updated: $affected"
    } finally {
        if ($connection) {
            $connection.Close()
            $connection.Dispose()
        }
        Pop-Location
    }
}

function Remove-StageIfSafe {
    if ($KeepStage -or -not $script:StagePath) {
        return
    }

    $tempRoot = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\')
    $stageFull = [IO.Path]::GetFullPath($script:StagePath).TrimEnd('\')
    if ($stageFull.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $stageFull).StartsWith('GCC_Server2019_')) {
        Remove-Item -LiteralPath $stageFull -Recurse -Force -ErrorAction SilentlyContinue
        Write-Step "Removed temporary staging folder: $stageFull"
    } else {
        Write-SoftWarning "Refusing to remove unexpected staging path: $stageFull"
    }
}

$logPath = Join-Path $PSScriptRoot ("GCC_Server2019_Run_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
try {
    Start-Transcript -Path $logPath -Append | Out-Null
    $script:TranscriptStarted = $true
    Write-Step "Transcript: $logPath"

    Assert-Administrator

    $os = Get-CimInstance Win32_OperatingSystem
    Write-Step "OS: $($os.Caption), Version $($os.Version), Build $($os.BuildNumber), ProductType $($os.ProductType)"
    if ($os.ProductType -eq 1) {
        Write-Step 'This is a client Windows OS, not Windows Server.'
    } elseif ($os.Caption -notlike '*Server 2019*' -and $os.BuildNumber -ne '17763') {
        Write-SoftWarning 'This does not look like Windows Server 2019. The script will continue, but the tuning target was Server 2019.'
    }

    if (-not (Test-Path -LiteralPath (Join-Path $env:windir 'explorer.exe'))) {
        throw 'GCC requires Windows Server with Desktop Experience. This machine looks like Server Core.'
    }

    if ($EnableServerFeatures) {
        Enable-ServerGamingFeatures
    } else {
        Write-Step 'Skipping optional Server-Media-Foundation/audio setup. Add -EnableServerFeatures to enable those Server 2019 gaming/desktop prerequisites.'
    }

    $targetGpu = Get-TargetGigabyteGpu
    if (-not $targetGpu -and -not $NoDatabasePatch) {
        throw 'Cannot patch GCC device.db because no GIGABYTE NVIDIA GPU was detected. Re-run with -NoDatabasePatch to install only.'
    }

    if (-not $SkipInstall) {
        $setupExe = Expand-GccPackage -ZipPath $PackageZip
        Set-AppCompatLayer -FilePath $setupExe

        $installerArgs = @('/NCRC')
        if ($Silent) {
            $installerArgs += '/S'
        }

        $exitCode = Invoke-ProcessWait -FilePath $setupExe -Arguments $installerArgs
        if ($exitCode -ne 0) {
            throw "GCC installer returned non-zero exit code $exitCode. Check the transcript at $logPath."
        }
    } else {
        Write-Step 'Skipping GCC package install because -SkipInstall was supplied.'
    }

    $gccInstall = Find-GccInstall
    if (-not $gccInstall) {
        throw 'Could not locate installed GCC.exe after installation. Confirm GCC installed, then re-run with -SkipInstall.'
    }

    Write-Step "GCC install folder: $($gccInstall.Dir)"
    Set-AppCompatLayer -FilePath $gccInstall.Exe

    if (-not $NoDatabasePatch) {
        Patch-GccDeviceDatabase -GccDir $gccInstall.Dir -TargetGpu $targetGpu -ModelName $GpuModelName -MarketingName $GpuMarketingName
    } else {
        Write-Step 'Skipping device.db patch because -NoDatabasePatch was supplied.'
    }

    if ($LaunchGcc) {
        Write-Step "Launching GCC: $($gccInstall.Exe)"
        Start-Process -FilePath $gccInstall.Exe
    }

    Write-Step 'Done. Reboot once before judging GPU fan/RGB/monitoring behavior on Server 2019.'
    Write-Step 'If the log still shows GvReadI2C fail after this DB patch, the remaining blocker is inside GIGABYTE/NVIDIA low-level VGA access on Server 2019 or this exact GPU firmware, not the installer wrapper.'
} finally {
    Remove-StageIfSafe
    if ($script:TranscriptStarted) {
        Stop-Transcript | Out-Null
    }
}
