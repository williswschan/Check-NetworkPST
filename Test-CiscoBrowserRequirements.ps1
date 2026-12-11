$Script:CheckNames = @(
    "1 VPN agent",
    "2 Cisco UI",
    "3 Wi-Fi address",
    "4 Untrusted network",
    "5 Headend probe",
    "6 Not VPN certificate",
    "7 HTTP login redirect"
)
$Script:CheckStatus = @{}
$Script:CheckDetail = @{}
$Script:ProfilePath = ""

Function Initialize-CheckBoard {
    ForEach ($Name In $Script:CheckNames) {
        $Script:CheckStatus[$Name] = "FAIL"
        $Script:CheckDetail[$Name] = "Not checked yet."
    }
}

Function Show-CheckBoard {
    Clear-Host
    Write-Host "[INFO] Cisco browser monitor. Close this window to stop."
    Write-Host "[INFO] User=$env:USERNAME Computer=$env:COMPUTERNAME Updated=$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))"
    If ($Script:ProfilePath -Ne "") {
        Write-Host "[INFO] Profile=$Script:ProfilePath"
    }
    Else {
        Write-Host "[WARN] No Cisco VPN profile XML was found."
    }
    Write-Host ""

    $PassCount = 0
    $FailCount = 0
    ForEach ($Name In $Script:CheckNames) {
        $Status = [String]$Script:CheckStatus[$Name]
        $Detail = [String]$Script:CheckDetail[$Name]
        If ($Status -Eq "PASS") {
            $PassCount = $PassCount + 1
            Write-Host "[INFO] PASS  $Name - $Detail" -ForegroundColor Green
        }
        ElseIf ($Status -Eq "WARN") {
            $FailCount = $FailCount + 1
            Write-Host "[WARN] WARN  $Name - $Detail" -ForegroundColor Yellow
        }
        Else {
            $FailCount = $FailCount + 1
            Write-Host "[ERROR] FAIL  $Name - $Detail" -ForegroundColor Red
        }
    }

    Write-Host ""
    Write-Host "[INFO] Passed=$PassCount Failed=$FailCount"
    If ($FailCount -Gt 0) {
        Write-Host "[ERROR] The lines still on FAIL are the reason the Cisco browser is not showing." -ForegroundColor Red
    }
    Else {
        Write-Host "[INFO] Every requirement is passing." -ForegroundColor Green
    }
}

Function Write-CheckResult {
    Param(
        [String]$Name,
        [String]$Status,
        [String]$Detail
    )

    $Script:CheckStatus[$Name] = $Status
    $Script:CheckDetail[$Name] = $Detail
    Show-CheckBoard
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

Function Read-XmlDocument {
    Param(
        [String]$Path
    )

    $Document = New-Object System.Xml.XmlDocument
    $Document.Load($Path)
    Return $Document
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

Function Test-VpnAgent {
    $Service = Get-Service -Name "csc_vpnagent" -ErrorAction SilentlyContinue
    If ($Service -Eq $Null) {
        $Service = Get-Service -Name "vpnagent" -ErrorAction SilentlyContinue
    }

    $Process = Get-Process -Name "csc_vpnagent" -ErrorAction SilentlyContinue
    If ($Process -Eq $Null) {
        $Process = Get-Process -Name "vpnagent" -ErrorAction SilentlyContinue
    }

    If ($Service -Ne $Null -And $Service.Status -Eq "Running") {
        Write-CheckResult -Name "1 VPN agent" -Status "PASS" -Detail "Service $($Service.Name) is running."
        Return
    }

    If ($Process -Ne $Null) {
        Write-CheckResult -Name "1 VPN agent" -Status "PASS" -Detail "Process $($Process[0].ProcessName) is running."
        Return
    }

    Write-CheckResult -Name "1 VPN agent" -Status "FAIL" -Detail "csc_vpnagent is not running. Detection cannot start."
}

Function Test-CiscoUi {
    $CurrentSessionId = (Get-Process -Id $PID).SessionId
    $UiProcesses = @(Get-Process -Name "csc_ui" -ErrorAction SilentlyContinue)
    If ($UiProcesses.Count -Eq 0) {
        $UiProcesses = @(Get-Process -Name "vpnui" -ErrorAction SilentlyContinue)
    }

    If ($UiProcesses.Count -Eq 0) {
        Write-CheckResult -Name "2 Cisco UI" -Status "FAIL" -Detail "csc_ui.exe is not running. The Cisco browser has no window to show."
        Return
    }

    $SameSession = $UiProcesses | Where-Object { $_.SessionId -Eq $CurrentSessionId }
    If ($SameSession -Eq $Null) {
        Write-CheckResult -Name "2 Cisco UI" -Status "FAIL" -Detail "csc_ui.exe is running in another session, not this logged-on session $CurrentSessionId."
        Return
    }

    Write-CheckResult -Name "2 Cisco UI" -Status "PASS" -Detail "csc_ui.exe is running in this session."
}

Function Get-ConnectedWifiAdapters {
    $Adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -Eq "Up" -And (
            $_.PhysicalMediaType -Eq "Native 802.11" -Or
            $_.InterfaceDescription -Match "Wi-Fi|Wireless|WLAN"
        )
    })

    Return $Adapters
}

