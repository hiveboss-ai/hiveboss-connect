# HiveBoss Connect for Windows: the one-line installer.
#
#   irm https://api.hiveboss.ai/connector/install.ps1 | iex
#   & ([scriptblock]::Create((irm https://api.hiveboss.ai/connector/install.ps1))) --agent <name>
#
# Run it in PowerShell as yourself: no administrator window, no WSL. It:
#   1. installs what is missing, with winget: Git for Windows (its bash runs the installer below, and Claude
#      Code uses it) and Node.js LTS; and Claude Code, with Anthropic's own installer, when none of Claude
#      Code, Codex and OpenCode is installed (nor Muse Code, with --muse). Windows may ask you to allow an install.
#   2. downloads the installer a Mac runs (/connector/install.sh) from the same HiveBoss, checks it against
#      the SHA-256 the server sent with it, and runs it with Git's bash: each tool's HiveBoss files, the
#      hiveboss CLI, the listener and the knowledge tools, every file checked against its own SHA-256.
#      On a re-run (as on a Mac) it checks the saved sign-in still works, keeps the listener's settings, restarts a
#      running listener whose files changed, and moves the Claude Code plugin off the old private marketplace.
#   3. puts hiveboss and hiveboss-listen on your PATH (.cmd launchers in %USERPROFILE%\.hiveboss\bin).
#   4. runs hiveboss connect in this window (several-agents-per-computer): no questions, a short code to
#      enter at hiveboss.ai/code, where you name the agent and click Connect. It signs the agent's tool in and starts
#      the listener as a Scheduled Task of yours (it starts when you sign in to Windows, with no window).
#   On a computer already connected, running it again (or hiveboss update, which runs it with --update) is an
#      update: no questions, no browser, every sign-in and the Bee kept (connect-clean-disconnect D10).
#   After that the listener updates itself, as on a Mac (connect lifecycle Stage 2): between wakes it fetches the
#      build HiveBoss serves, checks every file's SHA-256, keeps the files it ran in previous\, and restarts through
#      its Scheduled Task, going back to previous\ when the new build fails. "autoUpdate": false in
#      %USERPROFILE%\.hiveboss\listener\config.json turns this off. The hiveboss CLI, the knowledge tools and the
#      Claude Code plugin still update when this installer runs again.
#
# Options are the Mac installer's (--agent <name>, --no-listener, --no-context-hook, --mcp-url <url>, ...).
# It never asks for a password or a key and writes no token. It defines one function until its last line,
# which runs it, so a download cut short runs nothing. It never closes your PowerShell window.

