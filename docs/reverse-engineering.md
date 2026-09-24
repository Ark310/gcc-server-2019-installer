# How the fix was found

**Goal:** run GIGABYTE Control Center (GCC), a consumer utility for fans, RGB and GPU monitoring that is officially supported on Windows 10/11 only, on a Ryzen 7 7700 gaming PC running **Windows Server 2019**, without executing the vendor installer blindly.

No vendor binaries, extracted payloads or databases are included in this repo. Everything below can be reproduced from your own copy of the official GCC download.

## 1. Read the failure, not the symptom

GCC installed, but its log showed the GPU module failing right after detecting the card:

```
Vga_Controler   EnumDevice => Get VGA SSID / Modelname      (card detected)
I2CApi          ReadData GvReadI2C fail
I2CApiEx        GetFWVersion ReadData fail
ucVga.GvDisplayApi   GvGetTempDefault fail
ucVga.GpuApi.Temperature  GetGpuTemperatureRange fail
```

So the card was detected but not supported. The CPU was never the issue.

## 2. Identify the installer format

The download is a zip around one ~900 MB setup executable (Authenticode-signed by the vendor). Windows `tar` could not read it. A first byte scan loaded the whole file with `ReadAllBytes` and timed out, so it was replaced by a **streaming chunked scan with overlap** ([`tools/Find-EmbeddedSignature.ps1`](../tools/Find-EmbeddedSignature.ps1)). That scan found:

- `Nullsoft` markers, so this is an **NSIS** installer;
- a **7z signature** (`37 7A BC AF 27 1C`) at an offset about 29 MB into the file, which is the payload.

## 3. Get at the payload (and what didn't work)

| Attempt | Result |
|---|---|
| Carve from the offset ([`Save-PayloadFromOffset.ps1`](../tools/Save-PayloadFromOffset.ps1)) and read with `tar` | libarchive rejects one of the 7z properties |
| `py7zr` on the carved stream | not a standard 7z archive; NSIS uses its own framing |
| Installing `py7zr` into a folder inside the cloud-synced project folder | files unreadable because of odd inherited ACLs on the synced folder; moved to `%TEMP%` |
| Standalone `7za.exe` | lacks the NSIS format handler |
| 7-Zip MSI administrative extract (`msiexec /a`) | exit 0 but produced no files in the sandbox |
| **Full 7-Zip (`7z.exe` + `7z.dll`) installed to `%TEMP%`** | **opens the NSIS installer directly** |

The listing showed a main GCC installer, per-device modules (a `GBT_VGA_*` GPU module that matched the failing log), `Install_info.xml`, `Device.ini`, and **`device.db`**. Only those files were extracted, not the whole payload.

The nested GPU module turned out to be another NSIS wrapper whose inner payload 7-Zip could not unpack. Scanning it for strings confirmed the `GvReadI2C` access path, but it did not need to be modified.

## 4. The supported-device database

`device.db` is SQLite, but it holds a **single JSON document** in `devicelist.info`. The document maps keys of the form

```
VENDOR_SUBVENDOR_SUBSYSTEM_DEVICE      e.g. 10DE_1458_<subsys>_2D04
```

to model metadata (`ModelName`, `MKTName`, `Version`, ...). [`tools/inspect_device_db.py`](../tools/inspect_device_db.py) showed that sibling models of the same GPU (the same `DEVICE` and vendor, different subsystem IDs) were listed, but **this card's exact subsystem key was missing**. That fits the log: detected, then treated as unsupported.

## 5. Prove the patch before shipping it

The target machine should not need Python. GCC itself ships `System.Data.SQLite.dll` and `SQLite.Interop.dll`, so PowerShell can load those. [`tools/Test-DeviceDbPatch.ps1`](../tools/Test-DeviceDbPatch.ps1) runs on a **copy** of the database. It clones the closest sibling entry as a template, sets the model and marketing names, adds it under the missing key, and reads it back.

## 6. The installer wrapper

[`Install-GCC-Server2019-Ryzen7700.ps1`](../Install-GCC-Server2019-Ryzen7700.ps1) turns that into one repeatable run:

1. **Transcript** of everything to `GCC_Server2019_Run_<timestamp>.log`.
2. **Guards:** requires elevation; refuses Server Core (GCC needs Desktop Experience); warns when the OS is not Server 2019 (build 17763).
3. **Server prerequisites** (`-EnableServerFeatures`): `Server-Media-Foundation` plus the audio services, which are off by default on Server.
4. **Detects the card** from `Win32_PnPEntity` PCI IDs (`VEN_10DE`, sub-vendor `1458`) and builds the device key from the machine, not from a hard-coded value.
5. **Installs** from the vendor zip with a Windows 10 + Run-as-admin **AppCompat layer** on the setup and on `GCC.exe`.
6. **Patches `device.db`** only if the key is absent. It backs up first (`device.db.bak_<timestamp>`), stops GCC processes, and picks the template by closest model name, then by GPU family.
7. **Cleans up** its temp staging folder only if the path is inside `%TEMP%` and carries the script's own prefix.

It was checked with the PowerShell parser (0 errors) before it was handed over. On the target machine, **the author confirmed it worked**.

## Caveats

- A GCC update can replace `device.db`. Re-run with `-SkipInstall` afterwards, and keep the backup.
- If `GvReadI2C fail` persists after the patch on other hardware, the blocker is in the vendor's low-level GPU access on Server, not in the installer or the database. The script says so in its final output.
- Modifying vendor software data is at your own risk and unsupported by the vendor.
