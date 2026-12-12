Param(
    [String]$Address
)

$Script:WatchIps = @{}
$Script:Sockets = @()
$Script:BoundIps = @()
$Script:SeenHttp = @{}
$Script:SeenTls = @{}

Function Test-IsAdministrator {
    $Identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $Principal = New-Object System.Security.Principal.WindowsPrincipal $Identity
    Return $Principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

Function Read-XmlDocument {
    Param(
        [String]$Path
    )

    $Document = New-Object System.Xml.XmlDocument
    $Document.Load($Path)
    Return $Document
}

Function Get-FirstXmlValue {
    Param(
        [System.Xml.XmlDocument]$Document,
        [String]$TagName
    )

    $Node = $Document.GetElementsByTagName($TagName) | Select-Object -First 1
    If ($Node -Eq $Null) {
        Return $Null
    }

    Return $Node.InnerText.Trim()
}

Function Get-AllXmlValues {
    Param(
        [System.Xml.XmlDocument]$Document,
        [String]$TagName
    )

    $Values = @()
    ForEach ($Node In $Document.GetElementsByTagName($TagName)) {
        $Text = $Node.InnerText.Trim()
        If ($Text -Ne "") {
            $Values += $Text
        }
    }

    Return $Values
}

Function Get-VpnProfileDocuments {
    $Folders = @(
        "C:\ProgramData\Cisco\Cisco Secure Client\VPN\Profile",
        "C:\ProgramData\Cisco\Cisco AnyConnect Secure Mobility Client\Profile"
    )
    $Documents = @()

    ForEach ($Folder In $Folders) {
        If (-Not (Test-Path -LiteralPath $Folder)) {
            Continue
        }

        $Files = Get-ChildItem -LiteralPath $Folder -Filter "*.xml" -File -ErrorAction SilentlyContinue
        ForEach ($File In $Files) {
            Try {
                $Document = Read-XmlDocument -Path $File.FullName
                $Documents += [PSCustomObject]@{
                    Path = $File.FullName
                    Document = $Document
                }
            }
            Catch {
                Write-Host "[WARN] Could not read profile $($File.FullName): $($_.Exception.Message)"
            }
        }
    }

    Return $Documents
}

Function Get-PreferenceFiles {
    $Paths = @(
        (Join-Path $env:LOCALAPPDATA "Cisco\Cisco Secure Client\VPN\preferences.xml"),
        (Join-Path $env:LOCALAPPDATA "Cisco\Cisco AnyConnect Secure Mobility Client\preferences.xml"),
        (Join-Path $env:APPDATA "Cisco\Cisco Secure Client\VPN\preferences.xml"),
        (Join-Path $env:APPDATA "Cisco\Cisco AnyConnect Secure Mobility Client\preferences.xml"),
        "C:\ProgramData\Cisco\Cisco Secure Client\VPN\preferences_global.xml",
        "C:\ProgramData\Cisco\Cisco AnyConnect Secure Mobility Client\preferences_global.xml"
    )

    $Existing = @()
    ForEach ($Path In $Paths) {
        If (Test-Path -LiteralPath $Path) {
            $Existing += $Path
        }
    }

    Return $Existing
}

Function Get-ProbeEndpoints {
    Param(
        [String]$Address
    )

    $Endpoints = @()
    If ($Address -Eq $Null -Or $Address.Trim() -Eq "") {
        Return $Endpoints
    }

    $Parts = $Address.Split(@(",", ";"), [System.StringSplitOptions]::RemoveEmptyEntries)
    ForEach ($Part In $Parts) {
        $Token = $Part.Trim()
        If ($Token -Eq "") {
            Continue
        }

        $Slash = $Token.IndexOf("/")
        If ($Slash -Gt 0) {
            $Token = $Token.Substring(0, $Slash).Trim()
        }

        $LastColon = $Token.LastIndexOf(":")
        If ($LastColon -Gt 0) {
            $PortText = $Token.Substring($LastColon + 1)
            $PortNumber = 0
            $PortIsNumber = [Int]::TryParse($PortText, [Ref]$PortNumber)
            $HostOnly = $Token.Substring(0, $LastColon)
            If ($PortIsNumber -Eq $True -And $HostOnly.Contains(":") -Eq $False -And $HostOnly -Ne "") {
                $Token = $HostOnly
            }
        }

        If ($Token -Ne "" -And $Endpoints -NotContains $Token) {
            $Endpoints += $Token
        }
    }

    Return $Endpoints
}

Function Get-ConfiguredVpnNames {
    If ($Address -Ne $Null -And $Address.Trim() -Ne "") {
        Return @(Get-ProbeEndpoints -Address $Address)
    }

    $Profiles = @(Get-VpnProfileDocuments)
    $ActiveProfile = $Null
    ForEach ($Entry In $Profiles) {
        $AlwaysOn = Get-FirstXmlValue -Document $Entry.Document -TagName "AlwaysOn"
        If ($AlwaysOn -Ne $Null) {
            $ActiveProfile = $Entry
            Break
        }
    }
    If ($ActiveProfile -Eq $Null -And $Profiles.Count -Gt 0) {
        $ActiveProfile = $Profiles[0]
    }

    $Names = @()
    If ($ActiveProfile -Ne $Null) {
        ForEach ($RawAddress In @(Get-AllXmlValues -Document $ActiveProfile.Document -TagName "HostAddress")) {
            ForEach ($Endpoint In @(Get-ProbeEndpoints -Address $RawAddress)) {
                If ($Names -NotContains $Endpoint) {
                    $Names += $Endpoint
                }
            }
        }
    }

    ForEach ($PreferenceFile In @(Get-PreferenceFiles)) {
        Try {
            $Preference = Read-XmlDocument -Path $PreferenceFile
            $SelectedRaw = Get-FirstXmlValue -Document $Preference -TagName "DefaultHostAddress"
            $Selected = @(Get-ProbeEndpoints -Address $SelectedRaw)
            If ($Selected.Count -Gt 0) {
                Return $Selected
            }
        }
        Catch {
            Write-Host "[WARN] Could not read preference ${PreferenceFile}: $($_.Exception.Message)"
        }
    }

    Return $Names
}

Function Resolve-WatchAddresses {
    Param(
        [String[]]$Names
    )

    $Addresses = @()
    ForEach ($Name In $Names) {
        $Parsed = $Null
        $IsIp = [System.Net.IPAddress]::TryParse($Name, [Ref]$Parsed)
        If ($IsIp -Eq $True) {
            If ($Parsed.AddressFamily -Eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
                If ($Addresses -NotContains $Parsed.ToString()) {
                    $Addresses += $Parsed.ToString()
                }
            }
            Else {
                Write-Host "[WARN] $Name is not an IPv4 address, so it is not watched."
            }
            Continue
        }

        Try {
            $Resolved = @([System.Net.Dns]::GetHostAddresses($Name))
        }
        Catch {
            Write-Host "[WARN] Could not resolve ${Name}: $($_.Exception.Message)"
            Continue
        }

        ForEach ($ResolvedAddress In $Resolved) {
            If ($ResolvedAddress.AddressFamily -Eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
                $Text = $ResolvedAddress.ToString()
                If ($Addresses -NotContains $Text) {
                    $Addresses += $Text
                }
            }
        }
    }

    Return $Addresses
}

Function Get-EgressAddresses {
    $LocalIps = @()
    ForEach ($RemoteIp In @($Script:WatchIps.Keys)) {
        $Client = $Null
        Try {
            $Client = New-Object System.Net.Sockets.UdpClient
            $Client.Connect($RemoteIp, 80)
            $LocalIp = $Client.Client.LocalEndPoint.Address.ToString()
            If ($LocalIp -Ne "0.0.0.0" -And $LocalIp -NotLike "169.254.*" -And $LocalIps -NotContains $LocalIp) {
                $LocalIps += $LocalIp
            }
        }
        Catch {
            Write-Host "[WARN] Could not choose a local address for ${RemoteIp}: $($_.Exception.Message)"
        }
        Finally {
            If ($Client -Ne $Null) {
                $Client.Close()
            }
        }
    }

    Return $LocalIps
}

Function Close-CaptureSockets {
    ForEach ($Socket In @($Script:Sockets)) {
        Try {
            $Socket.Close()
        }
        Catch {
        }
    }
    $Script:Sockets = @()
    $Script:BoundIps = @()
}

Function Update-CaptureSockets {
    $LocalIps = @(Get-EgressAddresses)
    $CurrentText = ($Script:BoundIps -Join ",")
    $NewText = ($LocalIps -Join ",")
    If ($CurrentText -Eq $NewText -And $Script:Sockets.Count -Gt 0) {
        Return
    }

    Close-CaptureSockets
    ForEach ($LocalIp In $LocalIps) {
        Try {
            $Socket = New-Object System.Net.Sockets.Socket ([System.Net.Sockets.AddressFamily]::InterNetwork), ([System.Net.Sockets.SocketType]::Raw), ([System.Net.Sockets.ProtocolType]::IP)
            $EndPoint = New-Object System.Net.IPEndPoint ([System.Net.IPAddress]::Parse($LocalIp), 0)
            $Socket.Bind($EndPoint)
            $Socket.SetSocketOption([System.Net.Sockets.SocketOptionLevel]::IP, [System.Net.Sockets.SocketOptionName]::HeaderIncluded, $True)
            $Enable = [BitConverter]::GetBytes(1)
            $Returned = New-Object Byte[] 4
            [Void]$Socket.IOControl([System.Net.Sockets.IOControlCode]::ReceiveAll, $Enable, $Returned)
            $Socket.ReceiveTimeout = 200
            $Script:Sockets += $Socket
            $Script:BoundIps += $LocalIp
            Write-Host "[INFO] Watching adapter address $LocalIp"
        }
        Catch {
            Write-Host "[WARN] Could not watch ${LocalIp}: $($_.Exception.Message)"
        }
    }
}

Function Get-ByteValue {
    Param(
        [Byte[]]$Buffer,
        [Int]$Index
    )

    Return [Int]$Buffer[$Index]
}

Function Test-RecentKey {
    Param(
        [Hashtable]$Table,
        [String]$Key,
        [Int]$Seconds
    )

    $Now = Get-Date
    If ($Table.ContainsKey($Key)) {
        $Age = ($Now - $Table[$Key]).TotalSeconds
        If ($Age -Lt $Seconds) {
            Return $True
        }
    }

    $Table[$Key] = $Now
    If ($Table.Count -Gt 300) {
        $Table.Clear()
        $Table[$Key] = $Now
    }
    Return $False
}

Function Read-VpnPacket {
    Param(
        [Byte[]]$Buffer,
        [Int]$Count
    )

    If ($Count -Lt 40) {
        Return
    }

    $Version = (Get-ByteValue -Buffer $Buffer -Index 0) -Shr 4
    If ($Version -Ne 4) {
        Return
    }

    $HeaderLength = ((Get-ByteValue -Buffer $Buffer -Index 0) -Band 15) * 4
    $Protocol = Get-ByteValue -Buffer $Buffer -Index 9
    If ($Protocol -Ne 6 -Or $Count -Lt ($HeaderLength + 20)) {
        Return
    }

    $SourceIp = "$($Buffer[12]).$($Buffer[13]).$($Buffer[14]).$($Buffer[15])"
    $DestinationIp = "$($Buffer[16]).$($Buffer[17]).$($Buffer[18]).$($Buffer[19])"
    If ($Script:WatchIps.ContainsKey($SourceIp) -Eq $False -And $Script:WatchIps.ContainsKey($DestinationIp) -Eq $False) {
        Return
    }

    $SourcePort = ((Get-ByteValue -Buffer $Buffer -Index $HeaderLength) -Shl 8) + (Get-ByteValue -Buffer $Buffer -Index ($HeaderLength + 1))
    $DestinationPort = ((Get-ByteValue -Buffer $Buffer -Index ($HeaderLength + 2)) -Shl 8) + (Get-ByteValue -Buffer $Buffer -Index ($HeaderLength + 3))
    $DataOffset = (((Get-ByteValue -Buffer $Buffer -Index ($HeaderLength + 12)) -Shr 4) -Band 15) * 4
    $PayloadStart = $HeaderLength + $DataOffset
    If ($PayloadStart -Ge $Count) {
        Return
    }

    $PayloadLength = $Count - $PayloadStart
    If ($PayloadLength -Lt 8) {
        Return
    }

    $Flow = "${SourceIp}:${SourcePort} -> ${DestinationIp}:${DestinationPort}"
    $Stamp = (Get-Date).ToString("HH:mm:ss")
    $FirstPayload = Get-ByteValue -Buffer $Buffer -Index $PayloadStart
    $SecondPayload = Get-ByteValue -Buffer $Buffer -Index ($PayloadStart + 1)
    $TlsPorts = @($SourcePort, $DestinationPort)
    If ($TlsPorts -Contains 443 -And $SecondPayload -Eq 3 -And ($FirstPayload -Eq 20 -Or $FirstPayload -Eq 21 -Or $FirstPayload -Eq 22 -Or $FirstPayload -Eq 23)) {
        $TlsKey = "TLS|$Flow"
        If ((Test-RecentKey -Table $Script:SeenTls -Key $TlsKey -Seconds 30) -Eq $False) {
            Write-Host "[INFO] $Stamp $Flow TLS encrypted, headers are not visible" -ForegroundColor Yellow
        }
        Return
    }

    $TextLength = $PayloadLength
    If ($TextLength -Gt 1500) {
        $TextLength = 1500
    }
    $Text = [System.Text.Encoding]::ASCII.GetString($Buffer, $PayloadStart, $TextLength)
    $IsHttp = $Text.StartsWith("HTTP/1.") -Or $Text.StartsWith("GET ") -Or $Text.StartsWith("POST ") -Or $Text.StartsWith("HEAD ") -Or $Text.StartsWith("PUT ") -Or $Text.StartsWith("DELETE ") -Or $Text.StartsWith("OPTIONS ")
    If ($IsHttp -Eq $False) {
        Return
    }

    $HeaderText = $Text
    $SplitAt = $Text.IndexOf("`r`n`r`n")
    If ($SplitAt -Gt 0) {
        $HeaderText = $Text.Substring(0, $SplitAt)
    }
    $Lines = @($HeaderText -Split "`r`n")
    If ($Lines.Count -Gt 20) {
        $Lines = @($Lines | Select-Object -First 20)
        $HeaderText = ($Lines -Join "`r`n")
    }

    $FirstLine = [String]$Lines[0]
    $HttpKey = "HTTP|$Flow|$FirstLine"
    If ((Test-RecentKey -Table $Script:SeenHttp -Key $HttpKey -Seconds 2) -Eq $True) {
        Return
    }

    $Color = "Gray"
    If ($FirstLine.StartsWith("HTTP/1.")) {
        $StatusParts = $FirstLine.Split(" ")
        $StatusCode = 0
        If ($StatusParts.Count -Gt 1) {
            [Void][Int]::TryParse($StatusParts[1], [Ref]$StatusCode)
        }
        $RedirectCodes = @(301, 302, 303, 307, 308)
        If ($RedirectCodes -Contains $StatusCode) {
            $Color = "Green"
        }
        ElseIf ($StatusCode -Ge 400) {
            $Color = "Red"
        }
        Else {
            $Color = "Cyan"
        }
    }

    Write-Host "[INFO] $Stamp $Flow" -ForegroundColor $Color
    ForEach ($Line In $Lines) {
        If ($Line -Ne "") {
            Write-Host $Line -ForegroundColor $Color
        }
    }
    Write-Host ""
}

If ((Test-IsAdministrator) -Eq $False) {
    Write-Error "[ERROR] Run this script from an elevated PowerShell window."
    Exit 1
}

$VpnNames = @(Get-ConfiguredVpnNames)
If ($VpnNames.Count -Eq 0) {
    Write-Error "[ERROR] No VPN server address was found. Pass -Address or check the Cisco profile."
    Exit 1
}

$WatchList = @(Resolve-WatchAddresses -Names $VpnNames)
If ($WatchList.Count -Eq 0) {
    Write-Error "[ERROR] The VPN server name did not resolve to an IPv4 address."
    Exit 1
}

ForEach ($WatchIp In $WatchList) {
    $Script:WatchIps[$WatchIp] = $True
}

Write-Host "[INFO] VPN server traffic watch. Close this window to stop."
Write-Host "[INFO] Watching $($VpnNames -Join ', ') at $($WatchList -Join ', ')"
Write-Host "[INFO] Cleartext HTTP shows the status and headers. Port 443 is encrypted."
Write-Host ""

$Buffer = New-Object Byte[] 65535
Try {
    Update-CaptureSockets
    If ($Script:Sockets.Count -Eq 0) {
        Write-Error "[ERROR] No local IPv4 address could be watched."
        Exit 1
    }

    $LastBind = Get-Date
    While ($True) {
        If (((Get-Date) - $LastBind).TotalSeconds -Gt 5) {
            Update-CaptureSockets
            $LastBind = Get-Date
        }

        ForEach ($Socket In @($Script:Sockets)) {
            Try {
                $Received = $Socket.Receive($Buffer)
                If ($Received -Gt 0) {
                    Read-VpnPacket -Buffer $Buffer -Count $Received
                }
            }
            Catch [System.Net.Sockets.SocketException] {
            }
            Catch {
            }
        }
    }
}
Finally {
    Close-CaptureSockets
}
