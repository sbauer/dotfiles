#!/usr/bin/env bash
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AGENT_CONFIG_REPO="${AGENT_CONFIG_REPO:-sbauer/agent-config}"
AGENT_CONFIG_DIR="${AGENT_CONFIG_DIR:-$HOME/.agent-config}"

while [ "$AGENT_CONFIG_DIR" != "/" ] && [ "${AGENT_CONFIG_DIR%/}" != "$AGENT_CONFIG_DIR" ]; do
  AGENT_CONFIG_DIR="${AGENT_CONFIG_DIR%/}"
done

CLONE_TMP_DIR=""
CLONE_LOCK_DIR=""

cleanup_clone_state() {
  if [ -n "${CLONE_LOCK_DIR:-}" ]; then
    rmdir "$CLONE_LOCK_DIR" 2>/dev/null || true
    CLONE_LOCK_DIR=""
  fi
  if [ -n "${CLONE_TMP_DIR:-}" ]; then
    rm -rf "$CLONE_TMP_DIR"
    CLONE_TMP_DIR=""
  fi
}

trap cleanup_clone_state EXIT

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

normalize_github_repo() {
  local lowered
  lowered="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  local slug=""

  case "$lowered" in
    git@github.com:*)
      slug="${lowered#git@github.com:}"
      ;;
    ssh://git@github.com/*)
      slug="${lowered#ssh://git@github.com/}"
      ;;
    ssh://git@github.com:22/*)
      slug="${lowered#ssh://git@github.com:22/}"
      ;;
    https://github.com/*)
      slug="${lowered#https://github.com/}"
      ;;
    https://*@github.com/*)
      local prefix="${lowered#https://}"
      local userinfo="${prefix%%@github.com/*}"
      if [ "$userinfo" != "$prefix" ] && [[ "$userinfo" != */* ]]; then
        slug="${prefix#*@github.com/}"
      else
        return 1
      fi
      ;;
    *)
      return 1
      ;;
  esac

  while [ "${slug%/}" != "$slug" ]; do
    slug="${slug%/}"
  done
  slug="${slug%.git}"

  if [[ ! "$slug" =~ ^[a-z0-9._-]+/[a-z0-9._-]+$ ]]; then
    return 1
  fi

  printf '%s\n' "$slug"
}

normalize_configured_repo() {
  local input="$1"
  local normalized=""

  if normalized="$(normalize_github_repo "$input")"; then
    printf '%s\n' "$normalized"
    return 0
  fi

  local lowered
  lowered="$(printf '%s' "$input" | tr '[:upper:]' '[:lower:]')"
  while [ "${lowered%/}" != "$lowered" ]; do
    lowered="${lowered%/}"
  done
  lowered="${lowered%.git}"

  if [[ "$lowered" =~ ^[a-z0-9._-]+/[a-z0-9._-]+$ ]]; then
    printf '%s\n' "$lowered"
    return 0
  fi

  return 1
}

is_git_repo_root() {
  local dir="$1"
  if [ ! -d "$dir" ] || ! command -v git >/dev/null 2>&1; then
    return 1
  fi

  local repo_root resolved_root resolved_dir
  repo_root="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 1
  resolved_root="$(cd "$repo_root" && pwd -P)" || return 1
  resolved_dir="$(cd "$dir" && pwd -P)" || return 1

  [ "$resolved_root" = "$resolved_dir" ]
}

get_update_remote() {
  local dir="$1"
  local full_ref=""
  local branch=""
  local remote=""

  full_ref="$(git -C "$dir" symbolic-ref --quiet HEAD 2>/dev/null || true)"
  if [[ "$full_ref" == refs/heads/* ]]; then
    branch="${full_ref#refs/heads/}"
    remote="$(git -C "$dir" config --get "branch.${branch}.remote" 2>/dev/null || true)"
  fi
  printf '%s\n' "${remote:-origin}"
}

verify_existing_repo() {
  local dir="$1"
  local expected_repo="$2"

  if ! expected_repo="$(normalize_configured_repo "$expected_repo")"; then
    echo "Warning: Invalid AGENT_CONFIG_REPO value. Skipping agent-config setup." >&2
    return 1
  fi

  local remote remote_url actual_repo
  remote="$(get_update_remote "$dir")"
  remote_url="$(git -C "$dir" ls-remote --get-url -- "$remote" 2>/dev/null || true)"
  if [ -z "$remote_url" ]; then
    echo "Warning: $dir has no URL configured for its update remote (expected $expected_repo). Skipping agent-config setup." >&2
    return 1
  fi

  if ! actual_repo="$(normalize_github_repo "$remote_url")"; then
    echo "Warning: $dir update remote uses an unsupported or non-GitHub URL (expected $expected_repo). Skipping agent-config setup." >&2
    return 1
  fi

  if [ "$actual_repo" != "$expected_repo" ]; then
    echo "Warning: $dir update remote ($actual_repo) does not match $expected_repo. Skipping agent-config setup." >&2
    return 1
  fi

  return 0
}

publish_clone() {
  local src="$1"
  local dest="$2"
  local parent_dir base_name lock_dir
  parent_dir="$(dirname "$dest")"
  base_name="$(basename "$dest")"
  lock_dir="$parent_dir/.${base_name#.}.lock"

  local attempts=0
  while ! mkdir "$lock_dir" 2>/dev/null; do
    attempts=$((attempts + 1))
    if [ "$attempts" -ge 50 ]; then
      return 1
    fi
    sleep 0.1
  done
  CLONE_LOCK_DIR="$lock_dir"

  local status=0
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    status=2
  elif mv --version >/dev/null 2>&1; then
    if ! mv -T "$src" "$dest" 2>/dev/null; then
      if [ -e "$dest" ] || [ -L "$dest" ]; then
        status=2
      else
        status=1
      fi
    fi
  elif ! mv "$src" "$dest"; then
    status=1
  fi

  rmdir "$lock_dir" 2>/dev/null || true
  CLONE_LOCK_DIR=""
  return "$status"
}

clone_agent_config() {
  local repo_slug="$1"
  local dest="$2"
  repo_slug="$(normalize_configured_repo "$repo_slug")" || return 1

  local parent_dir
  parent_dir="$(dirname "$dest")"
  mkdir -p "$parent_dir" || return 1

  CLONE_TMP_DIR="$(mktemp -d "$parent_dir/.agent-config.tmp.XXXXXX")" || return 1
  local tmp_dest="$CLONE_TMP_DIR/repo"
  local ssh_cmd="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10}"
  local cloned=0

  if command -v gh >/dev/null 2>&1 && GH_HOST=github.com GH_PROMPT_DISABLED=1 gh auth status --hostname github.com >/dev/null 2>&1; then
    echo "Attempting to clone $repo_slug via gh..."
    if GH_HOST=github.com GH_PROMPT_DISABLED=1 GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="$ssh_cmd" gh repo clone "$repo_slug" "$tmp_dest" >/dev/null 2>&1 \
      && is_git_repo_root "$tmp_dest" \
      && verify_existing_repo "$tmp_dest" "$repo_slug" 2>/dev/null; then
      cloned=1
    else
      rm -rf "$tmp_dest"
    fi
  fi

  if [ "$cloned" -eq 0 ] && command -v git >/dev/null 2>&1; then
    echo "Attempting to clone $repo_slug via SSH..."
    if GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="$ssh_cmd" git clone "git@github.com:${repo_slug}.git" "$tmp_dest" >/dev/null 2>&1 \
      && is_git_repo_root "$tmp_dest" \
      && verify_existing_repo "$tmp_dest" "$repo_slug" 2>/dev/null; then
      cloned=1
    else
      rm -rf "$tmp_dest"
    fi

    if [ "$cloned" -eq 0 ]; then
      echo "Attempting to clone $repo_slug via HTTPS..."
      if GIT_TERMINAL_PROMPT=0 git clone "https://github.com/${repo_slug}.git" "$tmp_dest" >/dev/null 2>&1 \
        && is_git_repo_root "$tmp_dest" \
        && verify_existing_repo "$tmp_dest" "$repo_slug" 2>/dev/null; then
        cloned=1
      else
        rm -rf "$tmp_dest"
      fi
    fi
  fi

  local status=1
  if [ "$cloned" -eq 1 ]; then
    status=0
    publish_clone "$tmp_dest" "$dest" || status=$?
  fi

  rm -rf "$CLONE_TMP_DIR"
  CLONE_TMP_DIR=""
  return "$status"
}

run_agent_installer() {
  local agent_installer="$AGENT_CONFIG_DIR/install.sh"
  if [ -f "$agent_installer" ]; then
    echo "Running $agent_installer..."
    bash "$agent_installer"
  else
    echo "Warning: $agent_installer not found. Skipping agent-config installation." >&2
  fi
}

update_and_install_existing_agent_config() {
  local repo_slug="$1"

  if ! is_git_repo_root "$AGENT_CONFIG_DIR"; then
    echo "Warning: $AGENT_CONFIG_DIR exists and is not a git repository root. Skipping agent-config setup." >&2
    return 0
  fi

  if ! verify_existing_repo "$AGENT_CONFIG_DIR" "$repo_slug"; then
    return 0
  fi

  echo "Updating existing $AGENT_CONFIG_DIR..."
  local ssh_cmd="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10}"
  if ! GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="$ssh_cmd" git -C "$AGENT_CONFIG_DIR" pull --ff-only >/dev/null 2>&1; then
    echo "Warning: Could not update $AGENT_CONFIG_DIR; continuing with existing checkout." >&2
  fi

  run_agent_installer
}

install_agent_config() {
  local repo_slug
  if ! repo_slug="$(normalize_configured_repo "$AGENT_CONFIG_REPO")"; then
    echo "Warning: Invalid AGENT_CONFIG_REPO value. Skipping agent-config setup." >&2
    return 0
  fi

  if [ -e "$AGENT_CONFIG_DIR" ] || [ -L "$AGENT_CONFIG_DIR" ]; then
    update_and_install_existing_agent_config "$repo_slug"
    return 0
  fi

  local clone_status=0
  clone_agent_config "$repo_slug" "$AGENT_CONFIG_DIR" || clone_status=$?

  if [ "$clone_status" -eq 0 ]; then
    echo "Cloned $repo_slug into $AGENT_CONFIG_DIR"
    run_agent_installer
  elif [ "$clone_status" -eq 2 ]; then
    echo "$AGENT_CONFIG_DIR was created concurrently; verifying existing checkout..."
    update_and_install_existing_agent_config "$repo_slug"
  else
    echo "Warning: Could not clone private repo $repo_slug (not authenticated or no access). Skipping agent-config setup." >&2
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
