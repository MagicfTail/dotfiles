fish_add_path -g ~/.local/bin

if not status is-interactive
    # Scripts only need the tools on PATH
    fish_add_path -g ~/.local/share/mise/shims
    exit
end

set -g fish_greeting

# Mise goes first: it puts the tools below on PATH
type -q mise; and mise activate fish | source

type -q eza; and alias ls=eza
type -q bat; and alias cat=bat

type -q starship; and starship init fish | source
type -q fzf; and fzf --fish | source

# Windows starts the Atuin daemon from the PowerShell profile; here Atuin does it itself
set -gx ATUIN_DAEMON__AUTOSTART true
type -q atuin; and atuin init fish --disable-up-arrow | source

set -gx CARAPACE_BRIDGES 'zsh,fish,bash,inshellisense'
type -q carapace; and carapace _carapace fish | source

type -q zoxide; and zoxide init --cmd cd fish | source

# Anything the daily dotfiles sync needs help with
set -l sync_dir ~/.local/state/dotfiles-sync
test -s $sync_dir/notice.txt; and command cat $sync_dir/notice.txt
if test -s $sync_dir/updates.txt
    # They may have been applied since the sync ran
    if chezmoi status | string match -qr '^ '
        command cat $sync_dir/updates.txt
    else
        rm $sync_dir/updates.txt
    end
end
