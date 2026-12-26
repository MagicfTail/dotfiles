# Shared by Windows and Linux. On Windows, $PROFILE is a stub that loads this file.

if ($IsWindows) {
    # Fix missing User PATH in embedded terminals (OpenCode Desktop, etc.)
    foreach ($p in ([Environment]::GetEnvironmentVariable('Path', 'User') -split ';')) {
        if ($p -and ($env:PATH -split ';' -notcontains $p)) { $env:PATH += ";$p" }
    }
    $miseShims = "$env:LOCALAPPDATA\mise\shims"
    $initCache = "$env:LOCALAPPDATA\pwsh-init-cache"
} else {
    $miseShims = "$HOME/.local/share/mise/shims"
    $initCache = "$HOME/.cache/pwsh-init-cache"
    $env:ATUIN_DAEMON__AUTOSTART = 'true'
}

# Ensure tools are always reachable, even before 'mise activate' runs
foreach ($p in $miseShims, (Join-Path $HOME '.local/bin')) {
    if ((Test-Path $p) -and ($env:PATH -split [IO.Path]::PathSeparator -notcontains $p)) {
        $env:PATH = $p + [IO.Path]::PathSeparator + $env:PATH
    }
}

function Test-Tool([string]$Name) { [bool](Get-Command $Name -CommandType Application -ErrorAction Ignore) }

# Init-script cache. Regenerated when a tool's path, timestamp or init command changes.
New-Item -ItemType Directory -Force $initCache | Out-Null
function Get-CachedInit([string]$Name, [scriptblock]$Generate) {
    $exe = Get-Item (Get-Command $Name -CommandType Application | Select-Object -First 1).Source
    $file = Join-Path $initCache "$Name.ps1"
    $key = "# v2|$($exe.FullName)|$($exe.LastWriteTimeUtc.Ticks)|$Generate"
    if (-not (Test-Path $file) -or (Get-Content $file -TotalCount 1) -ne $key) {
        # Hide any active mise session: 'mise activate' would add a line that resets PATH to its
        # current value, and caching that would freeze PATH in every new shell
        $miseSession = @(Get-ChildItem env:__MISE_*, env:MISE_SHELL -ErrorAction Ignore)
        $miseSession | ForEach-Object { Remove-Item "env:$($_.Name)" }
        $init = & $Generate | Out-String
        $miseSession | ForEach-Object { Set-Item "env:$($_.Name)" $_.Value }
        # Without the key, a failed init is retried next time instead of being cached
        if ($LASTEXITCODE -ne 0) { $key = '# failed' }
        $key, $init | Set-Content $file -Encoding utf8
    }
    $file
}

# Mise goes first: it puts the tools below on PATH
if (Test-Tool mise) { . (Get-CachedInit mise { mise activate pwsh }) }

# Aliases for modern coreutils
if (Test-Tool eza) { Set-Alias ls eza }
if (Test-Tool bat) { Set-Alias cat bat }

# Starship
if (Test-Tool starship) { . (Get-CachedInit starship { starship init powershell --print-full-init }) }

# PSFzf (lazy-loaded on first Ctrl+T / Alt+C)
function Import-PsFzfLazy {
    if (-not (Get-Module PSFzf)) {
        Import-Module PSFzf -Global
        # PSFzf replaces these placeholder key handlers with its own
        Set-PsFzfOption -PSReadlineChordProvider 'Ctrl+t' -PSReadlineChordSetLocation 'Alt+c'
    }
}
Set-PSReadLineKeyHandler -Chord 'Ctrl+t' -ScriptBlock {
    Import-PsFzfLazy
    Invoke-FzfPsReadlineHandlerProvider
}
Set-PSReadLineKeyHandler -Chord 'Alt+c' -ScriptBlock {
    Import-PsFzfLazy
    Invoke-FzfPsReadlineHandlerSetLocation
}

# Atuin (History)
if (Test-Tool atuin) {
    if ($IsWindows) {
        # Start the daemon detached (autostart = false in config)
        $atuinListening = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() |
            Where-Object Port -eq 8889
        if (-not $atuinListening) { Start-Process atuin -ArgumentList 'daemon' -WindowStyle Hidden }
    }
    . (Get-CachedInit atuin { atuin init powershell --disable-up-arrow })
}

# Carapace (Command Autocomplete dropdowns)
if (Test-Tool carapace) {
    Set-PSReadLineOption -Colors @{ "Selection" = "`e[7m" }
    Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete
    $env:CARAPACE_BRIDGES = 'zsh,fish,bash,inshellisense'
    . (Get-CachedInit carapace { carapace _carapace powershell })
}

# Zoxide (cd replacement)
if (Test-Tool zoxide) { . (Get-CachedInit zoxide { zoxide init --cmd cd powershell }) }

# Anything the daily dotfiles sync needs help with
$syncDir = Join-Path $HOME '.local/state/dotfiles-sync'
if (Test-Path "$syncDir/notice.txt") { Write-Host (Get-Content "$syncDir/notice.txt" -Raw) -ForegroundColor Yellow }
if (Test-Path "$syncDir/updates.txt") {
    # They may have been applied since the sync ran
    if ((chezmoi status) -match '^ ') { Write-Host (Get-Content "$syncDir/updates.txt" -Raw) -ForegroundColor Yellow }
    else { Remove-Item "$syncDir/updates.txt" }
}