Function Test-WifiAddress {
    $Adapters = @(Get-ConnectedWifiAdapters)
    If ($Adapters.Count -Eq 0) {
        Write-CheckResult -Name "3 Wi-Fi address" -Status "FAIL" -Detail "No connected Wi-Fi adapter with an address was found."
        Return $Adapters
    }

    $Usable = @()
    ForEach ($Adapter In $Adapters) {
        $Addresses = @(Get-NetIPAddress -InterfaceIndex $Adapter.ifIndex -ErrorAction SilentlyContinue | Where-Object {
            $_.IPAddress -NotLike "169.254.*" -And
            $_.IPAddress -NotLike "fe80:*" -And
            $_.IPAddress -Ne "127.0.0.1"
        })

        If ($Addresses.Count -Gt 0) {
            $AddressList = ($Addresses | ForEach-Object { $_.IPAddress }) -Join ", "
            $Usable += $Adapter
            Write-CheckResult -Name "3 Wi-Fi address" -Status "PASS" -Detail "$($Adapter.Name) has $AddressList."
        }
    }

    If ($Usable.Count -Eq 0) {
        Write-CheckResult -Name "3 Wi-Fi address" -Status "FAIL" -Detail "Wi-Fi is connected but has no usable IP address yet."
    }

    Return $Usable
}

Function Test-SuffixMatch {
    Param(
        [String]$Suffix,
        [String]$Pattern
    )

    $SuffixText = $Suffix.Trim().ToLower()
    $PatternText = $Pattern.Trim().ToLower()
    If ($SuffixText -Eq "" -Or $PatternText -Eq "") {
        Return $False
    }

    If ($PatternText.StartsWith("*.")) {
        $Tail = $PatternText.Substring(2)
        If ($SuffixText -Eq $Tail -Or $SuffixText.EndsWith(".$Tail")) {
            Return $True
        }
        Return $False
    }

    If ($SuffixText -Eq $PatternText -Or $SuffixText.EndsWith(".$PatternText")) {
        Return $True
    }

    Return $False
}

