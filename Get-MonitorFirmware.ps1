#Requires -Version 5.1
<#
.SYNOPSIS
    Reads the firmware level reported by connected monitors.

.DESCRIPTION
    Identifies each active monitor from its EDID, then reads the VESA
    Display Firmware Level (DDC/CI VCP code 0xC9). The same query works
    for any brand that implements that standard code. A monitor that does
    not answer is reported as unavailable.

.PARAMETER Model
    Optional text filter matched against the DDC model, EDID name, and
    product code. Example: -Model 271E

.EXAMPLE
    .\Get-MonitorFirmware.ps1

.EXAMPLE
    .\Get-MonitorFirmware.ps1 -Model 271E

.NOTES
    FirmwareLevel is the two-byte value the panel returns on VCP 0xC9.
    Some vendors also publish a longer version string in their own tools.
#>
Param(
    [Parameter()]
    [String]$Model
)

$ErrorActionPreference = "Stop"

If (-Not ([System.Management.Automation.PSTypeName]"MonitorFirmwareNative").Type) {
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public class MonitorDdcResult
{
    public string GdiDeviceName;
    public string MonitorDeviceId;
    public string Capabilities;
    public bool FirmwareOk;
    public uint FirmwareCurrent;
    public uint FirmwareMaximum;
    public int FirmwareWin32Error;
    public bool VcpVersionOk;
    public uint VcpVersionCurrent;
    public bool ControllerOk;
    public uint ControllerCurrent;
    public uint ControllerMaximum;
    public string QueryError;
}

public static class MonitorFirmwareNative
{
    [StructLayout(LayoutKind.Sequential)]
    struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct MONITORINFOEX
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string szDevice;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DISPLAY_DEVICE
    {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceKey;
    }

    delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdcMonitor, ref RECT lprcMonitor, IntPtr dwData);

    [DllImport("user32.dll")]
    static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr lprcClip, MonitorEnumProc lpfnEnum, IntPtr dwData);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFOEX lpmi);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplayDevices(string lpDevice, uint iDevNum, ref DISPLAY_DEVICE lpDisplayDevice, uint dwFlags);

    [DllImport("dxva2.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, ref uint pdwNumberOfPhysicalMonitors);

    [DllImport("dxva2.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, uint dwPhysicalMonitorArraySize, IntPtr pPhysicalMonitorArray);

    [DllImport("dxva2.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool DestroyPhysicalMonitor(IntPtr hMonitor);

    [DllImport("dxva2.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetVCPFeatureAndVCPFeatureReply(
        IntPtr hPhysicalMonitor,
        byte bVCPCode,
        IntPtr pvct,
        ref uint pdwCurrentValue,
        ref uint pdwMaximumValue);

    [DllImport("dxva2.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetCapabilitiesStringLength(IntPtr hMonitor, ref uint pdwCapabilitiesStringLengthInCharacters);

    [DllImport("dxva2.dll", SetLastError = true, CharSet = CharSet.Ansi)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool CapabilitiesRequestAndCapabilitiesReply(
        IntPtr hMonitor,
        StringBuilder pszASCIICapabilitiesString,
        uint dwCapabilitiesStringLengthInCharacters);

    public static MonitorDdcResult[] ReadAll()
    {
        var Handles = new List<IntPtr>();
        MonitorEnumProc Callback = delegate (IntPtr hMonitor, IntPtr hdcMonitor, ref RECT lprcMonitor, IntPtr dwData)
        {
            Handles.Add(hMonitor);
            return true;
        };

        if (!EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, Callback, IntPtr.Zero))
        {
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "EnumDisplayMonitors failed");
        }

        var Results = new List<MonitorDdcResult>();
        int PhysicalSize = IntPtr.Size + (128 * 2);

        foreach (IntPtr HMonitor in Handles)
        {
            var Info = new MONITORINFOEX();
            Info.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
            string GdiName = "";
            if (GetMonitorInfo(HMonitor, ref Info) && Info.szDevice != null)
            {
                GdiName = Info.szDevice;
            }

            string MonitorDeviceId = FindMonitorDeviceId(GdiName);
            uint Count = 0;
            if (!GetNumberOfPhysicalMonitorsFromHMONITOR(HMonitor, ref Count) || Count == 0)
            {
                Results.Add(new MonitorDdcResult
                {
                    GdiDeviceName = GdiName,
                    MonitorDeviceId = MonitorDeviceId,
                    QueryError = "No physical monitor handle (" + Marshal.GetLastWin32Error() + ")"
                });
                continue;
            }

            IntPtr Buffer = Marshal.AllocHGlobal(PhysicalSize * (int)Count);
            try
            {
                if (!GetPhysicalMonitorsFromHMONITOR(HMonitor, Count, Buffer))
                {
                    Results.Add(new MonitorDdcResult
                    {
                        GdiDeviceName = GdiName,
                        MonitorDeviceId = MonitorDeviceId,
                        QueryError = "GetPhysicalMonitorsFromHMONITOR failed (" + Marshal.GetLastWin32Error() + ")"
                    });
                    continue;
                }

                for (int Index = 0; Index < Count; Index++)
                {
                    IntPtr Item = IntPtr.Add(Buffer, Index * PhysicalSize);
                    IntPtr Physical = Marshal.ReadIntPtr(Item);
                    var Reading = ReadPhysicalMonitor(Physical, GdiName, MonitorDeviceId);
                    Results.Add(Reading);
                    if (Physical != IntPtr.Zero)
                    {
                        DestroyPhysicalMonitor(Physical);
                    }
                }
            }
            finally
            {
                Marshal.FreeHGlobal(Buffer);
            }
        }

        GC.KeepAlive(Callback);
        return Results.ToArray();
    }

    static string FindMonitorDeviceId(string GdiName)
    {
        if (string.IsNullOrEmpty(GdiName))
        {
            return "";
        }

        for (uint Child = 0; Child < 16; Child++)
        {
            var Device = new DISPLAY_DEVICE();
            Device.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
            if (!EnumDisplayDevices(GdiName, Child, ref Device, 0))
            {
                break;
            }

            if (Device.DeviceID != null && Device.DeviceID.StartsWith("MONITOR\\", StringComparison.OrdinalIgnoreCase))
            {
                return Device.DeviceID;
            }
        }

        return "";
    }

    static bool TryGetVcp(IntPtr Physical, byte Code, out uint Current, out uint Maximum, out int Error)
    {
        Current = 0;
        Maximum = 0;
        Error = 0;
        for (int Attempt = 0; Attempt < 5; Attempt++)
        {
            uint NextCurrent = 0;
            uint NextMaximum = 0;
            bool Ok = GetVCPFeatureAndVCPFeatureReply(Physical, Code, IntPtr.Zero, ref NextCurrent, ref NextMaximum);
            if (Ok)
            {
                Current = NextCurrent;
                Maximum = NextMaximum;
                Error = 0;
                return true;
            }

            Error = Marshal.GetLastWin32Error();
            System.Threading.Thread.Sleep(150);
        }

        return false;
    }

    static string TryGetCapabilities(IntPtr Physical)
    {
        for (int Attempt = 0; Attempt < 3; Attempt++)
        {
            uint Length = 0;
            if (GetCapabilitiesStringLength(Physical, ref Length) && Length > 0 && Length < 8192)
            {
                var Caps = new StringBuilder((int)Length);
                if (CapabilitiesRequestAndCapabilitiesReply(Physical, Caps, Length))
                {
                    return Caps.ToString();
                }
            }

            System.Threading.Thread.Sleep(150);
        }

        return "";
    }

    static MonitorDdcResult ReadPhysicalMonitor(IntPtr Physical, string GdiName, string MonitorDeviceId)
    {
        var Reading = new MonitorDdcResult
        {
            GdiDeviceName = GdiName,
            MonitorDeviceId = MonitorDeviceId,
            Capabilities = ""
        };

        uint Current = 0;
        uint Maximum = 0;
        int Error = 0;
        Reading.FirmwareOk = TryGetVcp(Physical, 0xC9, out Current, out Maximum, out Error);
        Reading.FirmwareWin32Error = Error;
        Reading.FirmwareCurrent = Current;
        Reading.FirmwareMaximum = Maximum;

        Current = 0;
        Maximum = 0;
        Reading.VcpVersionOk = TryGetVcp(Physical, 0xDF, out Current, out Maximum, out Error);
        Reading.VcpVersionCurrent = Reading.VcpVersionOk ? Current : 0;

        Current = 0;
        Maximum = 0;
        Reading.ControllerOk = TryGetVcp(Physical, 0xC8, out Current, out Maximum, out Error);
        if (Reading.ControllerOk)
        {
            Reading.ControllerCurrent = Current;
            Reading.ControllerMaximum = Maximum;
        }

        Reading.Capabilities = TryGetCapabilities(Physical);
        return Reading;
    }
}
"@
}

Function Convert-MonitorEdidString {
    Param(
        [UInt16[]]$Words
    )

    If ($Null -Eq $Words) {
        Return ""
    }

    $Chars = New-Object System.Collections.Generic.List[Char]
    ForEach ($Word In $Words) {
        If ($Word -Eq 0) {
            Break
        }

        $Chars.Add([Char]$Word)
    }

    Return (-Join $Chars).Trim()
}

Function Get-CapabilityField {
    Param(
        [String]$Capabilities,
        [String]$Name
    )

    If ([String]::IsNullOrWhiteSpace($Capabilities)) {
        Return ""
    }

    $Pattern = [Regex]::Escape($Name) + '\(([^)]*)\)'
    $Match = [Regex]::Match($Capabilities, $Pattern)
    If ($Match.Success) {
        Return $Match.Groups[1].Value.Trim()
    }

    Return ""
}

Function Get-PnpHardwareId {
    Param(
        [String]$DeviceId
    )

    If ([String]::IsNullOrWhiteSpace($DeviceId)) {
        Return ""
    }

    $Match = [Regex]::Match($DeviceId, '^MONITOR\\([^\\]+)\\')
    If ($Match.Success) {
        Return $Match.Groups[1].Value
    }

    Return ""
}

Function Convert-Win32Code {
    Param(
        [Int64]$Value
    )

    # Win32 HRESULTs arrive as negative Int32 values. A direct [UInt32] cast
    # throws "Value was either too large or too small for a UInt32."
    $Bytes = [System.BitConverter]::GetBytes($Value)
    Return [System.BitConverter]::ToUInt32($Bytes, 0)
}

Function Format-FirmwareLevel {
    Param(
        [Int64]$Current
    )

    $Bits = Convert-Win32Code -Value $Current
    $Major = [Int](($Bits -Shr 8) -Band 0xFF)
    $Minor = [Int]($Bits -Band 0xFF)
    Return ("{0}.{1}" -f $Major, $Minor)
}

Function Format-MccsVersion {
    Param(
        [Int64]$Current
    )

    Return (Format-FirmwareLevel -Current $Current)
}

Function Convert-DdcError {
    Param(
        [Int]$Win32Error
    )

    $Code = Convert-Win32Code -Value $Win32Error
    $Hex = "{0:X8}" -f $Code
    Switch ($Hex) {
        "C0262584" { Return "The monitor does not support VCP 0xC9 (Display Firmware Level)." }
        "C0262582" { Return "DDC/CI transmit failed. Enable DDC/CI in the monitor menu and try again." }
        "C0262583" { Return "DDC/CI receive failed. Enable DDC/CI in the monitor menu and try again." }
        "C0262585" { Return "The monitor returned data DDC/CI could not use." }
        "0000001F" { Return "The monitor did not answer this DDC/CI read. Wait a moment and run the script again." }
        "00000005" { Return "Windows denied the DDC/CI read." }
        Default { Return ("DDC/CI read failed (0x{0})." -f $Hex) }
    }
}

Function Get-ControllerName {
    Param(
        [Int]$ControllerId
    )

    $Names = @{
        1  = "Conexant"
        2  = "Genesis Microchip"
        3  = "Macronix"
        4  = "MRT"
        5  = "MStar"
        6  = "Myson"
        7  = "Philips"
        8  = "Pixelworks"
        9  = "Realtek"
        10 = "Sage"
        11 = "Silicon Image"
        12 = "SmartASIC"
        13 = "STMicroelectronics"
        14 = "Topro"
        15 = "Trumpion"
        16 = "Welltrend"
        17 = "Samsung"
        18 = "Novatek"
        19 = "STK"
        255 = "Manufacturer designed"
    }

    $Name = $Names[$ControllerId]
    If ([String]::IsNullOrWhiteSpace($Name)) {
        $Name = "Unknown"
    }

    Return ("{0} (0x{1:X2})" -f $Name, $ControllerId)
}

Function Get-ActiveMonitorEdid {
    $Records = @()
    $Instances = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID)
    ForEach ($Instance In $Instances) {
        If ($Instance.Active -Ne $True) {
            Continue
        }

        $Records += [PSCustomObject]@{
            InstanceName = [String]$Instance.InstanceName
            Manufacturer = Convert-MonitorEdidString -Words $Instance.ManufacturerName
            ProductCode  = Convert-MonitorEdidString -Words $Instance.ProductCodeID
            FriendlyName = Convert-MonitorEdidString -Words $Instance.UserFriendlyName
            SerialNumber = Convert-MonitorEdidString -Words $Instance.SerialNumberID
            Year         = [Int]$Instance.YearOfManufacture
            Week         = [Int]$Instance.WeekOfManufacture
        }
    }

    Return $Records
}

Function Find-EdidRecord {
    Param(
        $EdidRecords,
        [String]$HardwareId,
        [String]$CapabilityModel
    )

    $Match = $Null
    If (-Not [String]::IsNullOrWhiteSpace($HardwareId)) {
        $Match = @($EdidRecords | Where-Object { $_.InstanceName -Like "*\$HardwareId\*" } | Select-Object -First 1)
        If ($Match.Count -Gt 0) {
            Return $Match[0]
        }
    }

    If (-Not [String]::IsNullOrWhiteSpace($CapabilityModel)) {
        ForEach ($Record In $EdidRecords) {
            $Names = @([String]$Record.FriendlyName)
            $Prefix = [Regex]::Match([String]$Record.FriendlyName, '^[A-Za-z]{3} (.+)$')
            If ($Prefix.Success) {
                $Names += $Prefix.Groups[1].Value
            }

            ForEach ($Name In $Names) {
                If ([String]::IsNullOrWhiteSpace($Name)) {
                    Continue
                }

                $ModelStartsWithName = $CapabilityModel.StartsWith($Name, [StringComparison]::OrdinalIgnoreCase)
                $NameStartsWithModel = $Name.StartsWith($CapabilityModel, [StringComparison]::OrdinalIgnoreCase)
                If ($ModelStartsWithName -Or $NameStartsWithModel) {
                    Return $Record
                }
            }
        }
    }

    Return $Null
}

Function Get-MonitorFirmware {
    Param(
        [Parameter()]
        [String]$Model
    )

    $EdidRecords = @(Get-ActiveMonitorEdid)
    $Readings = @([MonitorFirmwareNative]::ReadAll())
    $Results = @()
    $UsedInstanceNames = New-Object System.Collections.Generic.List[String]

    ForEach ($Reading In $Readings) {
        Try {
        $CapabilityModel = Get-CapabilityField -Capabilities $Reading.Capabilities -Name "model"
        $MccsFromCaps = Get-CapabilityField -Capabilities $Reading.Capabilities -Name "mccs_ver"
        $MpuVersion = Get-CapabilityField -Capabilities $Reading.Capabilities -Name "mpu_ver"
        $HardwareId = Get-PnpHardwareId -DeviceId $Reading.MonitorDeviceId
        $Edid = Find-EdidRecord -EdidRecords $EdidRecords -HardwareId $HardwareId -CapabilityModel $CapabilityModel

        $Manufacturer = ""
        $ProductCode = ""
        $EdidName = ""
        $SerialNumber = ""
        $Manufactured = ""
        If ($Null -Ne $Edid) {
            $Manufacturer = [String]$Edid.Manufacturer
            $ProductCode = [String]$Edid.ProductCode
            $EdidName = [String]$Edid.FriendlyName
            $SerialNumber = [String]$Edid.SerialNumber
            If ($Edid.Year -Gt 0) {
                $Manufactured = ("{0}, week {1}" -f $Edid.Year, $Edid.Week)
            }

            If (-Not [String]::IsNullOrWhiteSpace($Edid.InstanceName) -And -Not $UsedInstanceNames.Contains([String]$Edid.InstanceName)) {
                $UsedInstanceNames.Add([String]$Edid.InstanceName)
            }
        }

        $ReportedModel = $CapabilityModel
        If ([String]::IsNullOrWhiteSpace($ReportedModel)) {
            $ReportedModel = $EdidName
        }
        If ([String]::IsNullOrWhiteSpace($ReportedModel)) {
            $ReportedModel = $Reading.GdiDeviceName
        }

        $FirmwareLevel = ""
        $FirmwareRaw = ""
        $DdcCi = "Available"
        $Note = "FirmwareLevel is VESA VCP 0xC9 (Display Firmware Level), read from the monitor over DDC/CI."
        If ($Manufacturer -Eq "PHL") {
            $Note = "$Note Philips SmartControl shows its own version string when the monitor publishes one."
        }

        If ($Reading.FirmwareOk) {
            $FirmwareLevel = Format-FirmwareLevel -Current $Reading.FirmwareCurrent
            $FirmwareRaw = ("0x{0:X4}" -f $Reading.FirmwareCurrent)
        }
        Else {
            $DdcCi = "Firmware unavailable"
            $FirmwareLevel = "Unavailable"
            $Note = Convert-DdcError -Win32Error $Reading.FirmwareWin32Error
        }

        If (-Not [String]::IsNullOrWhiteSpace($Reading.QueryError)) {
            $DdcCi = "Unavailable"
            $FirmwareLevel = "Unavailable"
            $Note = $Reading.QueryError
        }

        $MccsVersion = ""
        If ($Reading.VcpVersionOk) {
            $MccsVersion = Format-MccsVersion -Current $Reading.VcpVersionCurrent
        }
        ElseIf (-Not [String]::IsNullOrWhiteSpace($MccsFromCaps)) {
            $MccsVersion = $MccsFromCaps
        }

        $Controller = ""
        If ($Reading.ControllerOk) {
            $ControllerId = [Int]($Reading.ControllerCurrent -Band 0xFF)
            $Controller = Get-ControllerName -ControllerId $ControllerId
        }

        If (-Not [String]::IsNullOrWhiteSpace($MpuVersion)) {
            $Note = ("{0} Capabilities MPU version: {1}." -f $Note, $MpuVersion)
        }

        $Results += [PSCustomObject]@{
            Model          = $ReportedModel
            Manufacturer   = $Manufacturer
            EdidName       = $EdidName
            ProductCode    = $ProductCode
            SerialNumber   = $SerialNumber
            Manufactured   = $Manufactured
            FirmwareLevel  = $FirmwareLevel
            FirmwareRaw    = $FirmwareRaw
            MccsVersion    = $MccsVersion
            Controller     = $Controller
            Display        = $Reading.GdiDeviceName
            PnpId          = $HardwareId
            DdcCi          = $DdcCi
            Note           = $Note
        }
        }
        Catch {
            $Results += [PSCustomObject]@{
                Model          = [String]$Reading.GdiDeviceName
                Manufacturer   = ""
                EdidName       = ""
                ProductCode    = ""
                SerialNumber   = ""
                Manufactured   = ""
                FirmwareLevel  = "Unavailable"
                FirmwareRaw    = ""
                MccsVersion    = ""
                Controller     = ""
                Display        = [String]$Reading.GdiDeviceName
                PnpId          = ""
                DdcCi          = "Unavailable"
                Note           = ("Could not read this monitor: {0}" -f $_.Exception.Message)
            }
        }
    }

    ForEach ($Record In $EdidRecords) {
        If ($UsedInstanceNames.Contains([String]$Record.InstanceName)) {
            Continue
        }

        $Manufactured = ""
        If ($Record.Year -Gt 0) {
            $Manufactured = ("{0}, week {1}" -f $Record.Year, $Record.Week)
        }

        $ReportedModel = [String]$Record.FriendlyName
        If ([String]::IsNullOrWhiteSpace($ReportedModel)) {
            $ReportedModel = [String]$Record.ProductCode
        }

        $Results += [PSCustomObject]@{
            Model          = $ReportedModel
            Manufacturer   = [String]$Record.Manufacturer
            EdidName       = [String]$Record.FriendlyName
            ProductCode    = [String]$Record.ProductCode
            SerialNumber   = [String]$Record.SerialNumber
            Manufactured   = $Manufactured
            FirmwareLevel  = "Unavailable"
            FirmwareRaw    = ""
            MccsVersion    = ""
            Controller     = ""
            Display        = ""
            PnpId          = ""
            DdcCi          = "Unavailable"
            Note           = "Windows reported this display in EDID. It did not return a DDC/CI firmware reading."
        }
    }

    If (-Not [String]::IsNullOrWhiteSpace($Model)) {
        $Results = @($Results | Where-Object {
            $_.Model -Like "*$Model*" -Or $_.EdidName -Like "*$Model*" -Or $_.ProductCode -Like "*$Model*" -Or $_.PnpId -Like "*$Model*" -Or $_.Manufacturer -Like "*$Model*"
        })
    }

    Return @($Results | Sort-Object Manufacturer, Model)
}

If ($MyInvocation.InvocationName -Ne ".") {
    Try {
        $Report = @(Get-MonitorFirmware -Model $Model)
        If ($Report.Count -Eq 0) {
            Write-Warning "[WARN] No connected monitor matched this query."
            Exit 0
        }

        ForEach ($Item In $Report) {
            Write-Host ("[INFO] {0} firmware level {1}" -f $Item.Model, $Item.FirmwareLevel)
        }

        $Report | Format-List
    }
    Catch {
        Write-Error "[ERROR] Failed to read monitor firmware: $_"
        Exit 1
    }
}
