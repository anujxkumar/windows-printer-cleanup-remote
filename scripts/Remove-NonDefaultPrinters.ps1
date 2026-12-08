<#
.SYNOPSIS
  Remove printer mappings from remote Windows PCs for the machine and every user profile (loaded and unloaded
  hives), keeping virtual printers (PDF, XPS, OneNote, Fax) and anything matching -KeepPattern.

.DESCRIPTION
  Parameterised version of Remove-NonDefaultPrinters-Remote.original.ps1:
    - several computers, -WhatIf (nothing is changed, actions are reported)
    - -Backup exports each user's printer keys to C:\Windows\Temp\PrinterCleanup-<date> on the target first
    - returns one result object per action for a CSV report
  Run as an account that is local admin on the targets, with PowerShell remoting enabled.

.EXAMPLE
  .\Remove-NonDefaultPrinters.ps1 -ComputerName PC-0142 -WhatIf
  .\Remove-NonDefaultPrinters.ps1 -ComputerName (Get-Content pcs.txt) -Backup | Export-Csv report.csv -NoTypeInformation
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string[]] $ComputerName,
    [string[]] $KeepPattern = @(),
    [switch] $Backup,
    [switch] $SkipMachinePrinters
)
$defaultKeep = @('^Fax$', '^Microsoft Print to PDF$', '^Microsoft XPS Document Writer$', '^OneNote(?: for Windows 10)?$', '^OneNote \(Desktop\)$', 'PDF', 'XPS', 'Fax')
$keep = $defaultKeep + $KeepPattern
$dry  = [bool]$WhatIfPreference

