#!/usr/bin/env zsh

# Mute startup sound
sudo nvram StartupMute=%01

# Finder settings
defaults write NSGlobalDomain AppleShowAllExtensions -bool true
defaults write com.apple.Finder AppleShowAllFiles -bool true
defaults write com.apple.finder ShowPathbar -bool true
defaults write com.apple.LaunchServices LSQuarantine -bool false

# Screenshots
mkdir -p ~/screenshots
defaults write com.apple.screencapture location ~/screenshots/
defaults write com.apple.screencapture type png

cd ~ && ln -sfn dotfiles/.zshrc .zshrc
cd ~ && ln -sfn dotfiles/.wezterm.lua .wezterm.lua
cd ~ && ln -sfn dotfiles/.gitconfig .gitconfig

# SSH: include dotfiles/ssh/config at the top of ~/.ssh/config (it must come before any Host block to apply to all hosts)
mkdir -p ~/.ssh && chmod 700 ~/.ssh
touch ~/.ssh/config
if ! grep -qxF 'Include ~/dotfiles/ssh/config' ~/.ssh/config; then
  { echo 'Include ~/dotfiles/ssh/config'; echo; cat ~/.ssh/config; } > ~/.ssh/config.new && mv ~/.ssh/config.new ~/.ssh/config
fi
chmod 600 ~/.ssh/config
