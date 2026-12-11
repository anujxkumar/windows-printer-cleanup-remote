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
  B --> C["Remove old printer<br/>connections, keep PDF / XPS / Fax"]
  C --> D["Right printers come back<br/>from GPO / Intune"]
  D --> E["Verify and log"]
```

## Contents
- [Repository contents](#repository-contents)
- [1. What it does](#1-what-it-does)
- [Doing it by hand (no script)](#doing-it-by-hand-no-script)
- [2. Before you run it](#2-before-you-run-it)
- [3. Run](#3-run)
- [4. Validation](#4-validation)
- [5. Rollback](#5-rollback)
- [6. Findings & notes](#6-findings--notes)
- [7. Lessons learned](#7-lessons-learned)
- [8. Questions people ask](#8-questions-people-ask)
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

## Doing it by hand (no script)
For one or two PCs, or to understand what the script does, you can do the same thing by hand:

1. **Printers for everyone on the PC (machine printers):** sign in as an admin, then open **Start → Settings → Bluetooth & devices → Printers & scanners** (Windows 11) or **Settings → Devices → Printers & scanners** (Windows 10). Pick the printer and choose **Remove**. For many printers at once, the **Print Management** console (`printmanagement.msc`, on Pro and Enterprise editions) → **Print Servers → (this PC) → Printers** lets you select several and delete them. Its **Drivers** node lists drivers you can remove afterwards.
2. **Printers that belong to one person (network printer connections):** these live inside that person's profile, so they have to be removed while signed in as that person, in the same **Printers & scanners** page. This is the part that doesn't scale, and the reason the script exists: it reaches every profile on the PC, including people who aren't signed in.
3. **Check what's left:** **Control Panel → Hardware and Sound → Devices and Printers** shows what the signed-in person sees.

> Editing other people's profiles by hand (`regedit` → **File → Load Hive**) is possible but easy to get wrong. Use the script's `-WhatIf` (preview) and `-Backup` switches instead.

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

## 8. Questions people ask
- **Will it remove "Microsoft Print to PDF"?** No. PDF, XPS, Fax and OneNote printers are on the keep-list by default.
- **Will the removed printers come back?** Only if something hands them out again: Group Policy, Intune, Universal Print or a logon script. That's the point: after the clean-up, only the printers your deployment gives out reappear.
- **Does it remove printer drivers?** No. Drivers stay installed. Removing them is a separate step (Print Management → **Drivers**, or `printui /s` → **Drivers** tab).
- **Do people need to be signed out?** It's best. Signed-in profiles are handled too, but an open app can add a mapping back.
- **Can I undo it?** Yes, if you ran it with `-Backup` (see [Rollback](#5-rollback)). Keep the inventory CSV from before, either way.
- **Which PCs is it for?** Business PCs (Windows Pro or Enterprise) that IT manages, with PowerShell remoting allowed.

---

## Symptoms and error messages this guide helps with

If you searched for one of these, you're in the right place:

- **Remove printers from remote Windows PCs with PowerShell**: Remote clean-up script.
- **Printer keeps coming back after removal**: Group Policy or Intune is re-deploying it.
- **Remove old printer drivers and ports**: Driver and port clean-up.

## References
**Microsoft Learn**
- [Get-Printer](https://learn.microsoft.com/powershell/module/printmanagement/get-printer) · [Remove-Printer](https://learn.microsoft.com/powershell/module/printmanagement/remove-printer) · [Get-PrinterDriver](https://learn.microsoft.com/powershell/module/printmanagement/get-printerdriver)
- [Win32_Printer class](https://learn.microsoft.com/windows/win32/cimwin32prov/win32-printer)
- [Invoke-Command](https://learn.microsoft.com/powershell/module/microsoft.powershell.core/invoke-command) · [Requirements for PowerShell remoting](https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_remote_requirements)
- [reg load](https://learn.microsoft.com/windows-server/administration/windows-commands/reg-load) · [reg unload](https://learn.microsoft.com/windows-server/administration/windows-commands/reg-unload) · [reg export](https://learn.microsoft.com/windows-server/administration/windows-commands/reg-export) · [reg import](https://learn.microsoft.com/windows-server/administration/windows-commands/reg-import)
- [Universal Print](https://learn.microsoft.com/universal-print/discover-universal-print) (cloud printer deployment after the clean-up)
