function Get-MemoryTypeName {
    param(
        [int]$TypeId
    )

    switch ($TypeId) {
        24 { return 'DDR3' }
        26 { return 'DDR4' }
        34 { return 'DDR5' }
        default { return "Unknown ($TypeId)" }
    }
}

$computer = Get-CimInstance Win32_ComputerSystem
$processor = Get-CimInstance Win32_Processor | Select-Object -First 1
$memoryArray = Get-CimInstance Win32_PhysicalMemoryArray | Select-Object -First 1
$memoryModules = Get-CimInstance Win32_PhysicalMemory

$totalCapacityGB = [math]::Round(($memoryModules | Measure-Object Capacity -Sum).Sum / 1GB, 2)

[pscustomobject]@{
    Manufacturer = $computer.Manufacturer
    Model = $computer.Model
    SystemSKU = $computer.SystemSKUNumber
    Processor = $processor.Name
    MemorySlots = $memoryArray.MemoryDevices
    TotalCapacityGB = $totalCapacityGB
} | Format-List

$memoryModules |
    Select-Object DeviceLocator,
        @{Name = 'CapacityGB'; Expression = { [math]::Round($_.Capacity / 1GB, 2) } },
        Speed,
        @{Name = 'Type'; Expression = { Get-MemoryTypeName -TypeId $_.SMBIOSMemoryType } },
        Manufacturer,
        PartNumber |
    Format-Table -AutoSize