Function Test-UntrustedNetwork {
    Param(
        [System.Xml.XmlDocument]$Document,
        $Adapters
    )

    If ($Document -Eq $Null) {
        Write-CheckResult -Name "4 Untrusted network" -Status "FAIL" -Detail "No Cisco VPN profile was found, so the trusted DNS domains are unknown."
        Return
    }

    If ($Adapters -Eq $Null -Or @($Adapters).Count -Eq 0) {
        Write-CheckResult -Name "4 Untrusted network" -Status "FAIL" -Detail "No connected Wi-Fi adapter to compare with the trusted DNS domains."
        Return
    }

    $DomainText = Get-FirstXmlValue -Document $Document -TagName "TrustedDNSDomains"
    If ($DomainText -Eq $Null -Or $DomainText -Eq "") {
        Write-CheckResult -Name "4 Untrusted network" -Status "WARN" -Detail "The profile has no TrustedDNSDomains list."
        Return
    }

    $Patterns = @($DomainText.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ -Ne "" })
    $Matched = @()

    ForEach ($Adapter In @($Adapters)) {
        $DnsClient = Get-DnsClient -InterfaceIndex $Adapter.ifIndex -ErrorAction SilentlyContinue
        $Suffix = ""
        If ($DnsClient -Ne $Null) {
            $Suffix = [String]$DnsClient.ConnectionSpecificSuffix
        }

        ForEach ($Pattern In $Patterns) {
            If (Test-SuffixMatch -Suffix $Suffix -Pattern $Pattern) {
                $Matched += "$($Adapter.Name) suffix '$Suffix' matches '$Pattern'"
            }
        }
    }

    If ($Matched.Count -Gt 0) {
        Write-CheckResult -Name "4 Untrusted network" -Status "FAIL" -Detail ($Matched -Join "; ")
        Return
    }

    Write-CheckResult -Name "4 Untrusted network" -Status "PASS" -Detail "Wi-Fi DNS suffix does not match the trusted domains ($DomainText)."
}

