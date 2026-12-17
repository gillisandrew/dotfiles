#!/usr/bin/env bash
# Bootstrap script for dotfiles environments.
# Installs Homebrew and chezmoi, then applies dotfiles.
# Safe to re-run — each step is idempotent.
set -euo pipefail

# --- Environment detection (inline — dotfiles-env not on disk yet) ---
case "$(uname -s)" in
  Darwin) DOTFILES_OS="macos" ;;
  *)      DOTFILES_OS="linux" ;;
esac

if [ -n "${REMOTE_CONTAINERS:-}" ] || [ -n "${CODESPACES:-}" ] || [ -f /.dockerenv ]; then
  DOTFILES_ENV="devcontainer"
elif [ "$DOTFILES_OS" = "linux" ] && { [ -d /usr/share/wayland-sessions ] || [ -d /usr/share/xsessions ]; }; then
  DOTFILES_ENV="local-linux"
elif [ "$DOTFILES_OS" = "linux" ]; then
  DOTFILES_ENV="remote-linux"
else
  DOTFILES_ENV="macos"
fi

export DOTFILES_OS DOTFILES_ENV

echo "==> Environment: $DOTFILES_ENV ($DOTFILES_OS)"

# --- Install Homebrew ---
if ! command -v brew >/dev/null 2>&1; then
  echo "==> Installing Homebrew..."
  NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

  # Add brew to PATH for remainder of this script
  if [ "$DOTFILES_OS" = "macos" ]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  else
    eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
  fi
else
  echo "==> Homebrew already installed"
fi

# --- Install chezmoi ---
if ! command -v chezmoi >/dev/null 2>&1; then
  echo "==> Installing chezmoi..."
  HOMEBREW_NO_ENV_HINTS=1 brew install chezmoi
else
  echo "==> chezmoi already installed"
fi

# --- Install mise (to ~/.local/bin) ---
if ! command -v mise >/dev/null 2>&1 && [ ! -x "$HOME/.local/bin/mise" ]; then
  echo "==> Installing mise..."
  curl -fsSL https://mise.run | sh
else
  echo "==> mise already installed"
fi

# --- Devcontainer: fix ZDOTDIR so zsh loads $HOME/.zshrc ---
if [ "$DOTFILES_ENV" = "devcontainer" ] && [ -f /etc/zsh/zshenv ]; then
  if ! grep -q 'ZDOTDIR="\$HOME"' /etc/zsh/zshenv 2>/dev/null; then
    echo "==> Patching /etc/zsh/zshenv for devcontainer ZDOTDIR..."
    sudo tee -a /etc/zsh/zshenv >/dev/null <<'ZSHENV'

# Point ZDOTDIR to $HOME so zsh finds our dotfiles (.zshenv, .zprofile, .zshrc)
export ZDOTDIR="$HOME"
ZSHENV
  fi
fi

# --- Restore age key (decrypts private config in .private/) ---
# From $CHEZMOI_AGE_KEY (devcontainer/Codespaces secret), else 1Password when
# interactive on macOS (Bitwarden only as a fallback if bw is already installed).
# Without it, chezmoi applies the public config only.
age_key="$HOME/.config/chezmoi/key.txt"
op_account="my.1password.ca"
op_ref="op://Private/chezmoi age key/content"
save_age_key() {
  local tmp
  tmp="$(mktemp)"; chmod 600 "$tmp"
  cat > "$tmp"
  if grep -q '^AGE-SECRET-KEY-' "$tmp"; then
    mv "$tmp" "$age_key"
    return 0
  fi
  rm -f "$tmp"
  return 1
}
if [ -f "$age_key" ]; then
  echo "==> age key already present"
else
  mkdir -p "$(dirname "$age_key")"
  if [ -z "${CHEZMOI_AGE_KEY:-}" ] && [ -t 0 ] && [ "$DOTFILES_OS" = "macos" ] && ! command -v op >/dev/null 2>&1; then
    echo "==> Installing 1Password and its CLI..."
    HOMEBREW_NO_ENV_HINTS=1 brew install --cask 1password 1password-cli
    echo "    Open 1Password, sign in, and enable Settings > Developer > Integrate with 1Password CLI."
    printf '    Press Enter when done... '; read -r _
  fi
  if [ -n "${CHEZMOI_AGE_KEY:-}" ]; then
    printf '%s\n' "$CHEZMOI_AGE_KEY" | save_age_key && echo "==> Restored age key from CHEZMOI_AGE_KEY"
  elif [ -t 0 ] && command -v op >/dev/null 2>&1; then
    echo "==> Restoring age key from 1Password..."
    if op read --account "$op_account" "$op_ref" | save_age_key; then
      echo "==> Restored age key from 1Password"
    else
      echo "==> Could not read the age key from 1Password ($op_ref); private config skipped"
    fi
  elif [ -t 0 ] && command -v bw >/dev/null 2>&1; then
    echo "==> Restoring age key from Bitwarden (fallback)..."
    bw login --check >/dev/null 2>&1 || bw login
    BW_SESSION="$(bw unlock --raw)"
    bw get notes "chezmoi age key" --session "$BW_SESSION" | save_age_key || echo "==> Bitwarden note did not contain an age key"
    bw lock >/dev/null
  else
    echo "==> No age key (set CHEZMOI_AGE_KEY or sign in to 1Password); private config skipped"
  fi
fi

# --- Apply dotfiles ---
# chezmoi init prompts for email/AWS/Sentry settings, applies all dotfiles,
# then runs the .chezmoiscripts hooks
echo "==> Applying dotfiles..."
# POSIX way to get script's dir: https://stackoverflow.com/a/29834779/12156188
script_dir="$(cd -P -- "$(dirname -- "$(command -v -- "$0")")" && pwd -P)"

# Symlink source dir so chezmoi reuses this repo instead of cloning a second copy
chezmoi_source="$HOME/.local/share/chezmoi"
if [ "$script_dir" != "$chezmoi_source" ]; then
  mkdir -p "$(dirname "$chezmoi_source")"
  ln -snf "$script_dir" "$chezmoi_source"
  echo "==> Linked $chezmoi_source -> $script_dir"
fi

chezmoi init --apply "--source=$script_dir"

echo "==> Bootstrap complete ($DOTFILES_ENV)"
