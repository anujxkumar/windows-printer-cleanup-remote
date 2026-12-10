# Remote Windows printer clean-up (all user profiles)

> **Use this when:** a PC is full of old printer mappings (old print server, departed printers, duplicates) for many users, including people who aren't logged on, and you want them gone without visiting the machine or logging in as each user.
> **Platforms:** Windows 10/11, Windows Server; PowerShell 5.1+ with remoting  ·  **Effort:** minutes per PC  ·  **Risk:** Medium (removes printer mappings and printer registry values)

> [!NOTE]
> **In plain words:** Over the years, PCs collect printers that no longer exist: old print servers, departed printers and duplicates, for every person who has ever logged in. This script removes them remotely for every user profile, including people who aren't logged in, without visiting the desk.
>
> **Who it helps:** Desktop support and admins.  
> **What you end up with:** Clean printer lists on every PC.  
> **Real-world size:** A few minutes per PC. The script removes registry entries, so test it on one PC first.

**At a glance**

```mermaid
flowchart LR
  A["PC with stale<br/>printer mappings"] --> B["Remote script<br/>per user profile"]
  B --> C["Remove old<br/>connections + drivers"]
  C --> D["Map current<br/>printers"]
  D --> E["Verify and log"]
```

## Contents
- [Repository contents](#repository-contents)
- [1. What it does](#1-what-it-does)
- [2. Before you run it](#2-before-you-run-it)
- [3. Run](#3-run)
- [4. Validation](#4-validation)
- [5. Rollback](#5-rollback)
- [6. Findings & notes](#6-findings--notes)
- [7. Lessons learned](#7-lessons-learned)
- [References](#references)

## Repository contents
| Path | What it is |
|---|---|
| [`scripts/Get-PrinterInventory.ps1`](scripts/Get-PrinterInventory.ps1) | **Read-only.** Lists machine printers and every user's printer connections (loaded and unloaded profiles) → CSV |
| [`scripts/Remove-NonDefaultPrinters.ps1`](scripts/Remove-NonDefaultPrinters.ps1) | The clean-up, parameterised: several computers, custom keep-list, `-WhatIf`, per-user registry backup, result report |
| [`scripts/Remove-NonDefaultPrinters-Remote.original.ps1`](scripts/Remove-NonDefaultPrinters-Remote.original.ps1) | The original interactive version (prompts for one computer name) |

## 1. What it does
On each target computer, through `Invoke-Command`:
1. **Machine printers:** `Get-Printer` → `Remove-Printer` for everything not on the keep-list (WMI `Win32_Printer.Delete()` fallback).
2. **Loaded user hives** (`HKEY_USERS\S-1-5-21-*`) and **unloaded profiles** (each `NTUSER.DAT` is loaded under a temporary `HKU\Temp_<SID>` and unloaded afterwards, with retries):
   - `Printers\Connections\*` (per-user network printer connections) → removed
   - `Software\Microsoft\Windows NT\CurrentVersion\PrinterPorts` and `\Devices` values → removed
   - `...\Windows` `Device` / `UserSelectedDefault` (the user's default printer) → cleared if it points to a removed printer
3. **Kept:** Fax, Microsoft Print to PDF, Microsoft XPS Document Writer, OneNote (and anything matching PDF / XPS / Fax). Change with `-KeepPattern`.

## 2. Before you run it
- [ ] Run **Get-PrinterInventory.ps1** and save the CSV (that's your record of what existed):
  ```powershell
  .\scripts\Get-PrinterInventory.ps1 -ComputerName PC-0142, PC-0143 | Export-Csv printers-before.csv -NoTypeInformation
  ```
- [ ] Check the keep-list covers anything business-critical (label printers, plotters, a local USB printer).
- [ ] No active print jobs; ideally users logged off (loaded hives are processed too, but an open app can re-add a mapping).
- [ ] PowerShell remoting allowed to the target (WinRM, firewall); you're a local admin there. Quick check:
  ```powershell
  Test-WSMan PC-0142
  Invoke-Command -ComputerName PC-0142 { whoami; $PSVersionTable.PSVersion }
  ```
- [ ] Printer deployment after clean-up is ready (GPO / Intune / Universal Print), or users know how to re-add.

## 3. Run
~~~powershell
# Preview only
.\scripts\Remove-NonDefaultPrinters.ps1 -ComputerName PC-0142 -WhatIf

# Real run, with per-user registry backups on the target (C:\Windows\Temp\PrinterCleanup-<date>)
.\scripts\Remove-NonDefaultPrinters.ps1 -ComputerName PC-0142, PC-0143 -Backup | Export-Csv cleanup-report.csv -NoTypeInformation

# Keep an extra printer
.\scripts\Remove-NonDefaultPrinters.ps1 -ComputerName PC-0142 -KeepPattern '^Zebra', 'Label'
~~~

## 4. Validation
- Re-run **Get-PrinterInventory.ps1** and compare with `printers-before.csv`: only kept printers remain (plus anything re-deployed by policy).
  ```powershell
  .\scripts\Get-PrinterInventory.ps1 -ComputerName PC-0142, PC-0143 | Export-Csv printers-after.csv -NoTypeInformation
  ```
- Ask a user to sign in: no old printers, default printer set by your deployment.
- Event Viewer → *Microsoft-Windows-PrintService/Admin* for errors.

## 5. Rollback
- With `-Backup`: each user's printer keys were exported as `.reg` on the target. Import the relevant file **while that user is logged on** (`reg import <file>` rewrites `HKEY_CURRENT_USER` paths for that user), or re-add printers from the inventory CSV.
- Machine printers: re-add from the print server / deployment.

## 6. Findings & notes
| # | Note | Handling |
|---|---|---|
| N1 | `reg unload` fails if anything still holds a handle to the hive | Script runs garbage collection and retries 5 times; a failed unload leaves `HKU\Temp_*` until reboot (logged) |
| N2 | Users with profiles in use can't have their `NTUSER.DAT` loaded | They're processed through `HKEY_USERS` instead |
| N3 | GPO / Intune printer deployments come back at next refresh | Expected; fix the deployment if the wrong printers return |
| N4 | Point-and-print drivers stay installed | Driver clean-up is a separate task (`Get-PrinterDriver` / `printui /s`) |

## 7. Lessons learned
1. Take an **inventory first**. "Which printers did I have?" is the first question after any clean-up.
2. Unloaded profiles are where stale mappings hide; per-user logon scripts never reach them.
3. A keep-list by **pattern** is safer than a delete-list.

---

## References
**Microsoft Learn**
- [Get-Printer](https://learn.microsoft.com/powershell/module/printmanagement/get-printer) · [Remove-Printer](https://learn.microsoft.com/powershell/module/printmanagement/remove-printer) · [Get-PrinterDriver](https://learn.microsoft.com/powershell/module/printmanagement/get-printerdriver)
- [Win32_Printer class](https://learn.microsoft.com/windows/win32/cimwin32prov/win32-printer)
- [Invoke-Command](https://learn.microsoft.com/powershell/module/microsoft.powershell.core/invoke-command) · [Requirements for PowerShell remoting](https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_remote_requirements)
- [reg load](https://learn.microsoft.com/windows-server/administration/windows-commands/reg-load) · [reg unload](https://learn.microsoft.com/windows-server/administration/windows-commands/reg-unload) · [reg export](https://learn.microsoft.com/windows-server/administration/windows-commands/reg-export) · [reg import](https://learn.microsoft.com/windows-server/administration/windows-commands/reg-import)
- [Universal Print](https://learn.microsoft.com/universal-print/discover-universal-print) (cloud printer deployment after the clean-up)
