#Requires -Version 7
# Syncs this machine with its own branch (home or work) and keeps a pull request from that
# branch into main open. Runs daily; run it by hand any time. Changes on main are only brought
# in with -FromMain. It never applies changes to $HOME: problems and waiting updates go in a
# notice that the shells print at startup.
param([switch]$FromMain)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$env:GIT_TERMINAL_PROMPT = '0'
$env:GCM_INTERACTIVE = 'never'

$stateDir = Join-Path $HOME '.local/state/dotfiles-sync'
$noticeFile = Join-Path $stateDir 'notice.txt'
$updatesFile = Join-Path $stateDir 'updates.txt' # separate, so the shells can drop it after 'chezmoi apply'
$logFile = Join-Path $stateDir 'sync.log'
New-Item -ItemType Directory -Force $stateDir | Out-Null
$notices = [Collections.Generic.List[string]]::new()

# On work machines, apps can write internal addresses to these files. The secret scan doesn't
# catch those and the repo is public, so changes need a manual 'chezmoi re-add'.
$reviewAtWork = '*/.config/opencode/opencode.json'

# Scheduled jobs don't load a profile, so find the mise tools here
$shims = if ($IsWindows) { "$env:LOCALAPPDATA\mise\shims" } else { "$HOME/.local/share/mise/shims" }
$env:PATH = @($shims, (Join-Path $HOME '.local/bin'), $env:PATH) -join [IO.Path]::PathSeparator

function Write-Log([string]$Message) {
    Write-Host $Message
    Add-Content $logFile "$(Get-Date -Format s) $Message"
}

