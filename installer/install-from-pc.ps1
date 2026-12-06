# install-from-pc.ps1 - install OpenWrt on a Nokia G-2425G whose stock
# firmware has no internet, with the help of a Windows PC on its LAN.
#
# In PowerShell (no admin needed), on a PC cabled to a LAN port of the box:
#
#   irm https://github.com/dtechterminal/g2425g-openwrt/releases/latest/download/install-from-pc.ps1 | iex
#
# That link is always the latest release, and each release's copy is pinned
# to that release's files, so it always installs the latest firmware.
#
# One run does everything: it downloads the release files with normal TLS
# checks, verifies them against the SHA-256 values pinned below, shares them
# with the box over plain HTTP on the LAN, asks once, logs in to the stock
# firmware over SSH (you type its password) and runs the installer, waits
# for the box to restart into OpenWrt and opens its web page. The command it
# runs checks install.sh against its pinned SHA-256, and install.sh checks
# every other file the same way, so plain HTTP on the LAN is fine. If SSH
# cannot be used it puts that command on the clipboard to paste instead.
#
# Optional, set before running:
#   $env:G2425G_SSH    = 'ONTUSER'   stock SSH login (default: asks, ONTUSER)
#   $env:G2425G_BUNDLE = 'C:\path'   use release files already in that folder
#   $env:G2425G_IP     = '192.168.1.10'  this PC's address on the box's LAN
#   $env:G2425G_PORT   = '8000'      port to share on (default: any free one)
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
	function Step($text) { Write-Host ''; Write-Host $text -ForegroundColor Green }

	if (($RELEASE + $FACTORY + ($Pins.Values -join '')) -match '@') {
		Write-Host 'ERROR: this is the unreleased template. Use install-from-pc.ps1 from a release (see README).' -ForegroundColor Red
		return
	}
	Write-Host "OpenWrt $RELEASE for the Nokia G-2425G: install helper for a box without internet"

	$Dir = Join-Path ([IO.Path]::GetTempPath()) ("g2425g-$RELEASE-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
	New-Item -ItemType Directory -Path $Dir | Out-Null
	$listener = $null
	$ps = $null
	try {
		# ---- step 1: release files -----------------------------------------------
		Step 'Step 1 of 2: downloading and checking the release (about 12 MB)'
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
			Write-Host "  ok  $f"
		}

		# ---- this PC's address on the box's LAN ------------------------------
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

		# ---- share the files ----------------------------------------------------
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

		# One command for the box: curl, else wget. Single quotes only, so it
		# survives Windows PowerShell's argument passing to ssh.exe unchanged.
		# -y: the one question is asked here, not on the box.
		$pin = $Pins['install.sh']
		$line = "cd /tmp && (curl -fsSo i.sh $url/install.sh || wget -qO i.sh $url/install.sh) && echo '$pin  i.sh' > i.sum && sha256sum -c i.sum && sh i.sh -y --base-url $url"
		Write-Host "  ok  shared from this PC at $url"
		Write-Host '  If Windows Firewall asks about PowerShell, click Allow.' -ForegroundColor Yellow

		function BoxUp($p) {	# TCP port $p on the box answers within a second
			$t = New-Object Net.Sockets.TcpClient
			try { return $t.ConnectAsync($Box, $p).Wait(1000) -and $t.Connected } catch { return $false } finally { $t.Close() }
		}

		# ---- step 2: install ---------------------------------------------------
		Step 'Step 2 of 2: install OpenWrt on the box'
		if (-not (BoxUp 22)) {
			Write-Host "  The box does not answer SSH at $Box yet. Check the cable (PC to a LAN port of the box)." -ForegroundColor Yellow
		}
		Write-Host "  This writes OpenWrt to the box's second slot (slot B) and restarts it."
		Write-Host '  Stock stays in slot A, and the box goes back to it by itself if you'
		Write-Host '  do not keep OpenWrt within 15 minutes.'
		do { $a = (Read-Host '  Install now? (y/n)').Trim().ToLower() } until ($a -in 'y', 'yes', 'n', 'no')
		if ($a -in 'n', 'no') { Write-Host '  Nothing was changed on the box.'; return }

		$installed = $false
		$ssh = Get-Command ssh.exe -ErrorAction SilentlyContinue
		$ErrorActionPreference = 'Continue'	# native stderr must not stop us
		if ($ssh -and ((& $ssh.Source -Q kex 2>$null) -join "`n") -match '(?m)^diffie-hellman-group1-sha1$') {
			$user = $env:G2425G_SSH
			if (-not $user) { $user = (Read-Host '  Stock login name (press Enter for ONTUSER)').Trim() }
			if (-not $user) { $user = 'ONTUSER' }
			Write-Host "  Logging in to $user@$Box. Type that login's password when asked."
			Write-Host ''
			# the stock SSH server only speaks old algorithms; a throw-away
			# known_hosts, so the OpenWrt host key later is no conflict
			& $ssh.Source -tt -o KexAlgorithms=+diffie-hellman-group1-sha1 -o HostKeyAlgorithms=+ssh-rsa `
				-o StrictHostKeyChecking=no -o UserKnownHostsFile="$Dir\known_hosts" -o ConnectTimeout=10 `
				"$user@$Box" $line
			# it worked if the box now restarts
			Write-Host ''
			Write-Host '  Waiting for the box to restart...'
			for ($i = 0; $i -lt 30 -and -not $installed; $i++) {
				if (-not (BoxUp 22)) { $installed = $true } else { Start-Sleep -Seconds 1 }
			}
			if (-not $installed) { Write-Host '  The box did not restart, so the install did not run (see the messages above).' -ForegroundColor Yellow }
		} else {
			Write-Host "  This PC's SSH client cannot log in to the stock firmware." -ForegroundColor Yellow
		}

		if (-not $installed) {
			# Paste by hand instead. No trailing line break on the clipboard.
			$copied = $false
			try { Set-Clipboard -Value $line; $copied = $true } catch { }
			Write-Host ''
			Write-Host '  Do it by hand instead:'
			Write-Host '  1. Open the box''s root shell (telnet or SSH).'
			if ($copied) { Write-Host '  2. Paste the command into it (it is on your clipboard) and press Enter.' }
			else { Write-Host '  2. Copy the command below into it and press Enter.' }
			Write-Host ''
			Write-Host $line -ForegroundColor Cyan
			Write-Host ''
			Write-Host '  Waiting for the box to restart (Ctrl+C to give up)...'
			while (BoxUp 22) { Start-Sleep -Seconds 2 }
			$installed = $true
		}

		# ---- back up as OpenWrt ----------------------------------------------------
		Write-Host '  Restarting into OpenWrt (about 2 minutes)...'
		$up = $false
		for ($i = 0; $i -lt 150 -and -not $up; $i++) {
			if (BoxUp 443) { $up = $true } else { Start-Sleep -Seconds 1 }
		}
		Write-Host ''
		Write-Host 'Almost done: keep OpenWrt within 15 minutes' -ForegroundColor Green
		Write-Host "  1. Open https://$Box/ (your browser warns about the certificate: continue)."
		Write-Host '  2. Log in as root with an empty password and set a password.'
		Write-Host '  3. Click Keep OpenWrt. Otherwise the box goes back to stock by itself.'
		if ($up) { try { Start-Process "https://$Box/" } catch { } }
		else { Write-Host '  (The box is not answering yet. Give it another minute, then open the address.)' -ForegroundColor Yellow }
		Write-Host ''
		[void](Read-Host 'Press Enter to close')
	} catch {
		if ($_.Exception.Message -ne 'g2425g-stop') { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red }
	} finally {
		if ($listener) { try { $listener.Stop() } catch { } }
		if ($ps) { try { $ps.Stop(); $ps.Dispose() } catch { } }
		Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction SilentlyContinue
	}
}

Install-G2425GFromPC
