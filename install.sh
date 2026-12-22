#!/usr/bin/env bash
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AGENT_CONFIG_REPO="${AGENT_CONFIG_REPO:-sbauer/agent-config}"
AGENT_CONFIG_DIR="${AGENT_CONFIG_DIR:-$HOME/.agent-config}"

link_file() {
  local source_file="$1"
  local target_file="$2"

  mkdir -p "$(dirname "$target_file")"
  if [ -e "$target_file" ] && [ ! -L "$target_file" ]; then
    local backup="${target_file}.bak.$(date +%Y%m%d%H%M%S)"
    echo "Backing up existing file: $target_file -> $backup"
    mv "$target_file" "$backup"
  fi
  ln -sfn "$source_file" "$target_file"
  echo "Linked $target_file -> $source_file"
}

clone_agent_config() {
  local repo="$1"
  local dest="$2"
  local ssh_cmd="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10}"

  mkdir -p "$(dirname "$dest")"

  if command -v gh >/dev/null 2>&1 && GH_PROMPT_DISABLED=1 gh auth status >/dev/null 2>&1; then
    echo "Attempting to clone $repo via gh..."
    if GH_PROMPT_DISABLED=1 GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="$ssh_cmd" gh repo clone "$repo" "$dest" >/dev/null 2>&1; then
      return 0
    fi
    rm -rf "$dest"
  fi

  if command -v git >/dev/null 2>&1; then
    echo "Attempting to clone $repo via SSH..."
    if GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="$ssh_cmd" git clone "git@github.com:${repo}.git" "$dest" >/dev/null 2>&1; then
      return 0
    fi
    rm -rf "$dest"

    echo "Attempting to clone $repo via HTTPS..."
    if GIT_TERMINAL_PROMPT=0 git clone "https://github.com/${repo}.git" "$dest" >/dev/null 2>&1; then
      return 0
    fi
    rm -rf "$dest"
  fi

  return 1
}

install_agent_config() {
  if [ -d "$AGENT_CONFIG_DIR/.git" ]; then
    echo "Updating existing $AGENT_CONFIG_DIR..."
    local ssh_cmd="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10}"
    if ! GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="$ssh_cmd" git -C "$AGENT_CONFIG_DIR" pull --ff-only >/dev/null 2>&1; then
      echo "Warning: Could not update $AGENT_CONFIG_DIR; continuing with existing checkout." >&2
    fi
  elif [ -e "$AGENT_CONFIG_DIR" ] || [ -L "$AGENT_CONFIG_DIR" ]; then
    echo "Warning: $AGENT_CONFIG_DIR exists and is not a git repository. Skipping agent-config setup." >&2
    return 0
  else
    if ! clone_agent_config "$AGENT_CONFIG_REPO" "$AGENT_CONFIG_DIR"; then
      echo "Warning: Could not clone private repo $AGENT_CONFIG_REPO (not authenticated or no access). Skipping agent-config setup." >&2
      return 0
    fi
    echo "Cloned $AGENT_CONFIG_REPO into $AGENT_CONFIG_DIR"
  fi

  local agent_installer="$AGENT_CONFIG_DIR/install.sh"
  if [ -f "$agent_installer" ]; then
    echo "Running $agent_installer..."
    bash "$agent_installer"
  else
    echo "Warning: $agent_installer not found. Skipping agent-config installation." >&2
  fi
}

# Link dotfiles
DOTFILES=(
  ".zshrc"
)

for dotfile in "${DOTFILES[@]}"; do
  if [ -f "$DOTFILES_DIR/$dotfile" ]; then
    link_file "$DOTFILES_DIR/$dotfile" "$HOME/$dotfile"
  fi
done

# Clone and install private agent-config
install_agent_config