function Invoke-HiveBossConnect {
	param([string[]]$Options = @())

	# The only hard-coded MCP URL; the backend serving this script bakes its own here.
	$DefaultMcpUrl = 'https://api.hiveboss.ai/mcp'

	$ErrorActionPreference = 'Stop'
	$ProgressPreference = 'SilentlyContinue'
	[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

	function Say([string]$Text) { Write-Host $Text }

	# The Path of this window, with what an install just added to the machine's and the user's Path.
	function Update-SessionPath {
		$machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
		$user = [Environment]::GetEnvironmentVariable('Path', 'User')
		$env:Path = ((@($env:Path, $machine, $user) -join ';') -split ';' | Where-Object { $_ } | Select-Object -Unique) -join ';'
	}

	# Adds Dir to the user's Path (kept as an expandable string, so entries like %USERPROFILE% still work) and to this window's.
	function Add-UserPath([string]$Dir) {
		$key = Get-Item 'HKCU:\Environment'
		$raw = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
		$parts = @($raw -split ';' | Where-Object { $_ })
		if ($parts -notcontains $Dir) {
			Set-ItemProperty -Path 'HKCU:\Environment' -Name Path -Value ((@($parts) + $Dir) -join ';') -Type ExpandString
			# Tells Windows the environment changed, so a new window has the new Path.
			[Environment]::SetEnvironmentVariable('HIVEBOSS_CONNECT_PATH', '1', 'User')
			[Environment]::SetEnvironmentVariable('HIVEBOSS_CONNECT_PATH', $null, 'User')
		}
		if (($env:Path -split ';') -notcontains $Dir) { $env:Path = "$Dir;$env:Path" }
	}

	# Windows live test: puts Dir before the first ...\.local\bin entry of the user Path (when it comes after one), and
	# tells Windows the environment changed. Nothing else on the Path moves.
	function Move-BinBeforeLocal([string]$Dir) {
		$key = Get-Item 'HKCU:\Environment'
		$raw = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
		$parts = @($raw -split ';' | Where-Object { $_ })
		$isBin = { param($x) $x -ieq $Dir -or $x -ieq '%USERPROFILE%\.hiveboss\bin' }
		$li = -1; $bi = -1
		for ($i = 0; $i -lt $parts.Count; $i++) {
			if ($li -lt 0 -and $parts[$i] -match '\\\.local\\bin\\?$') { $li = $i }
			if ($bi -lt 0 -and (& $isBin $parts[$i])) { $bi = $i }
		}
		if ($li -lt 0 -or $bi -lt 0 -or $bi -lt $li) { return }
		$b = $parts[$bi]
		$rest = @(for ($i = 0; $i -lt $parts.Count; $i++) { if ($i -ne $bi) { $parts[$i] } })
		$next = @(); for ($i = 0; $i -lt $rest.Count; $i++) { if ($i -eq $li) { $next += $b }; $next += $rest[$i] }
		Set-ItemProperty -Path 'HKCU:\Environment' -Name Path -Value ($next -join ';') -Type ExpandString
		[Environment]::SetEnvironmentVariable('HIVEBOSS_CONNECT_PATH', '1', 'User')
		[Environment]::SetEnvironmentVariable('HIVEBOSS_CONNECT_PATH', $null, 'User')
	}

	function Install-WithWinget([string]$Id, [string]$Name, [string]$Url) {
		if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
			Say "$Name is needed and is not installed, and this Windows has no winget to install it."
			Say "Install it from $Url, then open a new PowerShell window and run this again."
			return $false
		}
		Say "Installing $Name with winget (Windows may ask you to allow it)..."
		& winget.exe install --id $Id --exact --source winget --accept-package-agreements --accept-source-agreements --silent | Out-Host
		Update-SessionPath
		return $true
	}

	function Find-GitBash {
		$candidates = @()
		$git = Get-Command git.exe -ErrorAction SilentlyContinue
		if ($git) { $candidates += Join-Path (Split-Path (Split-Path $git.Source -Parent) -Parent) 'bin\bash.exe' }
		$candidates += @("$env:ProgramFiles\Git\bin\bash.exe", "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe", "${env:ProgramFiles(x86)}\Git\bin\bash.exe")
		foreach ($c in $candidates) { if ($c -and (Test-Path -LiteralPath $c)) { return $c } }
		return $null
	}

	function Get-NodeVersion {
		$node = Get-Command node.exe -ErrorAction SilentlyContinue
		if (-not $node) { return $null }
		try { return [version](((& $node.Source --version) -replace '^v', '').Trim()) } catch { return $null }
	}

	if ($env:OS -ne 'Windows_NT') {
		Say 'This installer is for Windows. On a Mac or Linux run: curl -fsSL <your HiveBoss>/connect | sh'
		return
	}

	# One MCP URL: --mcp-url, else HIVEBOSS_MCP_URL, else the HiveBoss this script came from.
	$mcpUrl = if ($env:HIVEBOSS_MCP_URL) { $env:HIVEBOSS_MCP_URL } else { $DefaultMcpUrl }
	for ($i = 0; $i -lt $Options.Count; $i++) {
		if ($Options[$i] -eq '--mcp-url' -and $i + 1 -lt $Options.Count) { $mcpUrl = $Options[$i + 1] }
		elseif ($Options[$i] -like '--mcp-url=*') { $mcpUrl = $Options[$i].Substring(10) }
		elseif ($Options[$i] -eq '-h' -or $Options[$i] -eq '--help') {
			Say 'HiveBoss Connect for Windows: irm <your HiveBoss API>/connector/install.ps1 | iex'
			Say 'Options (as on a Mac): --claude, --codex, --opencode, --muse, --antigravity, --agent <name>, --no-listener, --no-context-hook, --no-login, --no-path, --disconnect, --update, -Uninstall, -Fresh, --replace, --mcp-url <url>, --verbose'
			return
		}
	}
	if ($mcpUrl -notmatch '^(https://[A-Za-z0-9][A-Za-z0-9._~:/%-]*|http://(localhost|127\.0\.0\.1)[:/][A-Za-z0-9._~:/%-]*)/[A-Za-z0-9._~:/%-]+$') {
		Say "Not a HiveBoss MCP URL: `"$mcpUrl`". It must be https://<host>/<path>."
		return
	}
	$origin = $mcpUrl -replace '^([a-z]+://[^/]+).*$', '$1'
	$cliFile = Join-Path $env:USERPROFILE '.hiveboss\cli\hiveboss.mjs'
	# --disconnect (as on a Mac): only the installed CLI's hiveboss disconnect, in this window. Nothing is installed.
	if ($Options -contains '--disconnect') {
		Update-SessionPath
		if (-not (Test-Path -LiteralPath $cliFile) -or -not (Get-Command node.exe -ErrorAction SilentlyContinue)) {
			Say 'HiveBoss Connect is not installed on this computer, so there is nothing to disconnect.'
			return
		}
		& node.exe $cliFile disconnect
		return
	}
	# connect-clean-disconnect D7, D8: -Uninstall (or --uninstall) removes HiveBoss Connect; -Fresh (or --fresh) removes
	# it (Bee folders kept, nothing asked) and installs it again. Both run the CLI inside the installer below, in this
	# window (Git's bash has no terminal Node can read), so an older CLI on this computer is never needed.
	$uninstallMode = ($Options -contains '-Uninstall') -or ($Options -contains '--uninstall')
	$freshMode = ($Options -contains '-Fresh') -or ($Options -contains '--fresh')
	# Final review (#2471): -Force (or --force) lets the uninstall go on when HiveBoss cannot confirm the disconnect.
	$forceMode = ($Options -contains '-Force') -or ($Options -contains '--force')
	$Options = @($Options | Where-Object { $_ -notin @('-Uninstall', '--uninstall', '-Fresh', '--fresh', '-Force', '--force') })
	if ($uninstallMode -and -not (Test-Path -LiteralPath $cliFile)) {
		Say 'HiveBoss Connect is not installed on this computer, so there is nothing to uninstall.'
		return
	}
	# --no-path (as on a Mac): hiveboss is put on this window's Path only, not on the user's.
	$addPath = -not ($Options -contains '--no-path')
	Say "HiveBoss Connect for Windows, connecting to $mcpUrl"
	Say ''

	# 1. What HiveBoss Connect needs.
	Update-SessionPath
	$bash = Find-GitBash
	# Final review (#2471): an uninstall never installs anything: with no Git or Node there is no install of ours to remove.
	if ($uninstallMode -and (-not $bash -or -not (Get-NodeVersion))) {
		Say 'Removing HiveBoss Connect needs Git for Windows and Node.js, which this computer no longer has, so nothing was removed. Install them and run this again, or delete %USERPROFILE%\.hiveboss yourself.'
		return
	}
	if (-not $bash) {
		if (-not (Install-WithWinget 'Git.Git' 'Git for Windows' 'https://git-scm.com/download/win')) { return }
		$bash = Find-GitBash
		if (-not $bash) { Say 'Git for Windows did not install. Install it from https://git-scm.com/download/win, then run this again.'; return }
	}
	$nodeVersion = Get-NodeVersion
	if (-not $nodeVersion) {
		if (-not (Install-WithWinget 'OpenJS.NodeJS.LTS' 'Node.js' 'https://nodejs.org')) { return }
		$nodeVersion = Get-NodeVersion
	}
	if (-not $nodeVersion -or $nodeVersion.Major -lt 20) {
		if ($nodeVersion) { Say "Node.js $nodeVersion is too old for HiveBoss Connect (it needs 20 or later). Update it from https://nodejs.org, then run this again." }
		else { Say 'Node.js did not install. Install it from https://nodejs.org, then open a new PowerShell window and run this again.' }
		return
	}
	# connect-muse review M2 & google-connect D7: Muse Code and Antigravity CLI count only when named (--muse / --antigravity).
	$agyExe = Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'
	$haveAgy = (Get-Command agy -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath $agyExe)
	$haveTool = (Get-Command claude -ErrorAction SilentlyContinue) -or (Get-Command codex -ErrorAction SilentlyContinue) -or (Get-Command opencode -ErrorAction SilentlyContinue) -or (($Options -contains '--muse') -and (Get-Command muse -ErrorAction SilentlyContinue)) -or (($Options -contains '--antigravity') -and $haveAgy)
	if (-not $haveTool -and -not $uninstallMode) {
		Say "Installing Claude Code (Anthropic's installer)..."
		# In its own PowerShell, so nothing it does can close this window.
		& powershell.exe -NoProfile -ExecutionPolicy Bypass -Command 'irm https://claude.ai/install.ps1 | iex' | Out-Host
		$claudeBin = Join-Path $env:USERPROFILE '.local\bin'
		if (Test-Path -LiteralPath (Join-Path $claudeBin 'claude.exe')) { Add-UserPath $claudeBin }
		Update-SessionPath
		if (-not (Get-Command claude -ErrorAction SilentlyContinue)) {
			Say 'Claude Code did not install. Install it (https://code.claude.com/docs/en/setup), then run this again.'
			return
		}
	}

	# 2. The Mac installer from this same HiveBoss, checked against the SHA-256 the server sent.
	$shUrl = "$origin/connector/install.sh"
	try { $resp = Invoke-WebRequest -Uri $shUrl -UseBasicParsing } catch { Say "Could not download $shUrl ($($_.Exception.Message)). Check your connection and run this again."; return }
	$bytes = $resp.RawContentStream.ToArray()
	$sha256 = [Security.Cryptography.SHA256]::Create()
	$got = ([BitConverter]::ToString($sha256.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
	$want = ("$($resp.Headers['X-HiveBoss-Script-SHA256'])").Trim().ToLowerInvariant()
	if (-not $want -or $got -ne $want) {
		Say "ERROR: the installer from $shUrl does not match its checksum (a damaged download?). Nothing was run; run this again."
		return
	}
	$script = Join-Path ([IO.Path]::GetTempPath()) ('hiveboss-install-' + [guid]::NewGuid().ToString('N') + '.sh')
	[IO.File]::WriteAllBytes($script, $bytes)

	$cliDir = Join-Path $env:USERPROFILE '.hiveboss\cli'
	$argsFile = Join-Path $cliDir 'setup-args'
	Remove-Item -LiteralPath $argsFile -Force -ErrorAction SilentlyContinue
	$gitRoot = Split-Path (Split-Path $bash -Parent) -Parent

	if ($uninstallMode -or $freshMode) {
		$tmpCli = Join-Path ([IO.Path]::GetTempPath()) ('hiveboss-cli-' + [guid]::NewGuid().ToString('N') + '.mjs')
		$savedHome = $env:HOME
		$savedPath = $env:Path
		try {
			$env:HOME = $env:USERPROFILE
			$env:Path = "$gitRoot\usr\bin;$gitRoot\mingw64\bin;$env:Path"
			& $bash --noprofile --norc ($script -replace '\\', '/') --cli-out ($tmpCli -replace '\\', '/')
		} finally {
			$env:HOME = $savedHome
			$env:Path = $savedPath
		}
		if (-not (Test-Path -LiteralPath $tmpCli)) { Say 'Could not prepare the uninstall. Nothing was removed; run this again.'; Remove-Item -LiteralPath $script -Force -ErrorAction SilentlyContinue; return }
		if (Test-Path -LiteralPath $cliFile) {
			$unArgs = @('uninstall')
			if ($freshMode) { $unArgs += '--fresh' }
			if ($forceMode) { $unArgs += '--force' }
			& node.exe $tmpCli @unArgs
			$unCode = $LASTEXITCODE
		} else { $unCode = 0 }
		Remove-Item -LiteralPath $tmpCli -Force -ErrorAction SilentlyContinue
		if ($uninstallMode -or $unCode -ne 0) { Remove-Item -LiteralPath $script -Force -ErrorAction SilentlyContinue; return }
		Say ''
	}
	# Final review (#2471): one Hive per computer, asked here, in this window: Git's bash below has no terminal to ask in.
	# Connected to another HiveBoss: replace (the installer then gets --replace --yes) or cancel (nothing changes).
	$credFile = Join-Path $cliDir 'credential.json'
	# Follow-up review (#2494): --yes counts only together with --replace.
	if ((Test-Path -LiteralPath $credFile) -and -not (($Options -contains '--yes') -and ($Options -contains '--replace'))) {
		$connected = $null
		try { $connected = [string](Get-Content -Raw -LiteralPath $credFile | ConvertFrom-Json).mcpUrl } catch { $connected = $null }
		$norm = { param($u) try { $x = [Uri]$u; ($x.Scheme + '://' + $x.Host + $(if ($x.IsDefaultPort) { '' } else { ':' + $x.Port }) + $x.AbsolutePath.TrimEnd('/')).ToLowerInvariant() } catch { [string]$u } }
		if ($connected -and ((& $norm $connected) -ne (& $norm $mcpUrl))) {
			# Windows live test (2026-11-04): the question and the replace are the CLI's own (from this installer, in this
			# window): it names the old HiveBoss's live Bee(s) and its Hive, and sets every entry of it aside.
			$repCli = Join-Path ([IO.Path]::GetTempPath()) ('hiveboss-cli-' + [guid]::NewGuid().ToString('N') + '.mjs')
			$savedHome = $env:HOME
			$savedPath = $env:Path
			try {
				$env:HOME = $env:USERPROFILE
				$env:Path = "$gitRoot\usr\bin;$gitRoot\mingw64\bin;$env:Path"
				& $bash --noprofile --norc ($script -replace '\\', '/') --cli-out ($repCli -replace '\\', '/')
			} finally {
				$env:HOME = $savedHome
				$env:Path = $savedPath
			}
			$repArgs = @('replace', '--mcp-url', $mcpUrl)
			if ($Options -contains '--replace') { $repArgs += '--replace' }
			if (Test-Path -LiteralPath $repCli) { & node.exe $repCli @repArgs; $repCode = $LASTEXITCODE } else { $repCode = 1 }
			Remove-Item -LiteralPath $repCli -Force -ErrorAction SilentlyContinue
			if ($repCode -ne 0) { Remove-Item -LiteralPath $script -Force -ErrorAction SilentlyContinue; return }
		}
	}
	$savedHome = $env:HOME
	$savedPath = $env:Path
	try {
		$env:HOME = $env:USERPROFILE
		$env:Path = "$gitRoot\usr\bin;$gitRoot\mingw64\bin;$env:Path"
		& $bash --noprofile --norc ($script -replace '\\', '/') --setup-later @Options
		$code = $LASTEXITCODE
		# connect-clean-disconnect review fix (#2444): hiveboss update reads this as its exit code.
		$global:HiveBossConnectExit = $code
	} finally {
		$env:HOME = $savedHome
		$env:Path = $savedPath
		Remove-Item -LiteralPath $script -Force -ErrorAction SilentlyContinue
	}

	# 3. hiveboss and hiveboss-listen in any new PowerShell or Command Prompt window.
	$bin = Join-Path $env:USERPROFILE '.hiveboss\bin'
	New-Item -ItemType Directory -Force -Path $bin | Out-Null
	if (Test-Path -LiteralPath (Join-Path $cliDir 'hiveboss.mjs')) {
		Set-Content -LiteralPath (Join-Path $bin 'hiveboss.cmd') -Encoding Ascii -Value '@node "%USERPROFILE%\.hiveboss\cli\hiveboss.mjs" %* & exit /b'
	}
	if (Test-Path -LiteralPath (Join-Path $env:USERPROFILE '.hiveboss\listener\hiveboss-listen.mjs')) {
		Set-Content -LiteralPath (Join-Path $bin 'hiveboss-listen.cmd') -Encoding Ascii -Value '@node "%USERPROFILE%\.hiveboss\listener\hiveboss-listen.mjs" %* & exit /b'
	}
	# Windows live test (2026-11-04): .hiveboss\bin (hiveboss.cmd) goes before .local\bin, where the Git-bash launcher
	# without an extension made PowerShell ask "Select an app to open 'hiveboss'". Git's bash still finds that launcher
	# (it looks for the exact name, which .hiveboss\bin does not have). An install from before is moved the same way.
	if ($addPath) { Add-UserPath $bin; Move-BinBeforeLocal $bin }
	if ((($env:Path -split ';') | Select-Object -First 1) -ne $bin) { $env:Path = (@($bin) + @($env:Path -split ';' | Where-Object { $_ -and $_ -ne $bin })) -join ';' }

	if ($code -ne 0) { Say ''; Say 'HiveBoss Connect was not fully set up: see the messages above, then run this again.'; return }
	# --no-login, or no setup to run: the installer above said what to do next.
	if (-not (Test-Path -LiteralPath $argsFile)) { return }
	$flags = @(Get-Content -LiteralPath $argsFile | ForEach-Object { $_.Trim() } | Where-Object { $_ })
	Remove-Item -LiteralPath $argsFile -Force -ErrorAction SilentlyContinue
	# The first line is the command (connect, or setup for --agent <slug>); an older install.sh wrote options only.
	$command = 'connect'
	if ($flags.Count -gt 0 -and -not $flags[0].StartsWith('--')) { $command = $flags[0]; $flags = @($flags | Select-Object -Skip 1) }

	# 4. hiveboss connect, in this window: no questions, one approval in the browser.
	& node.exe (Join-Path $cliDir 'hiveboss.mjs') $command @flags
	$global:HiveBossConnectExit = $LASTEXITCODE
	if ($LASTEXITCODE -ne 0) {
		Say ''
		Say 'HiveBoss Connect is installed, but your Bee is not connected yet. Run it again any time: hiveboss connect'
		return
	}
	# With --start, hiveboss connect --wait finishes; the code line stays the last one.
	if ($flags -contains '--start') { return }
	Say ''
	Say "HiveBoss Connect is set up. Other MCP clients can connect too: server $mcpUrl, sign in with HiveBoss (OAuth)."
	# several-agents-per-computer (review section 11): no 230 MB vector download here any more; the knowledge tools
	# install vector search the first time a search needs it.
}

Invoke-HiveBossConnect -Options @($args)