$sb = {
    param([string[]] $Keep, [bool] $DryRun, [bool] $DoBackup, [bool] $SkipMachine)
    $results = [System.Collections.Generic.List[object]]::new()
    $bdir = Join-Path $env:windir ('Temp\PrinterCleanup-' + (Get-Date -Format 'yyyyMMdd-HHmm'))
    if ($DoBackup -and -not $DryRun) { New-Item $bdir -ItemType Directory -Force | Out-Null }

    function Test-Keep([string] $Name) {
        if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
        foreach ($p in $Keep) { if ($Name -match $p) { return $true } }
        $false
    }
    function Log($scope, $user, $item, $action, $note = '') {
        $results.Add([pscustomobject]@{ Scope = $scope; User = $user; Item = $item; Action = $action; Note = $note })
    }
    function Invoke-Change([scriptblock] $Do, $scope, $user, $item, $what) {
        if ($DryRun) { Log $scope $user $item "WouldRemove ($what)"; return }
        try { & $Do; Log $scope $user $item "Removed ($what)" }
        catch { Log $scope $user $item 'Error' $_.Exception.Message }
    }
    function Clear-Hive([string] $Root, [string] $User) {
        if ($DoBackup -and -not $DryRun) {
            $safe = ($User -replace '[\\/:*?"<>|]', '_')
            foreach ($k in 'Printers\Connections', 'Software\Microsoft\Windows NT\CurrentVersion\Devices', 'Software\Microsoft\Windows NT\CurrentVersion\PrinterPorts', 'Software\Microsoft\Windows NT\CurrentVersion\Windows') {
                if (Test-Path "Registry::$Root\$k") {
                    $file = Join-Path $bdir ("$safe-" + ($k -replace '\\', '_') + '.reg')
                    & reg.exe export "$Root\$k" "$file" /y 2>&1 | Out-Null
                }
            }
        }
        $conn = "Registry::$Root\Printers\Connections"
        if (Test-Path $conn) {
            foreach ($c in @(Get-ChildItem $conn -ErrorAction SilentlyContinue)) {
                $name = $c.PSChildName
                if (Test-Keep ($name -replace ',', '\')) { Log 'UserConnection' $User $name 'Kept'; continue }
                $path = $c.PSPath
                Invoke-Change { Remove-Item -Path $path -Recurse -Force -ErrorAction Stop } 'UserConnection' $User $name 'connection key'
            }
        }
        foreach ($sub in 'PrinterPorts', 'Devices') {
            $rp = "Registry::$Root\Software\Microsoft\Windows NT\CurrentVersion\$sub"
            $item = Get-Item $rp -ErrorAction SilentlyContinue
            if (-not $item) { continue }
            foreach ($prop in @($item.Property | Where-Object { $_ -ne '(default)' })) {
                $data = $item.GetValue($prop)
                $pname = if ($data -is [string]) { ($data -split ',')[0].Trim() } else { $null }
                if ((Test-Keep $prop) -or (Test-Keep $pname)) { Log "User$sub" $User $prop 'Kept'; continue }
                Invoke-Change { Remove-ItemProperty -Path $rp -Name $prop -Force -ErrorAction Stop } "User$sub" $User $prop 'registry value'
            }
            $item = $null
        }
        $wp = "Registry::$Root\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        $w = Get-Item $wp -ErrorAction SilentlyContinue
        if ($w) {
            foreach ($vn in 'Device', 'UserSelectedDefault') {
                $v = $w.GetValue($vn, $null)
                if ($null -eq $v) { continue }
                $pname = if ($v -is [string]) { ($v -split ',')[0].Trim() } else { $null }
                if (Test-Keep $pname) { Log 'UserDefault' $User "$vn=$pname" 'Kept'; continue }
                Invoke-Change { Remove-ItemProperty -Path $wp -Name $vn -Force -ErrorAction Stop } 'UserDefault' $User "$vn=$pname" 'default printer value'
            }
            $w = $null
        }
    }

    if (-not $SkipMachine) {
        $printers = @(Get-Printer -ErrorAction SilentlyContinue)
        if (-not $printers) { $printers = @(Get-CimInstance Win32_Printer -ErrorAction SilentlyContinue) }
        foreach ($p in $printers) {
            if (Test-Keep $p.Name) { Log 'Machine' '' $p.Name 'Kept'; continue }
            $pn = $p.Name
            Invoke-Change {
                if (Get-Command Remove-Printer -ErrorAction SilentlyContinue) { Remove-Printer -Name $pn -ErrorAction Stop }
                else { Get-CimInstance Win32_Printer -Filter ("Name='{0}'" -f ($pn -replace '\\', '\\' -replace "'", "\'")) | Remove-CimInstance -ErrorAction Stop }
            } 'Machine' '' $pn 'printer'
        }
    }

    $loaded = @(Get-ChildItem Registry::HKEY_USERS | Where-Object { $_.PSChildName -match '^S-1-5-21-[\d-]+$' } | ForEach-Object PSChildName)
    foreach ($sid in $loaded) { Clear-Hive "HKEY_USERS\$sid" $sid }

    $profiles = Get-CimInstance Win32_UserProfile | Where-Object { $_.LocalPath -and -not $_.Special -and (Test-Path (Join-Path $_.LocalPath 'NTUSER.DAT')) }
    foreach ($pr in $profiles) {
        if ($loaded -contains $pr.SID) { continue }
        $tmp = 'Temp_' + ($pr.SID -replace '-', '_')
        $out = & reg.exe load "HKU\$tmp" (Join-Path $pr.LocalPath 'NTUSER.DAT') 2>&1
        if ($LASTEXITCODE -ne 0) { Log 'Profile' $pr.LocalPath '' 'Error' ("load failed: " + ($out -join ' ')); continue }
        try { Clear-Hive "HKEY_USERS\$tmp" $pr.LocalPath }
        finally {
            $ok = $false
            for ($i = 1; $i -le 5 -and -not $ok; $i++) {
                [GC]::Collect(); [GC]::WaitForPendingFinalizers(); Start-Sleep -Milliseconds 800
                & reg.exe unload "HKU\$tmp" 2>&1 | Out-Null
                $ok = ($LASTEXITCODE -eq 0)
            }
            if (-not $ok) { Log 'Profile' $pr.LocalPath $tmp 'Error' 'hive unload failed (cleared at reboot)' }
        }
    }
    if ($DoBackup -and -not $DryRun) { Log 'Backup' '' $bdir 'Saved' }
    $results
}

foreach ($c in $ComputerName) {
    if (-not $dry -and -not $PSCmdlet.ShouldProcess($c, 'Remove non-kept printers for machine and all profiles')) { continue }
    try {
        Invoke-Command -ComputerName $c -ScriptBlock $sb -ArgumentList $keep, $dry, [bool]$Backup, [bool]$SkipMachinePrinters -ErrorAction Stop |
            Select-Object @{n='Computer';e={$c}}, Scope, User, Item, Action, Note
    } catch {
        [pscustomobject]@{ Computer = $c; Scope = 'Connection'; User = ''; Item = ''; Action = 'Error'; Note = $_.Exception.Message }
    }
}