# Runs a program and returns its output; throws if it fails
function Invoke-Tool {
    $exe = $args[0]
    $rest = @($args | Select-Object -Skip 1)
    $errFile = New-TemporaryFile
    try {
        $out = & $exe @rest 2>$errFile
        if ($LASTEXITCODE -ne 0) {
            throw "'$exe $($rest -join ' ')' failed: $((@($out) + @(Get-Content $errFile)) -join "`n")"
        }
        $out
    } finally { Remove-Item $errFile }
}

function Test-Ref([string]$Ref) {
    git rev-parse --verify --quiet $Ref | Out-Null
    $LASTEXITCODE -eq 0
}

function Get-Sha256([byte[]]$Bytes) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)) }

# True if the source file still holds what chezmoi last wrote to $HOME (ignoring line endings).
# If not, the source has newer changes, and re-adding the $HOME copy would undo them.
function Test-SourceUnchanged([string]$Source, [string]$LastWritten) {
    $latin1 = [Text.Encoding]::Latin1
    $lf = $latin1.GetString([IO.File]::ReadAllBytes($Source)).Replace("`r`n", "`n")
    $LastWritten -in (Get-Sha256 $latin1.GetBytes($lf)), (Get-Sha256 $latin1.GetBytes($lf.Replace("`n", "`r`n")))
}

function Switch-ToMachineBranch([string]$Machine) {
    if (Test-Path (Invoke-Tool git rev-parse --git-path MERGE_HEAD)) { throw 'A merge is in progress in the dotfiles repo.' }

    $branch = Invoke-Tool git branch --show-current
    if ($branch -eq $Machine) { return }
    if ($branch -ne 'main') { throw "The dotfiles repo is on '$branch'. Switch to '$Machine' to resume syncing." }

    if (Test-Ref "refs/heads/$Machine") { Invoke-Tool git switch --quiet $Machine }
    elseif (Test-Ref "refs/remotes/origin/$Machine") { Invoke-Tool git switch --quiet --track "origin/$Machine" }
    else { Invoke-Tool git switch --quiet --create $Machine }
    Write-Log "Switched from main to $Machine"
}

# Copies files edited in $HOME back into the repo
function Import-LocalEdits([string]$Machine) {
    $lastWritten = (Invoke-Tool chezmoi state dump --format=json | ConvertFrom-Json -AsHashtable).entryState
    foreach ($line in Invoke-Tool chezmoi status --exclude=scripts --path-style=absolute) {
        # Column 1: changed in $HOME since chezmoi last wrote it. Column 2: what apply would do.
        if ($line[0] -eq ' ') { continue }
        $path = $line.Substring(3)
        $source = Invoke-Tool chezmoi source-path $path
        $entry = $lastWritten[$path]

        if ($line[0] -ne 'M' -or $source -like '*.tmpl' -or -not (Test-Path $source -PathType Leaf) -or
            -not $entry.contentsSHA256 -or -not (Test-SourceUnchanged $source $entry.contentsSHA256)) {
            $notices.Add("$path can't be synced automatically. Compare with 'chezmoi diff', then edit the source or run 'chezmoi merge'.")
            continue
        }
        if ($Machine -eq 'work' -and $path -like $reviewAtWork) {
            $notices.Add("$path has changed and wasn't shared, because the repo is public. If it has nothing work-related, run: chezmoi re-add '$path'. To undo the change, run: chezmoi apply '$path'.")
            continue
        }
        Invoke-Tool chezmoi re-add $path
        Write-Log "Picked up $path"
    }
}

# One commit per file, so single changes can be cherry-picked to main
function Save-Changes([string]$Machine) {
    Invoke-Tool git add --all
    $files = @((Invoke-Tool git diff --cached --name-only --no-renames -z) -split "`0" | Where-Object { $_ })
    if (-not $files) { return }

    try { Invoke-Tool gitleaks git --staged --redact --no-banner --verbose . | Out-Null }
    catch {
        Invoke-Tool git reset --quiet
        throw "Nothing was committed: the secret scan failed. $_"
    }
    foreach ($file in $files) {
        Invoke-Tool git commit --quiet -m "${Machine}: update $file" -- $file
        Write-Log "Committed $file"
    }
}

function Merge-Remote([string[]]$Refs) {
    foreach ($ref in $Refs) {
        if (-not (Test-Ref "refs/remotes/$ref")) { continue }
        try { Invoke-Tool git merge --quiet --no-edit $ref | Out-Null }
        catch {
            git merge --abort 2>$null
            throw "$ref conflicts with your local changes. Run 'chezmoi cd', then 'git merge $ref', and resolve it."
        }
    }
}

function Publish-Branch([string]$Machine) {
    $remote = "refs/remotes/origin/$Machine"
    $changed = [bool](Invoke-Tool git diff --name-only origin/main...HEAD)
    $head = Invoke-Tool git rev-parse HEAD

    if (-not (Test-Ref $remote) -or (Invoke-Tool git rev-parse $remote) -ne $head) {
        # Also covers commits made by hand
        Invoke-Tool gitleaks git --redact --no-banner --verbose '--log-opts=HEAD --not --remotes=origin' . | Out-Null
        Invoke-Tool git push --quiet --set-upstream origin $Machine
        Write-Log "Pushed $Machine"
    }
    if (-not $changed) { return }

    # Leave it alone if a PR is open, or if this exact commit was already turned down
    $prs = Invoke-Tool gh pr list --head $Machine --base main --state all --json 'state,headRefOid' | ConvertFrom-Json
    if ($prs | Where-Object { $_.state -eq 'OPEN' -or $_.headRefOid -eq $head }) { return }
    $url = Invoke-Tool gh pr create --base main --head $Machine --title "Dotfiles changes from $Machine" --body 'Opened by dotfiles-sync. Use a merge commit to take everything. To take only some changes, cherry-pick their commits to main instead.'
    Write-Log "Opened $url"
}

try {
    $data = Invoke-Tool chezmoi data --format=json | ConvertFrom-Json -AsHashtable
    $machine = $data.machine
    if ($machine -notin 'home', 'work') { throw "No machine type is set. Run 'chezmoi init'." }
    Set-Location $data.chezmoi.workingTree

    Invoke-Tool git fetch --quiet --prune origin
    Switch-ToMachineBranch $machine
    Import-LocalEdits $machine
    Save-Changes $machine
    Merge-Remote "origin/$machine"
    if ($FromMain) { Merge-Remote 'origin/main' }
    Publish-Branch $machine

    # The tools script is due after every local `mise use -g`, when there is nothing left to install.
    # Updates from elsewhere also show up as a change to the mise config itself.
    if (Invoke-Tool chezmoi status | Where-Object { $_[0] -eq ' ' -and $_ -notlike '*20-tools*' }) {
        $updates = "[dotfiles-sync] Updates are waiting. Review with 'chezmoi diff', then run 'chezmoi apply'."
        Set-Content $updatesFile $updates
        Write-Log $updates
    } else {
        Remove-Item $updatesFile -ErrorAction Ignore
    }
} catch {
    $notices.Add("$_")
}

if ($notices) {
    $notices | ForEach-Object { Write-Log "NOTICE: $_" }
    Set-Content $noticeFile (@('[dotfiles-sync]') + $notices)
    exit 1
}
Remove-Item $noticeFile -ErrorAction Ignore
Write-Log 'Sync finished'