Function Test-CertificateMatchesHost {
    Param(
        [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate,
        [String]$HostName
    )

    $HostText = $HostName.Trim().ToLower()
    $Names = New-Object System.Collections.Generic.List[String]
    $SubjectName = $Certificate.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::DnsName, $False)
    If ($SubjectName -Ne $Null -And $SubjectName -Ne "") {
        $Names.Add($SubjectName.ToLower())
    }

    ForEach ($Extension In $Certificate.Extensions) {
        If ($Extension.Oid.Value -Ne "2.5.29.17") {
            Continue
        }

        $Formatted = (New-Object System.Security.Cryptography.AsnEncodedData($Extension.Oid, $Extension.RawData)).Format($False)
        ForEach ($Line In ($Formatted -Split "`n")) {
            $Entry = $Line.Trim().ToLower()
            If ($Entry.StartsWith("dns name=")) {
                $Names.Add($Entry.Substring(9).Trim())
            }
        }
    }

    ForEach ($Name In $Names) {
        If ($Name -Eq $HostText) {
            Return $True
        }
        If ($Name.StartsWith("*.")) {
            $Tail = $Name.Substring(2)
            $Needed = $Tail.Length + 1
            If ($HostText.Length -Gt $Needed -And $HostText.EndsWith(".$Tail")) {
                $Prefix = $HostText.Substring(0, $HostText.Length - $Needed)
                If ($Prefix.Contains(".") -Eq $False -And $Prefix -Ne "") {
                    Return $True
                }
            }
        }
    }

    Return $False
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

Function Invoke-TlsProbe {
    Param(
        [String]$HostName,
        [Int]$TimeoutMs
    )

    $Outcome = [PSCustomObject]@{
        Kind = "Timeout"
        Detail = "No TLS answer before timeout."
        Certificate = $Null
    }
    $Tcp = $Null
    $Ssl = $Null
    $Script:ProbeCertificate = $Null

    Try {
        $Tcp = New-Object System.Net.Sockets.TcpClient
        $Connect = $Tcp.BeginConnect($HostName, 443, $Null, $Null)
        $Finished = $Connect.AsyncWaitHandle.WaitOne($TimeoutMs, $False)
        If ($Finished -Eq $False) {
            $Outcome.Kind = "Timeout"
            $Outcome.Detail = "TLS connection timed out before Server Hello."
            Return $Outcome
        }

        Try {
            $Tcp.EndConnect($Connect)
        }
        Catch {
            $Outcome.Kind = "Reset"
            $Outcome.Detail = "Connection closed before Server Hello: $($_.Exception.Message)"
            Return $Outcome
        }

        $Callback = {
            Param($Sender, $Certificate, $Chain, $PolicyErrors)
            If ($Certificate -Ne $Null) {
                $Script:ProbeCertificate = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 $Certificate
            }
            Return $True
        }

        $Ssl = New-Object System.Net.Security.SslStream($Tcp.GetStream(), $False, $Callback)
        Try {
            $Ssl.AuthenticateAsClient($HostName)
        }
        Catch {
            If ($Script:ProbeCertificate -Eq $Null) {
                $Outcome.Kind = "Reset"
                $Outcome.Detail = "TLS ended before a certificate was received: $($_.Exception.Message)"
                Return $Outcome
            }
        }

        $Outcome.Certificate = $Script:ProbeCertificate
        If ($Script:ProbeCertificate -Eq $Null) {
            $Outcome.Kind = "Reset"
            $Outcome.Detail = "TLS completed without a certificate."
            Return $Outcome
        }

        $Outcome.Kind = "Certificate"
        $Outcome.Detail = $Script:ProbeCertificate.Subject
        Return $Outcome
    }
    Catch {
        $Outcome.Kind = "Reset"
        $Outcome.Detail = $_.Exception.Message
        Return $Outcome
    }
    Finally {
        If ($Ssl -Ne $Null) {
            $Ssl.Dispose()
        }
        If ($Tcp -Ne $Null) {
            $Tcp.Close()
        }
    }
}

Function Invoke-HttpProbe {
    Param(
        [String]$HostName,
        [Int]$TimeoutMs
    )

    $Outcome = [PSCustomObject]@{
        Kind = "Timeout"
        StatusCode = 0
        Location = ""
        Detail = "No HTTP answer."
    }

    Try {
        $Request = [System.Net.HttpWebRequest]::Create("http://$HostName/")
        $Request.AllowAutoRedirect = $False
        $Request.Timeout = $TimeoutMs
        $Request.ReadWriteTimeout = $TimeoutMs
        $Request.Method = "GET"
        $Request.KeepAlive = $False
        $Request.UserAgent = "Mozilla/5.0"
        $Response = $Request.GetResponse()
        $Outcome.StatusCode = [Int]$Response.StatusCode
        $Outcome.Location = [String]$Response.Headers["Location"]
        $Outcome.Kind = "Response"
        $Outcome.Detail = "HTTP $($Outcome.StatusCode)"
        $Response.Close()
    }
    Catch [System.Net.WebException] {
        $HttpResponse = $_.Exception.Response
        If ($HttpResponse -Ne $Null) {
            $Outcome.StatusCode = [Int]$HttpResponse.StatusCode
            $Outcome.Location = [String]$HttpResponse.Headers["Location"]
            $Outcome.Kind = "Response"
            $Outcome.Detail = "HTTP $($Outcome.StatusCode)"
            $HttpResponse.Close()
        }
        Else {
            $Outcome.Kind = "Timeout"
            $Outcome.Detail = $_.Exception.Message
        }
    }
    Catch {
        $Outcome.Kind = "Timeout"
        $Outcome.Detail = $_.Exception.Message
    }

    Return $Outcome
}

Function Test-IpAddress {
    Param(
        [String]$HostName
    )

    $Parsed = $Null
    Return [System.Net.IPAddress]::TryParse($HostName, [Ref]$Parsed)
}

Function Write-HeadendResults {
    Param(
        [String]$ProbeStatus,
        [String]$ProbeDetail,
        [String]$CertificateStatus,
        [String]$CertificateDetail,
        [String]$HttpStatus,
        [String]$HttpDetail
    )

    $Script:CheckStatus["5 Headend probe"] = $ProbeStatus
    $Script:CheckDetail["5 Headend probe"] = $ProbeDetail
    $Script:CheckStatus["6 Not VPN certificate"] = $CertificateStatus
    $Script:CheckDetail["6 Not VPN certificate"] = $CertificateDetail
    $Script:CheckStatus["7 HTTP login redirect"] = $HttpStatus
    $Script:CheckDetail["7 HTTP login redirect"] = $HttpDetail
    Show-CheckBoard
}

Function Test-HeadendProbe {
    Param(
        [System.Xml.XmlDocument]$Document,
        [Bool]$WifiReady
    )

    If ($WifiReady -Eq $False) {
        $Detail = "Wi-Fi has no address, so the headend was not probed this cycle."
        Write-HeadendResults -ProbeStatus "FAIL" -ProbeDetail $Detail -CertificateStatus "FAIL" -CertificateDetail $Detail -HttpStatus "FAIL" -HttpDetail $Detail
        Return
    }

    If ($Document -Eq $Null) {
        $Detail = "No Cisco VPN profile was found, so the headend address is unknown."
        Write-HeadendResults -ProbeStatus "FAIL" -ProbeDetail $Detail -CertificateStatus "FAIL" -CertificateDetail $Detail -HttpStatus "FAIL" -HttpDetail $Detail
        Return
    }

    $Addresses = @()
    ForEach ($RawAddress In @(Get-AllXmlValues -Document $Document -TagName "HostAddress")) {
        ForEach ($Endpoint In @(Get-ProbeEndpoints -Address $RawAddress)) {
            If ($Addresses -NotContains $Endpoint) {
                $Addresses += $Endpoint
            }
        }
    }
    If ($Addresses.Count -Eq 0) {
        $Detail = "The profile has no HostAddress entries."
        Write-HeadendResults -ProbeStatus "FAIL" -ProbeDetail $Detail -CertificateStatus "FAIL" -CertificateDetail $Detail -HttpStatus "FAIL" -HttpDetail $Detail
        Return
    }

    $SelectedEndpoints = @()
    ForEach ($PreferenceFile In @(Get-PreferenceFiles)) {
        Try {
            $Preference = Read-XmlDocument -Path $PreferenceFile
            $SelectedRaw = Get-FirstXmlValue -Document $Preference -TagName "DefaultHostAddress"
            $SelectedEndpoints = @(Get-ProbeEndpoints -Address $SelectedRaw)
            If ($SelectedEndpoints.Count -Gt 0) {
                Break
            }
        }
        Catch {
            Write-Host "[WARN] Could not read preference ${PreferenceFile}: $($_.Exception.Message)"
        }
    }

    $Targets = $Addresses
    $SelectionNote = "No selected headend in preferences. Probing every profile headend."
    If ($SelectedEndpoints.Count -Gt 0) {
        $SelectionNote = "Selected headend is $($SelectedEndpoints -Join ', ')."
        $Targets = $SelectedEndpoints
    }

    $TargetText = $Targets -Join ", "
    Write-HeadendResults -ProbeStatus "FAIL" -ProbeDetail "$SelectionNote Probing $TargetText." -CertificateStatus "FAIL" -CertificateDetail "$SelectionNote Probing $TargetText." -HttpStatus "FAIL" -HttpDetail "$SelectionNote Probing $TargetText."

    $FailureNotes = @()
    $CertificatePassDetail = $Null
    $CertificateFailNotes = @()
    $HttpPassDetail = $Null
    $HttpFailNotes = @()
    $PortalPassDetail = $Null
    $RedirectCodes = @(301, 302, 303, 307, 308)

    ForEach ($TargetHost In $Targets) {
        $Tls = Invoke-TlsProbe -HostName $TargetHost -TimeoutMs 8000
        $CertificateDifferent = $False
        $ThisCertificateDetail = ""

        If ($Tls.Kind -Ne "Certificate") {
            $CertificateFailNotes += "$TargetHost did not return a certificate. TLS $($Tls.Kind): $($Tls.Detail)"
        }
        Else {
            $SubjectText = [String]$Tls.Certificate.Subject
            $MatchesHost = Test-CertificateMatchesHost -Certificate $Tls.Certificate -HostName $TargetHost
            If ($MatchesHost -Eq $True) {
                $ThisCertificateDetail = "$TargetHost certificate matches that address, so this is the company VPN certificate. Subject: $SubjectText."
                $CertificateFailNotes += $ThisCertificateDetail
            }
            Else {
                $CertificateDifferent = $True
                $ThisCertificateDetail = "$TargetHost certificate does not name that address. Subject: $SubjectText."
                If (Test-IpAddress -HostName $TargetHost) {
                    $ThisCertificateDetail = "$ThisCertificateDetail The saved address is an IP, so a company certificate issued to a DNS name also fails this name match."
                }
                If ($CertificatePassDetail -Eq $Null) {
                    $CertificatePassDetail = $ThisCertificateDetail
                }
            }
        }

        $Http = Invoke-HttpProbe -HostName $TargetHost -TimeoutMs 8000
        $HttpRedirect = $False
        $ThisHttpDetail = ""
        If ($Http.Kind -Eq "Response" -And $RedirectCodes -Contains $Http.StatusCode -And $Http.Location -Ne "") {
            $HttpRedirect = $True
            $ThisHttpDetail = "$TargetHost returned HTTP $($Http.StatusCode) to $($Http.Location)."
            If ($HttpPassDetail -Eq $Null) {
                $HttpPassDetail = $ThisHttpDetail
            }
        }
        Else {
            $HttpFailNotes += "$TargetHost did not return a login redirect. $($Http.Detail)"
        }

        If ($CertificateDifferent -Eq $True -And $HttpRedirect -Eq $True) {
            $PortalPassDetail = "$TargetHost returned a different certificate and HTTP $($Http.StatusCode) to $($Http.Location)."
            $CertificatePassDetail = $ThisCertificateDetail
            $HttpPassDetail = $ThisHttpDetail
            Break
        }
        ElseIf ($Tls.Kind -Ne "Certificate") {
            $FailureNotes += "$TargetHost TLS $($Tls.Kind): $($Tls.Detail)"
        }
        ElseIf ($CertificateDifferent -Eq $False) {
            $OwnVpnNote = "$TargetHost presented its own VPN certificate. This is not a captive-portal answer."
            If ($HttpRedirect -Eq $True) {
                $OwnVpnNote = "$OwnVpnNote HTTP $($Http.StatusCode) to $($Http.Location)."
            }
            $FailureNotes += $OwnVpnNote
        }
        Else {
            $FailureNotes += "$TargetHost presented a different certificate, but the HTTP probe did not return a login redirect. $($Http.Detail)"
        }
    }

    $CertificateStatus = "FAIL"
    $CertificateDetail = ($CertificateFailNotes -Join " ")
    If ($CertificatePassDetail -Ne $Null) {
        $CertificateStatus = "PASS"
        $CertificateDetail = $CertificatePassDetail
    }
    If ($CertificateDetail -Eq $Null -Or $CertificateDetail -Eq "") {
        $CertificateDetail = "No certificate comparison was completed."
    }

    $HttpStatus = "FAIL"
    $HttpDetail = ($HttpFailNotes -Join " ")
    If ($HttpPassDetail -Ne $Null) {
        $HttpStatus = "PASS"
        $HttpDetail = $HttpPassDetail
    }
    If ($HttpDetail -Eq $Null -Or $HttpDetail -Eq "") {
        $HttpDetail = "No HTTP probe was completed."
    }

    If ($PortalPassDetail -Ne $Null) {
        Write-HeadendResults -ProbeStatus "PASS" -ProbeDetail $PortalPassDetail -CertificateStatus "PASS" -CertificateDetail $CertificatePassDetail -HttpStatus "PASS" -HttpDetail $HttpPassDetail
        Return
    }

    $FailureText = $FailureNotes -Join " "
    If ($FailureText -Eq $Null -Or $FailureText -Eq "") {
        $FailureText = "No headend probe looked like a captive portal."
    }
    Write-HeadendResults -ProbeStatus "FAIL" -ProbeDetail "$SelectionNote $FailureText A timeout can also mean Always On blocked this script." -CertificateStatus $CertificateStatus -CertificateDetail $CertificateDetail -HttpStatus $HttpStatus -HttpDetail $HttpDetail
}

$CheckIntervalSeconds = 5
Initialize-CheckBoard
Show-CheckBoard

While ($True) {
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

    $ProfileDocument = $Null
    If ($ActiveProfile -Ne $Null) {
        $ProfileDocument = $ActiveProfile.Document
        $Script:ProfilePath = $ActiveProfile.Path
    }
    Else {
        $Script:ProfilePath = ""
    }

    Test-VpnAgent
    Test-CiscoUi
    $WifiAdapters = @(Test-WifiAddress)
    $WifiReady = $False
    If ($WifiAdapters.Count -Gt 0) {
        $WifiReady = $True
    }
    Test-UntrustedNetwork -Document $ProfileDocument -Adapters $WifiAdapters
    Test-HeadendProbe -Document $ProfileDocument -WifiReady $WifiReady
    Start-Sleep -Seconds $CheckIntervalSeconds
}
