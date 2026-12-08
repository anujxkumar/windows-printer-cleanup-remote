<#
.SYNOPSIS
  Read-only inventory of machine printers and per-user printer connections (loaded and unloaded profiles) on remote PCs.
.EXAMPLE
  .\Get-PrinterInventory.ps1 -ComputerName PC-0142, PC-0143 | Export-Csv printers-before.csv -NoTypeInformation
#>
[CmdletBinding()]
param([Parameter(Mandatory)] [string[]] $ComputerName)

$sb = {
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($p in (Get-Printer -ErrorAction SilentlyContinue)) {
        $out.Add([pscustomobject]@{ Scope = 'Machine'; User = ''; Printer = $p.Name; Detail = "$($p.Type) $($p.PortName) $($p.DriverName)" })
    }
    function Read-Hive($root, $label) {
        $c = "Registry::$root\Printers\Connections"
        if (Test-Path $c) { Get-ChildItem $c | ForEach-Object { $out.Add([pscustomobject]@{ Scope = 'UserConnection'; User = $label; Printer = ($_.PSChildName -replace ',', '\'); Detail = '' }) } }
        $w = Get-ItemProperty "Registry::$root\Software\Microsoft\Windows NT\CurrentVersion\Windows" -ErrorAction SilentlyContinue
        if ($w.Device) { $out.Add([pscustomobject]@{ Scope = 'UserDefault'; User = $label; Printer = ($w.Device -split ',')[0]; Detail = '' }) }
    }
    $profiles = Get-CimInstance Win32_UserProfile | Where-Object { -not $_.Special -and $_.LocalPath }
    foreach ($pr in $profiles) {
        $label = Split-Path $pr.LocalPath -Leaf
        if (Test-Path "Registry::HKEY_USERS\$($pr.SID)") { Read-Hive "HKEY_USERS\$($pr.SID)" $label; continue }
        $dat = Join-Path $pr.LocalPath 'NTUSER.DAT'
        if (-not (Test-Path $dat)) { continue }
        $tmp = 'Inv_' + ($pr.SID -replace '-', '_')
        & reg.exe load "HKU\$tmp" "$dat" 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { $out.Add([pscustomobject]@{ Scope = 'Error'; User = $label; Printer = ''; Detail = 'hive load failed' }); continue }
        try { Read-Hive "HKEY_USERS\$tmp" $label }
        finally { [GC]::Collect(); [GC]::WaitForPendingFinalizers(); Start-Sleep -Milliseconds 500; & reg.exe unload "HKU\$tmp" 2>&1 | Out-Null }
    }
    $out
}
foreach ($c in $ComputerName) {
    try { Invoke-Command -ComputerName $c -ScriptBlock $sb -ErrorAction Stop | Select-Object @{n='Computer';e={$c}}, Scope, User, Printer, Detail }
    catch { [pscustomobject]@{ Computer = $c; Scope = 'Error'; User = ''; Printer = ''; Detail = $_.Exception.Message } }
}
