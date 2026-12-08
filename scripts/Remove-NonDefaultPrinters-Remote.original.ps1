# Run in PowerShell as Administrator

$ComputerName = Read-Host "Enter the computer name"

Invoke-Command -ComputerName $ComputerName -ScriptBlock {

    function Test-KeepPrinter {
        param(
            [string]$PrinterName
        )

        if ([string]::IsNullOrWhiteSpace($PrinterName)) {
            return $false
        }

        $keepPatterns = @(
            '^Fax$',
            '^Microsoft Print to PDF$',
            '^Microsoft XPS Document Writer$',
            '^OneNote(?: for Windows 10)?$',
            '^OneNote \(Desktop\)$',
            'PDF',
            'XPS',
            'Fax'
        )

        foreach ($pattern in $keepPatterns) {
            if ($PrinterName -match $pattern) {
                return $true
            }
        }

        return $false
    }

    function Get-PrinterNameFromRegistryData {
        param(
            [string]$ValueData
        )

        if ([string]::IsNullOrWhiteSpace($ValueData)) {
            return $null
        }

        # Common format: "Printer Name,winspool,NeXX:"
        return ($ValueData -split ',')[0].Trim()
    }

    function Remove-RegistryPrinterConnections {
        param(
            [string]$HiveRoot,
            [string]$UserLabel
        )

        $paths = @(
            "$HiveRoot\Printers\Connections",
            "$HiveRoot\Software\Microsoft\Windows NT\CurrentVersion\PrinterPorts",
            "$HiveRoot\Software\Microsoft\Windows NT\CurrentVersion\Devices",
            "$HiveRoot\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        )

        foreach ($path in $paths) {
            $regPath = "Registry::$path"

            if (-not (Test-Path $regPath)) {
                continue
            }

            try {
                if ($path -like "*\Printers\Connections") {
                    $children = @(Get-ChildItem $regPath -ErrorAction SilentlyContinue)

                    foreach ($child in $children) {
                        try {
                            $childName = $child.PSChildName

                            if (Test-KeepPrinter -PrinterName $childName) {
                                Write-Host "Keeping printer connection key for $UserLabel : $childName"
                                continue
                            }

                            Remove-Item -Path $child.PSPath -Recurse -Force -ErrorAction Stop
                            Write-Host "Removed printer connection key for $UserLabel : $childName"
                        }
                        catch {
                            Write-Warning "Failed removing printer connection key for $UserLabel : $($child.PSChildName) - $($_.Exception.Message)"
                        }
                    }

                    $children = $null
                }
                elseif ($path -like "*\PrinterPorts" -or $path -like "*\Devices") {
                    $item = Get-Item -Path $regPath -ErrorAction SilentlyContinue
                    $props = @($item.Property | Where-Object { $_ -ne '(default)' })

                    foreach ($prop in $props) {
                        try {
                            $valueData = $item.GetValue($prop)
                            $printerName = $null

                            if ($valueData -is [string]) {
                                $printerName = Get-PrinterNameFromRegistryData -ValueData $valueData
                            }

                            if ((Test-KeepPrinter -PrinterName $prop) -or (Test-KeepPrinter -PrinterName $printerName)) {
                                Write-Host "Keeping printer registry value for $UserLabel : $prop"
                                continue
                            }

                            Remove-ItemProperty -Path $regPath -Name $prop -Force -ErrorAction Stop
                            Write-Host "Removed printer registry value for $UserLabel : $prop"
                        }
                        catch {
                            Write-Warning "Failed removing printer registry value for $UserLabel : $prop - $($_.Exception.Message)"
                        }
                    }

                    $props = $null
                    $item = $null
                }
                elseif ($path -like "*\Windows") {
                    $item = Get-Item -Path $regPath -ErrorAction SilentlyContinue

                    foreach ($valueName in @('Device', 'UserSelectedDefault')) {
                        try {
                            $currentValue = $item.GetValue($valueName, $null)

                            if ($null -eq $currentValue) {
                                continue
                            }

                            $printerName = $null
                            if ($currentValue -is [string]) {
                                $printerName = Get-PrinterNameFromRegistryData -ValueData $currentValue
                            }

                            if (Test-KeepPrinter -PrinterName $printerName) {
                                Write-Host "Keeping $valueName for $UserLabel because it points to kept printer: $printerName"
                                continue
                            }

                            Remove-ItemProperty -Path $regPath -Name $valueName -Force -ErrorAction Stop
                            Write-Host "Cleared $valueName for $UserLabel"
                        }
                        catch {
                            Write-Warning "Failed clearing $valueName for $UserLabel - $($_.Exception.Message)"
                        }
                    }

                    $item = $null
                }
            }
            catch {
                Write-Warning "Error processing registry path $path for $UserLabel - $($_.Exception.Message)"
            }
        }
    }

    function Remove-MachinePrinters {
        Write-Host "Removing machine-wide printers on $env:COMPUTERNAME..."

        try {
            $printers = Get-Printer -ErrorAction Stop

            foreach ($printer in $printers) {
                try {
                    if (Test-KeepPrinter -PrinterName $printer.Name) {
                        Write-Host "Keeping machine printer: $($printer.Name)"
                        continue
                    }

                    Remove-Printer -Name $printer.Name -ErrorAction Stop
                    Write-Host "Removed machine printer: $($printer.Name)"
                }
                catch {
                    Write-Warning "Failed to remove machine printer: $($printer.Name) - $($_.Exception.Message)"
                }
            }
        }
        catch {
            Write-Warning "Get-Printer failed. Falling back to WMI."

            try {
                $printers = Get-WmiObject Win32_Printer

                foreach ($printer in $printers) {
                    try {
                        if (Test-KeepPrinter -PrinterName $printer.Name) {
                            Write-Host "Keeping machine printer: $($printer.Name)"
                            continue
                        }

                        $null = $printer.Delete()
                        Write-Host "Removed machine printer: $($printer.Name)"
                    }
                    catch {
                        Write-Warning "Failed to remove machine printer: $($printer.Name) - $($_.Exception.Message)"
                    }
                }
            }
            catch {
                Write-Warning "WMI fallback also failed - $($_.Exception.Message)"
            }
        }
    }

    function Unload-UserHive {
        param(
            [string]$TempHive
        )

        $maxAttempts = 5

        for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
            Start-Sleep -Milliseconds 700
            [System.GC]::Collect()
            [System.GC]::WaitForPendingFinalizers()
            Start-Sleep -Milliseconds 700

            $unloadOutput = & reg.exe unload "HKU\$TempHive" 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host "Unloaded hive $TempHive"
                return $true
            }

            if ($attempt -lt $maxAttempts) {
                Write-Warning "Unload attempt $attempt failed for ${TempHive}. Retrying..."
            }
            else {
                Write-Warning "Failed to unload hive ${TempHive} : $($unloadOutput -join ' ')"
            }
        }

        return $false
    }

    Write-Host "Starting printer removal on $env:COMPUTERNAME..."
    Remove-MachinePrinters

    Write-Host "Processing loaded user profiles..."

    $loadedSids = Get-ChildItem Registry::HKEY_USERS |
        Where-Object { $_.PSChildName -match '^S-1-5-21-.+' } |
        Select-Object -ExpandProperty PSChildName

    foreach ($sid in $loadedSids) {
        Remove-RegistryPrinterConnections -HiveRoot "HKEY_USERS\$sid" -UserLabel $sid
    }

    Write-Host "Processing unloaded user profiles..."

    $profiles = Get-CimInstance Win32_UserProfile |
        Where-Object {
            $_.LocalPath -and
            -not $_.Special -and
            (Test-Path (Join-Path $_.LocalPath 'NTUSER.DAT'))
        }

    foreach ($profile in $profiles) {
        $sid = $profile.SID

        if ($loadedSids -contains $sid) {
            continue
        }

        $ntUserPath = Join-Path $profile.LocalPath "NTUSER.DAT"
        $tempHive = "Temp_$($sid.Replace('-', '_'))"
        $hiveLoaded = $false

        try {
            $loadOutput = & reg.exe load "HKU\$tempHive" "$ntUserPath" 2>&1

            if ($LASTEXITCODE -ne 0) {
                Write-Warning "Could not load hive for $($profile.LocalPath): $($loadOutput -join ' ')"
                continue
            }

            $hiveLoaded = $true
            Start-Sleep -Milliseconds 500

            Remove-RegistryPrinterConnections -HiveRoot "HKEY_USERS\$tempHive" -UserLabel $profile.LocalPath
        }
        catch {
            Write-Warning "Failed processing hive for $($profile.LocalPath): $($_.Exception.Message)"
        }
        finally {
            if ($hiveLoaded) {
                [System.GC]::Collect()
                [System.GC]::WaitForPendingFinalizers()
                Start-Sleep -Milliseconds 1000
                Unload-UserHive -TempHive $tempHive | Out-Null
            }
        }
    }

    Write-Host "Finished removing printers for all users on $env:COMPUTERNAME"
}
