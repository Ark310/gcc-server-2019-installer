# GCC on Windows Server 2019

Gets **GIGABYTE Control Center**, a consumer-only fan/RGB/GPU utility, installed and recognising the graphics card on **Windows Server 2019** running on a Ryzen 7 7700 gaming PC. It does this by reverse-engineering the installer rather than running it blindly.

![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE?logo=powershell&logoColor=white)
![Python](https://img.shields.io/badge/Python-3.10%2B-3776AB?logo=python&logoColor=white)
![Windows Server](https://img.shields.io/badge/Windows%20Server-2019-0078D6?logo=windows&logoColor=white)
![SQLite](https://img.shields.io/badge/SQLite-device.db-003B57?logo=sqlite&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)
![Built with Codex](https://img.shields.io/badge/Built%20with-OpenAI%20Codex-412991)

<!-- showcase:banner:start -->
> 🧭 Part of **Abdul Raqeeb Khatri's portfolio**: [📂 Hub](https://github.com/Ark310/portfolio) · [🌐 Site](https://portfolio.khatris.ca) · [💼 Experience](https://github.com/Ark310/experience)
<!-- showcase:banner:end -->

## Overview

GCC installed on Server 2019 but could not talk to the GPU (`GvReadI2C fail → GetFWVersion fail → temperature range fail`). The vendor only supports Windows 10/11. Instead of giving up or running a 900 MB installer repeatedly, the package was taken apart. It is an NSIS installer with a 7z payload, and it contains a SQLite **device-support database** that was missing this card's exact PCI subsystem key.

A single PowerShell script now installs GCC with the right compatibility settings and adds the missing entry, keeping a backup. **It worked on the target machine.**

➡️ Full write-up: [docs/reverse-engineering.md](docs/reverse-engineering.md)

<!-- showcase:why-impact:start -->
## 💡 Why I Built It

A consumer fan/RGB/GPU utility installed on Windows Server 2019 but couldn't talk to the graphics card, and the vendor only supports Windows 10/11.

## 📈 Impact

- Root-caused the failure to one missing PCI subsystem entry in the installer's SQLite device database.
- A single PowerShell script now installs it with the right compatibility settings and patches the entry with a backup, and it worked on the target machine.
- About 36 minutes from the pasted error log to a working fix.

`~36 min to fix` · `0 parser errors`
<!-- showcase:why-impact:end -->

## Features

- **Hardware-derived patch:** reads the card's `VEN/DEV/SUBSYS` from the machine and builds the database key from it; nothing is hard-coded.
- **No extra dependencies on the target:** patches SQLite with the `System.Data.SQLite.dll` that GCC already ships.
- **Safe by default:** transcript log, database backup, idempotent (skips when the key already exists), and temp cleanup restricted to its own folder.
- **Server 2019 prerequisites:** optional `Server-Media-Foundation` and audio-service setup, a Server Core guard, and Windows 10 AppCompat layers.
- **Reusable RE tools:** streaming signature scanner, payload carver, read-only device DB inspector, and a dry-run patch test.

## Architecture

```mermaid
flowchart TD
    Z[Vendor zip] --> S[Setup.exe - NSIS]
    S -->|signature scan + 7-Zip| P[Payload: GCC installer, GPU module, device.db, SQLite DLLs]
    P --> I[inspect_device_db.py: exact key missing]
    I --> T[Test-DeviceDbPatch.ps1 on a copy]
    T --> W[Install-GCC-Server2019-Ryzen7700.ps1]
    W --> A[Install with Win10 compat] --> B[Backup + patch device.db] --> G[GCC recognises the card]
```

## Getting Started

On the Server 2019 machine, from an **elevated** PowerShell in the folder that holds your official GCC zip download:

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
.\Install-GCC-Server2019-Ryzen7700.ps1 -PackageZip .\GCC_<version>.zip -EnableServerFeatures -LaunchGcc

# GCC already installed? Only apply the prerequisites and the device DB patch:
.\Install-GCC-Server2019-Ryzen7700.ps1 -SkipInstall -EnableServerFeatures -LaunchGcc
```

| Parameter | Purpose |
|---|---|
| `-PackageZip` | path to the official GCC zip (not included here) |
| `-GpuModelName` / `-GpuMarketingName` | names written into the new database entry |
| `-Silent` | pass `/S` to the vendor setup |
| `-SkipInstall` / `-NoDatabasePatch` | run only part of the process |
| `-EnableServerFeatures` | install Server-Media-Foundation and start the audio services |
| `-KeepStage` | keep the unpacked setup in `%TEMP%` |

Reboot once before judging fan, RGB or monitoring behaviour.

### Reverse-engineering tools

```powershell
.\tools\Find-EmbeddedSignature.ps1 -Path .\setup.exe
.\tools\Save-PayloadFromOffset.ps1 -Path .\setup.exe -Offset <offset> -Destination .\payload.7z
python .\tools\inspect_device_db.py .\device.db 5060 --key 10DE_1458_XXXX_2D04
.\tools\Test-DeviceDbPatch.ps1 -DeviceDb .\device.db -SqliteDir .\sqlite -TargetKey ... -TemplateKey ... -ModelName ... -MarketingName ...
```

## Project Journey

- **The log first.** The card was detected but I2C reads failed, which pointed at support data rather than the CPU or chipset.
- **Installer format.** A `ReadAllBytes` scan of the ~900 MB setup timed out and was replaced by a chunked streaming scan. That scan found the NSIS markers and the 7z payload offset.
- **Extraction dead ends.** Windows `tar`, `py7zr` on the carved stream, `7za.exe`, and a 7-Zip MSI admin-extract all failed. A pip install inside the cloud-synced project folder was also unreadable because of inherited ACLs. Full 7-Zip in `%TEMP%` worked.
- **Root cause.** The device database listed sibling models of the same GPU but not this card's subsystem ID.
- **Proof before shipping.** The patch was dry-run on a copy with the vendor's own SQLite assembly, and the script passed the PowerShell parser with 0 errors.
- **Result.** The author ran it on the machine and it worked.

## 🤖 Built with AI

- Built with **OpenAI Codex** in **1 working session** on 2 Jul 2026, about 36 minutes from the pasted log to the working script. A second session that day only installed the Codex CLI. Codex followed the `systematic-debugging` and `verification-before-completion` skills, and was told to ask rather than assume.
- The author supplied the failing log and the hardware, chose to keep GCC rather than replace it, and ran the result on the target.
- The four `tools/` scripts are the commands Codex ran inline during the session, turned into parameterised scripts. Their history dates come from the session timestamps.
- **Claude Code** assembled this portfolio repo and wrote the docs. It kept vendor binaries, extracted payloads, databases and third-party Python packages out of every commit.
- History: **5 commits** on 2 Jul 2026 (reconstructed from file and session timestamps), plus finishing commits. All commits are co-authored with Claude.

## Disclaimer

Not affiliated with or endorsed by GIGABYTE. This repo contains **no GIGABYTE software, binaries or data**. Download GCC from the vendor. Patching vendor data files is unsupported and at your own risk.

## License

[MIT](LICENSE) © 2026 Abdul Raqeeb Khatri (covers the scripts and docs in this repo only).

---

Author: **Abdul Raqeeb Khatri** · `git clone https://github.com/Ark310/gcc-server-2019-installer.git`

<!-- showcase:footer:start -->
---

<p align="center"><a href="https://github.com/Ark310/portfolio">← Back to the portfolio hub</a> · <a href="https://portfolio.khatris.ca">Interactive site</a> · <a href="https://github.com/Ark310/experience">Experience</a></p>
<!-- showcase:footer:end -->
