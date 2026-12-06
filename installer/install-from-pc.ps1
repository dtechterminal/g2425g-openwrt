# install-from-pc.ps1 - install OpenWrt on a Nokia G-2425G whose stock
# firmware has no internet, with the help of a Windows PC on its LAN.
#
# In PowerShell (no admin needed), on a PC cabled to a LAN port of the box:
#
#   irm <release-url>/install-from-pc.ps1 | iex
#
# It downloads the release files with normal TLS checks, verifies them
# against the SHA-256 values pinned below, serves them over plain HTTP on
# the LAN and prints the one line to paste into the stock firmware's root
# shell. That line checks install.sh against its pinned SHA-256, and
# install.sh checks every other file the same way, so plain HTTP on the LAN
# is fine. If you give it a stock SSH user it runs that line over SSH.
#
# Optional, set before running:
#   $env:G2425G_BUNDLE = 'C:\path'  use release files already in that folder
#   $env:G2425G_IP     = '192.168.1.10'  this PC's address on the box's LAN
#   $env:G2425G_PORT   = '8000'      port to serve on (default: any free one)
#
# Works with Windows PowerShell 5.1 (Windows 10/11) and PowerShell 7.

function Install-G2425GFromPC {
	# ---- pinned by ci/build.sh when a release is made ----------------------
	$RELEASE = '@RELEASE@'
	$BASE_URL = '@BASE_URL@'
	$FACTORY = '@FACTORY@'
	$Pins = [ordered]@{
		'install.sh'  = '@SHA256_install@'
		'slotcompose' = '@SHA256_slotcompose@'
		'slotwrite'   = '@SHA256_slotwrite@'
		'bootflag'    = '@SHA256_bootflag@'
	}
	$Pins[$FACTORY] = '@SHA256_factory@'
	# ------------------------------------------------------------------------

	$Box = '192.168.1.254'
	$ErrorActionPreference = 'Stop'
	$ProgressPreference = 'SilentlyContinue'	# Invoke-WebRequest is very slow with it

	function Fail($msg) { Write-Host ''; Write-Host "ERROR: $msg" -ForegroundColor Red; throw 'g2425g-stop' }

	if (($RELEASE + $FACTORY + ($Pins.Values -join '')) -match '@') {
		Write-Host 'ERROR: this is the unreleased template. Use install-from-pc.ps1 from a release (see README).' -ForegroundColor Red
		return
	}
	Write-Host "OpenWrt for the Nokia G-2425G, release ${RELEASE}: offline install helper (Windows)"

	# ---- release files -------------------------------------------------------
	$Dir = Join-Path ([IO.Path]::GetTempPath()) ("g2425g-$RELEASE-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
	New-Item -ItemType Directory -Path $Dir | Out-Null
	$listener = $null
	$ps = $null
	try {
		try {
			[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
		} catch { }
		foreach ($f in @($Pins.Keys)) {
			$dst = Join-Path $Dir $f
			if ($env:G2425G_BUNDLE) {
				$src = Join-Path $env:G2425G_BUNDLE $f
				if (-not (Test-Path -LiteralPath $src)) { Fail "$src missing." }
				Copy-Item -LiteralPath $src -Destination $dst
			} else {
				Write-Host "downloading $f"
				$ok = $false
				for ($i = 0; $i -lt 3 -and -not $ok; $i++) {
					try {
						Invoke-WebRequest -UseBasicParsing -Uri ($BASE_URL.TrimEnd('/') + "/$f") -OutFile $dst
						$ok = $true
					} catch { Start-Sleep -Seconds 2 }
				}
				if (-not $ok) { Fail "download of $BASE_URL/$f failed. This PC needs internet for this step." }
			}
			$got = (Get-FileHash -Algorithm SHA256 -LiteralPath $dst).Hash.ToLower()
			if ($got -ne $Pins[$f]) { Fail "${f}: SHA-256 mismatch (got $got, expected $($Pins[$f]))." }
			Write-Host "${f}: SHA-256 OK"
		}

		# ---- this PC's address on the box's LAN --------------------------------
		$ip = $env:G2425G_IP
		if (-not $ip) {
			# a connected UDP socket picks the route; nothing is sent
			$u = New-Object Net.Sockets.UdpClient
			try {
				$u.Connect($Box, 9)
				$ip = $u.Client.LocalEndPoint.Address.ToString()
			} catch { } finally { $u.Close() }
		}
		if (-not $ip -or $ip -eq '0.0.0.0') {
			Fail "could not find this PC's address towards $Box. Is the PC cabled to the box? Set `$env:G2425G_IP to its address on the box's LAN."
		}
		if ($ip -notlike '192.168.1.*') {
			Write-Host "Note: $ip is not in 192.168.1.0/24. The box must be able to reach it." -ForegroundColor Yellow
		}

		# ---- serve ---------------------------------------------------------------
		$port = 0
		if ($env:G2425G_PORT) { $port = [int]$env:G2425G_PORT }
		$listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Parse($ip)), $port
		try { $listener.Start() } catch { Fail "cannot listen on ${ip}:$port ($($_.Exception.Message))." }
		$port = $listener.LocalEndpoint.Port
		$url = "http://${ip}:$port"

		# A tiny HTTP server in a background runspace: GET of the release files
		# only, one request per connection (what the box's curl/wget do).
		$server = {
			param($listener, $dir, $names)
			while ($true) {
				try { $c = $listener.AcceptTcpClient() } catch { return }
				try {
					$c.ReceiveTimeout = 15000
					$s = $c.GetStream()
					$r = New-Object IO.StreamReader($s, [Text.Encoding]::ASCII, $false, 4096, $true)
					$req = $r.ReadLine()
					while ($true) { $h = $r.ReadLine(); if ($null -eq $h -or $h -eq '') { break } }
					$name = $null
					if ($req -match '^(GET|HEAD) /([A-Za-z0-9._+-]+) HTTP/1\.[01]$' -and $names -contains $Matches[2]) {
						$name = $Matches[2]
					}
					if ($name) {
						$path = Join-Path $dir $name
						$len = (Get-Item -LiteralPath $path).Length
						$hdr = "HTTP/1.0 200 OK`r`nContent-Type: application/octet-stream`r`nContent-Length: $len`r`nConnection: close`r`n`r`n"
						$b = [Text.Encoding]::ASCII.GetBytes($hdr)
						$s.Write($b, 0, $b.Length)
						if ($Matches[1] -eq 'GET') {
							$fs = [IO.File]::OpenRead($path)
							try { $fs.CopyTo($s) } finally { $fs.Close() }
						}
					} else {
						$b = [Text.Encoding]::ASCII.GetBytes("HTTP/1.0 404 Not Found`r`nContent-Length: 0`r`nConnection: close`r`n`r`n")
						$s.Write($b, 0, $b.Length)
					}
					$s.Flush()
				} catch { } finally { $c.Close() }
			}
		}
		$ps = [PowerShell]::Create()
		[void]$ps.AddScript($server).AddArgument($listener).AddArgument($Dir).AddArgument([string[]]@($Pins.Keys))
		[void]$ps.BeginInvoke()

		$pin = $Pins['install.sh']
		$line = "curl -fsSo /tmp/i.sh $url/install.sh && echo `"$pin  /tmp/i.sh`" > /tmp/i.sum && sha256sum -c /tmp/i.sum && sh /tmp/i.sh --base-url $url"
		$wline = "wget -qO /tmp/i.sh $url/install.sh && echo `"$pin  /tmp/i.sh`" > /tmp/i.sum && sha256sum -c /tmp/i.sum && sh /tmp/i.sh --base-url $url"

		Write-Host ''
		Write-Host "Serving the release on $url"
		Write-Host ''
		Write-Host "Paste this into the stock firmware's root shell:"
		Write-Host ''
		Write-Host $line -ForegroundColor Cyan
		Write-Host ''
		Write-Host "(no curl on the box? use: $wline)"
		Write-Host ''
		Write-Host "If Windows asks whether PowerShell may accept connections, allow it on private networks."
		Write-Host "If the box cannot connect, allow incoming TCP port $port in Windows Firewall."

		# ---- optionally run it over SSH (Windows 10/11 ship an OpenSSH client) -----
		$ssh = Get-Command ssh.exe -ErrorAction SilentlyContinue
		# native tools write to stderr; under 'Stop' Windows PowerShell 5.1
		# would turn that into a terminating error
		$ErrorActionPreference = 'Continue'
		if ($ssh) {
			Write-Host ''
			$user = Read-Host "Run it on the box over SSH now? Stock SSH user with a root shell (empty: skip)"
			if ($user) {
				$kex = (& $ssh.Source -Q kex 2>$null) -join "`n"
				if ($kex -notmatch '(?m)^diffie-hellman-group1-sha1$') {
					Write-Host "This OpenSSH cannot speak diffie-hellman-group1-sha1, which the stock"
					Write-Host "firmware's SSH server needs. Log in some other way and paste the line above."
				} else {
					Write-Host "Connecting to $user@$Box (old algorithms the stock firmware needs)..."
					& $ssh.Source -tt -o KexAlgorithms=+diffie-hellman-group1-sha1 -o HostKeyAlgorithms=+ssh-rsa `
						-o PubkeyAcceptedAlgorithms=+ssh-rsa "$user@$Box" $line
					if ($LASTEXITCODE -eq 0) {
						Write-Host 'The installer on the box finished.'
					} else {
						Write-Host "SSH did not work or the installer stopped (exit $LASTEXITCODE). Paste the line"
						Write-Host 'above into the stock shell instead; this PC keeps serving.'
					}
				}
			}
		}

		Write-Host ''
		[void](Read-Host 'Keep this window open until the box has downloaded everything, then press Enter to stop serving')
	} catch {
		if ($_.Exception.Message -ne 'g2425g-stop') { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red }
	} finally {
		if ($listener) { try { $listener.Stop() } catch { } }
		if ($ps) { try { $ps.Stop(); $ps.Dispose() } catch { } }
		Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction SilentlyContinue
	}
}

Install-G2425GFromPC
