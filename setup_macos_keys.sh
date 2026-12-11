#!/usr/bin/env bash
# setup_macos_pgp.sh
#
# Sets up GnuPG, pinentry-mac, SSH (Apple Keychain), Git commit/tag signing,
# and shell environment on macOS (Apple Silicon / ARM64, including macOS 27).
#
# Expects both `pgp.key` and `ssh.key` inside KEY_DIR
# (default: ~/SYGtech/icaras-interconnect). Exits immediately if either file
# is missing. Prompts securely for passphrases, enrolls both keys into GPG,
# macOS SSH agent/Keychain, Git, and shell config, verifies enrollment, and
# securely deletes both source key files only after every check succeeds.

set -euo pipefail
umask 077

# ---------------------------------------------------------------------------
# Defaults & constants
# ---------------------------------------------------------------------------
KEY_DIR="${HOME}/SYGtech/icaras-interconnect"
KEEP_KEYS=0
RELOAD_SHELL=1

GNUPG_DIR="${GNUPGHOME:-${HOME}/.gnupg}"
SSH_DIR="${HOME}/.ssh"
ZSHRC_FILE="${HOME}/.zshrc"
BASH_PROFILE_FILE="${HOME}/.bash_profile"

BLOCK_SSH_BEGIN="# >>> setup_macos_pgp SSH >>>"
BLOCK_SSH_END="# <<< setup_macos_pgp SSH <<<"
BLOCK_SHELL_BEGIN="# >>> setup_macos_pgp GPG/SSH >>>"
BLOCK_SHELL_END="# <<< setup_macos_pgp GPG/SSH <<<"
BLOCK_GPG_AGENT_BEGIN="# >>> setup_macos_pgp gpg-agent >>>"
BLOCK_GPG_AGENT_END="# <<< setup_macos_pgp gpg-agent <<<"
BLOCK_GPG_CONF_BEGIN="# >>> setup_macos_pgp gpg >>>"
BLOCK_GPG_CONF_END="# <<< setup_macos_pgp gpg <<<"

TMP_DIR=""
PGP_PASS=""
SSH_PASS=""

# ---------------------------------------------------------------------------
# Logging & cleanup helpers
# ---------------------------------------------------------------------------
log_info()  { printf '[INFO]  %s\n' "$*"; }
log_ok()    { printf '[OK]    %s\n' "$*"; }
log_warn()  { printf '[WARN]  %s\n' "$*" >&2; }
log_error() { printf '[ERROR] %s\n' "$*" >&2; }

die() {
    log_error "$*"
    exit 1
}

cleanup() {
    PGP_PASS=""
    SSH_PASS=""
    unset PGP_PASS SSH_PASS
    if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR}" ]]; then
        chmod -R u+w "${TMP_DIR}" 2>/dev/null || true
        /bin/rm -rfP "${TMP_DIR}" 2>/dev/null || /bin/rm -rf "${TMP_DIR}" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

usage() {
    cat << 'EOF'
Usage: setup_macos_pgp.sh [OPTIONS] [KEY_DIR]

Sets up Homebrew GnuPG + pinentry-mac, enrolls pgp.key and ssh.key into GPG,
macOS SSH Keychain, Git global signing, and shell config, then deletes both
source key files after full verification.

Arguments:
  KEY_DIR         Directory containing pgp.key and ssh.key
                  (default: ~/SYGtech/icaras-interconnect)

Options:
  --key-dir DIR   Explicitly specify the directory containing pgp.key and ssh.key
  --keep-keys     Do not delete pgp.key and ssh.key after enrollment
  --no-reload     Do not replace the current process with a fresh login shell at the end
  -h, --help      Show this help message and exit
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --key-dir)
                [[ $# -ge 2 ]] || die "--key-dir requires a directory argument"
                KEY_DIR="$2"
                shift 2
                ;;
            --keep-keys)
                KEEP_KEYS=1
                shift
                ;;
            --no-reload)
                RELOAD_SHELL=0
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            -*)
                die "Unknown option: $1 (use --help for usage)"
                ;;
            *)
                KEY_DIR="$1"
                shift
                ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# File / config helpers (macOS Bash 3.2 safe, atomic updates)
# ---------------------------------------------------------------------------
backup_once() {
    local target="$1"
    local marker="$2"
    if [[ -f "$target" ]] && ! grep -qF "$marker" "$target" 2>/dev/null; then
        local ts
        ts="$(date +%Y%m%d-%H%M%S)"
        cp -p "$target" "${target}.bak.${ts}"
        log_info "Backed up existing ${target} -> ${target}.bak.${ts}"
    fi
}

upsert_managed_block() {
    local target="$1"
    local begin_marker="$2"
    local end_marker="$3"
    local content="$4"
    local mode="${5:-644}"

    local block_file="${TMP_DIR}/block.$$"
    local out_file="${TMP_DIR}/out.$$"

    {
        printf '%s\n' "$begin_marker"
        printf '%s\n' "$content"
        printf '%s\n' "$end_marker"
    } > "$block_file"

    if [[ ! -f "$target" ]]; then
        cp "$block_file" "$out_file"
    elif grep -qF "$begin_marker" "$target" 2>/dev/null; then
        awk -v begin="$begin_marker" -v end="$end_marker" -v bfile="$block_file" '
            BEGIN { in_block = 0; replaced = 0 }
            $0 == begin {
                while ((getline line < bfile) > 0) print line
                close(bfile)
                in_block = 1
                replaced = 1
                next
            }
            in_block {
                if ($0 == end) {
                    in_block = 0
                }
                next
            }
            { print }
            END {
                if (!replaced) {
                    print ""
                    while ((getline line < bfile) > 0) print line
                    close(bfile)
                }
            }
        ' "$target" > "$out_file"
    else
        cp "$target" "$out_file"
        if [[ -s "$out_file" ]]; then
            printf '\n' >> "$out_file"
        fi
        cat "$block_file" >> "$out_file"
    fi

    mv "$out_file" "$target"
    chmod "$mode" "$target"
    rm -f "$block_file"
}

strip_matching_lines() {
    local target="$1"
    local regex="$2"
    local mode="${3:-600}"
    [[ -f "$target" ]] || return 0
    local out_file="${TMP_DIR}/strip.$$"
    awk -v pat="$regex" '$0 !~ pat { print }' "$target" > "$out_file"
    mv "$out_file" "$target"
    chmod "$mode" "$target"
}

# ---------------------------------------------------------------------------
# Preflight checks
# ---------------------------------------------------------------------------
preflight_checks() {
    if [[ "$(uname -s)" != "Darwin" ]]; then
        die "This script is intended for macOS (Darwin) only."
    fi

    local arch
    arch="$(uname -m)"
    if [[ "$arch" != "arm64" ]]; then
        log_warn "Expected Apple Silicon (arm64), detected '${arch}'. Continuing with dynamic Homebrew prefix."
    fi

    PGP_KEY_FILE="${KEY_DIR}/pgp.key"
    SSH_KEY_FILE="${KEY_DIR}/ssh.key"

    if [[ ! -d "$KEY_DIR" ]]; then
        die "Key directory does not exist: ${KEY_DIR}"
    fi
    if [[ ! -f "$PGP_KEY_FILE" || ! -s "$PGP_KEY_FILE" ]]; then
        die "Required PGP private key file not found or empty: ${PGP_KEY_FILE}"
    fi
    if [[ ! -f "$SSH_KEY_FILE" || ! -s "$SSH_KEY_FILE" ]]; then
        die "Required SSH private key file not found or empty: ${SSH_KEY_FILE}"
    fi

    if [[ ! -t 0 ]]; then
        die "Interactive terminal (TTY) required to securely prompt for key passphrases."
    fi

    # Ensure restrictive permissions on source key files
    chmod 400 "$PGP_KEY_FILE" "$SSH_KEY_FILE"

    # Load Apple Silicon Homebrew into PATH if present
    if [[ -x /opt/homebrew/bin/brew ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [[ -x /usr/local/bin/brew ]]; then
        eval "$(/usr/local/bin/brew shellenv)"
    fi

    if ! command -v brew >/dev/null 2>&1; then
        die "Homebrew is not installed. Install it first from https://brew.sh and re-run this script."
    fi

    BREW_PREFIX="$(brew --prefix)"
    TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/setup_macos_pgp.XXXXXX")"
    chmod 700 "$TMP_DIR"

    if tty -s 2>/dev/null; then
        GPG_TTY="$(tty)"
        export GPG_TTY
    fi

    log_ok "Preflight passed (macOS $(sw_vers -productVersion 2>/dev/null || echo unknown), ${arch}, Homebrew: ${BREW_PREFIX})"
    log_ok "Found key files: ${PGP_KEY_FILE} and ${SSH_KEY_FILE}"
}

# ---------------------------------------------------------------------------
# Step 1: Install GnuPG & pinentry-mac via Homebrew
# ---------------------------------------------------------------------------
install_packages() {
    local to_install=()

    if [[ ! -x "${BREW_PREFIX}/bin/gpg" ]]; then
        to_install+=("gnupg")
    fi
    if [[ ! -x "${BREW_PREFIX}/bin/pinentry-mac" ]]; then
        to_install+=("pinentry-mac")
    fi

    if [[ ${#to_install[@]} -gt 0 ]]; then
        log_info "Installing Homebrew packages: ${to_install[*]}"
        brew install "${to_install[@]}"
    else
        log_ok "gnupg and pinentry-mac are already installed via Homebrew."
    fi

    GPG_BIN="${BREW_PREFIX}/bin/gpg"
    GPGCONF_BIN="${BREW_PREFIX}/bin/gpgconf"
    GPG_CONNECT_AGENT_BIN="${BREW_PREFIX}/bin/gpg-connect-agent"
    PINENTRY_BIN="${BREW_PREFIX}/bin/pinentry-mac"

    [[ -x "$GPG_BIN" ]] || die "gpg binary not found at ${GPG_BIN}"
    [[ -x "$PINENTRY_BIN" ]] || die "pinentry-mac binary not found at ${PINENTRY_BIN}"

    log_ok "Using gpg: ${GPG_BIN} ($("$GPG_BIN" --version | head -n 1))"
    log_ok "Using pinentry-mac: ${PINENTRY_BIN}"
}

# ---------------------------------------------------------------------------
# Step 2: Configure GnuPG, gpg-agent, and pinentry-mac Keychain defaults
# ---------------------------------------------------------------------------
configure_gnupg() {
    mkdir -p "$GNUPG_DIR"
    chmod 700 "$GNUPG_DIR"
    find "$GNUPG_DIR" -type d -exec chmod 700 {} + 2>/dev/null || true
    find "$GNUPG_DIR" -type f -exec chmod 600 {} + 2>/dev/null || true

    local gpg_agent_conf="${GNUPG_DIR}/gpg-agent.conf"
    local gpg_conf="${GNUPG_DIR}/gpg.conf"

    # Configure gpg-agent.conf (remove stale pinentry/cache directives first)
    backup_once "$gpg_agent_conf" "$BLOCK_GPG_AGENT_BEGIN"
    strip_matching_lines "$gpg_agent_conf" '^[[:space:]]*(pinentry-program|default-cache-ttl|max-cache-ttl)[[:space:]]+' 600

    local agent_block
    agent_block=$(cat << EOF
pinentry-program ${PINENTRY_BIN}
default-cache-ttl 86400
max-cache-ttl 604800
EOF
)
    upsert_managed_block "$gpg_agent_conf" "$BLOCK_GPG_AGENT_BEGIN" "$BLOCK_GPG_AGENT_END" "$agent_block" 600

    # Configure gpg.conf (modern GnuPG 2.4+ defaults; avoid obsolete use-agent & broken no-tty)
    backup_once "$gpg_conf" "$BLOCK_GPG_CONF_BEGIN"
    strip_matching_lines "$gpg_conf" '^[[:space:]]*(use-agent|no-tty)[[:space:]]*$' 600

    local gpg_block
    gpg_block=$(cat << 'EOF'
keyid-format 0xlong
with-fingerprint
personal-cipher-preferences AES256 AES192 AES
personal-digest-preferences SHA512 SHA384 SHA256
cert-digest-algo SHA512
default-preference-list SHA512 SHA384 SHA256 AES256 AES192 AES ZLIB BZIP2 ZIP Uncompressed
EOF
)
    upsert_managed_block "$gpg_conf" "$BLOCK_GPG_CONF_BEGIN" "$BLOCK_GPG_CONF_END" "$gpg_block" 600

    # Enable macOS Keychain integration in pinentry-mac
    defaults write org.gpgtools.common UseKeychain -bool yes
    defaults write org.gpgtools.common DisableKeychain -bool no

    # Restart gpg-agent cleanly
    "$GPGCONF_BIN" --kill gpg-agent >/dev/null 2>&1 || true
    "$GPGCONF_BIN" --launch gpg-agent
    "$GPG_CONNECT_AGENT_BIN" updatestartuptty /bye >/dev/null 2>&1 || true

    log_ok "Configured ${gpg_agent_conf}, ${gpg_conf}, and pinentry-mac Keychain integration."
}

# ---------------------------------------------------------------------------
# Step 3: Inspect, import, trust, and verify pgp.key
# ---------------------------------------------------------------------------
enroll_pgp_key() {
    # Verify the file actually contains a PGP secret key packet
    if ! "$GPG_BIN" --batch --no-tty --list-packets "$PGP_KEY_FILE" 2>/dev/null | grep -Eq 'secret (sub )?key packet'; then
        die "${PGP_KEY_FILE} does not appear to contain a PGP secret key."
    fi

    local key_info
    key_info="$("$GPG_BIN" --batch --show-keys --with-colons "$PGP_KEY_FILE" 2>/dev/null)" || \
        die "Failed to parse PGP key file: ${PGP_KEY_FILE}"

    PGP_FPR="$(printf '%s\n' "$key_info" | awk -F: '
        ($1 == "sec" || $1 == "pub") && !found { seen=1; next }
        seen && $1 == "fpr" { print $10; found=1; exit }
    ')"
    PGP_UID="$(printf '%s\n' "$key_info" | awk -F: '$1 == "uid" && $10 != "" { print $10; exit }')"

    [[ -n "$PGP_FPR" ]] || die "Could not determine primary fingerprint from ${PGP_KEY_FILE}"

    log_info "Detected PGP key: ${PGP_FPR}"
    if [[ -n "$PGP_UID" ]]; then
        log_info "PGP identity:     ${PGP_UID}"
    fi

    local pgp_pw_file="${TMP_DIR}/pgp.pw"
    local attempt=1
    local max_attempts=3
    PGP_HAS_PASSPHRASE=1

    while [[ $attempt -le $max_attempts ]]; do
        printf '\n'
        IFS= read -r -s -p "Enter PGP private key passphrase (attempt ${attempt}/${max_attempts}, leave blank if none): " PGP_PASS
        printf '\n'

        if [[ -z "$PGP_PASS" ]]; then
            PGP_HAS_PASSPHRASE=0
        else
            PGP_HAS_PASSPHRASE=1
        fi

        printf '%s\n' "$PGP_PASS" > "$pgp_pw_file"
        chmod 600 "$pgp_pw_file"

        # Import using loopback pinentry + fd 3 (never leaks passphrase in argv)
        if "$GPG_BIN" --batch --yes --pinentry-mode loopback --passphrase-fd 3 \
            --import "$PGP_KEY_FILE" 3<"$pgp_pw_file" >/dev/null 2>&1; then

            # Confirm the secret key is present in keyring AND can actually sign
            if "$GPG_BIN" --list-secret-keys --with-colons "$PGP_FPR" 2>/dev/null | grep -q '^sec:' && \
               printf 'setup_macos_pgp verification\n' | "$GPG_BIN" --batch --yes \
                   --pinentry-mode loopback --passphrase-fd 3 \
                   --local-user "$PGP_FPR" --clearsign 3<"$pgp_pw_file" >/dev/null 2>&1; then
                break
            fi
        fi

        log_warn "PGP import or signing verification failed (wrong passphrase?)."
        attempt=$((attempt + 1))
        if [[ $attempt -gt $max_attempts ]]; then
            die "Failed to enroll PGP key after ${max_attempts} attempts. Source key files were NOT deleted."
        fi
    done

    # Wipe temporary PGP passphrase immediately
    PGP_PASS=""
    /bin/rm -fP "$pgp_pw_file" 2>/dev/null || /bin/rm -f "$pgp_pw_file"

    # Set ultimate ownertrust on the imported primary key
    printf '%s:6:\n' "$PGP_FPR" | "$GPG_BIN" --import-ownertrust >/dev/null 2>&1
    log_ok "Imported PGP secret key, set ultimate trust, and verified signing."
}

# ---------------------------------------------------------------------------
# Step 4: Configure Git global GPG signing
# ---------------------------------------------------------------------------
configure_git() {
    git config --global gpg.format openpgp
    git config --global gpg.program "$GPG_BIN"
    git config --global user.signingkey "$PGP_FPR"
    git config --global commit.gpgsign true
    git config --global tag.gpgsign true

    # Populate user.name / user.email from PGP UID only if currently unset
    if [[ -n "${PGP_UID:-}" ]]; then
        local existing_name existing_email parsed_email parsed_name
        existing_name="$(git config --global --get user.name 2>/dev/null || true)"
        existing_email="$(git config --global --get user.email 2>/dev/null || true)"

        parsed_email="$(printf '%s\n' "$PGP_UID" | sed -n 's/.*<\([^>]*\)>.*/\1/p')"
        parsed_name="$(printf '%s\n' "$PGP_UID" | sed 's/[[:space:]]*<[^>]*>.*$//; s/[[:space:]]*([^)]*)[[:space:]]*$//; s/[[:space:]]*$//')"

        if [[ -z "$existing_name" && -n "$parsed_name" ]]; then
            git config --global user.name "$parsed_name"
            log_info "Set git global user.name -> ${parsed_name}"
        fi
        if [[ -z "$existing_email" && -n "$parsed_email" ]]; then
            git config --global user.email "$parsed_email"
            log_info "Set git global user.email -> ${parsed_email}"
        fi
    fi

    # Verify git signing key matches
    local configured_key
    configured_key="$(git config --global --get user.signingkey)"
    [[ "$configured_key" == "$PGP_FPR" ]] || die "Git user.signingkey verification failed."

    log_ok "Configured Git global commit & tag signing with ${PGP_FPR}."
}

# ---------------------------------------------------------------------------
# Step 5: Enroll ssh.key into ~/.ssh, ~/.ssh/config, and macOS Apple Keychain
# ---------------------------------------------------------------------------
enroll_ssh_key() {
    local askpass_script="${TMP_DIR}/ssh_askpass.sh"
    local ssh_pw_file="${TMP_DIR}/ssh.pw"
    local ssh_pub_key=""
    local ssh_has_passphrase=0

    cat > "$askpass_script" << 'EOF'
#!/bin/sh
cat "$SETUP_MACOS_PGP_SSH_PW_FILE"
EOF
    chmod 700 "$askpass_script"

    # First check whether ssh.key is passphrase-protected
    if ssh_pub_key="$(SSH_ASKPASS_REQUIRE=never /usr/bin/ssh-keygen -y -P "" -f "$SSH_KEY_FILE" 2>/dev/null)"; then
        ssh_has_passphrase=0
        log_info "Detected SSH private key without a passphrase."
    else
        ssh_has_passphrase=1
        local attempt=1
        local max_attempts=3

        while [[ $attempt -le $max_attempts ]]; do
            printf '\n'
            IFS= read -r -s -p "Enter SSH private key passphrase (attempt ${attempt}/${max_attempts}): " SSH_PASS
            printf '\n'

            printf '%s\n' "$SSH_PASS" > "$ssh_pw_file"
            chmod 600 "$ssh_pw_file"

            if ssh_pub_key="$(SETUP_MACOS_PGP_SSH_PW_FILE="$ssh_pw_file" \
                SSH_ASKPASS="$askpass_script" \
                SSH_ASKPASS_REQUIRE=force \
                /usr/bin/ssh-keygen -y -f "$SSH_KEY_FILE" 2>/dev/null)"; then
                break
            fi

            log_warn "Incorrect SSH passphrase or invalid SSH private key."
            attempt=$((attempt + 1))
            if [[ $attempt -gt $max_attempts ]]; then
                die "Failed to unlock SSH key after ${max_attempts} attempts. Source key files were NOT deleted."
            fi
        done
    fi

    [[ -n "$ssh_pub_key" ]] || die "Failed to derive public key from ${SSH_KEY_FILE}"

    local key_type key_basename
    key_type="$(printf '%s\n' "$ssh_pub_key" | awk '{print $1}')"
    case "$key_type" in
        ssh-ed25519)       key_basename="id_ed25519" ;;
        ssh-rsa)           key_basename="id_rsa" ;;
        ecdsa-sha2-*)      key_basename="id_ecdsa" ;;
        sk-ssh-ed25519*)   key_basename="id_ed25519_sk" ;;
        sk-ecdsa-*)        key_basename="id_ecdsa_sk" ;;
        *)                 key_basename="id_imported" ;;
    esac

    mkdir -p "$SSH_DIR"
    chmod 700 "$SSH_DIR"

    # Compute source fingerprint via derived public key
    local src_pub_tmp="${TMP_DIR}/src.pub"
    printf '%s\n' "$ssh_pub_key" > "$src_pub_tmp"
    SSH_FPR="$(/usr/bin/ssh-keygen -lf "$src_pub_tmp" | awk '{print $2}')"
    [[ -n "$SSH_FPR" ]] || die "Failed to compute SSH key fingerprint."

    # Choose destination path without clobbering a different existing key
    SSH_DEST="${SSH_DIR}/${key_basename}"
    if [[ -f "$SSH_DEST" ]]; then
        local existing_fp=""
        if [[ -f "${SSH_DEST}.pub" ]]; then
            existing_fp="$(/usr/bin/ssh-keygen -lf "${SSH_DEST}.pub" 2>/dev/null | awk '{print $2}' || true)"
        else
            existing_fp="$(/usr/bin/ssh-keygen -lf "$SSH_DEST" 2>/dev/null | awk '{print $2}' || true)"
        fi

        if [[ -n "$existing_fp" && "$existing_fp" == "$SSH_FPR" ]]; then
            log_info "Matching SSH key already exists at ${SSH_DEST}; refreshing permissions and enrollment."
        else
            SSH_DEST="${SSH_DIR}/${key_basename}_icaras"
            log_warn "Different SSH key already exists at ${SSH_DIR}/${key_basename}; installing to ${SSH_DEST} instead."
        fi
    fi

    install -m 600 "$SSH_KEY_FILE" "$SSH_DEST"
    printf '%s\n' "$ssh_pub_key" > "${SSH_DEST}.pub"
    chmod 644 "${SSH_DEST}.pub"

    # Update ~/.ssh/config (Host * block placed at end per ssh_config(5) precedence)
    local ssh_config="${SSH_DIR}/config"
    local ssh_dest_tilde="~/.ssh/$(basename "$SSH_DEST")"
    backup_once "$ssh_config" "$BLOCK_SSH_BEGIN"

    local ssh_config_block
    ssh_config_block=$(cat << EOF
Host *
  AddKeysToAgent yes
  UseKeychain yes
  IdentityFile ${ssh_dest_tilde}
EOF
)
    upsert_managed_block "$ssh_config" "$BLOCK_SSH_BEGIN" "$BLOCK_SSH_END" "$ssh_config_block" 600

    # Enroll into Apple's native ssh-agent & macOS Keychain
    if [[ -z "${SSH_AUTH_SOCK:-}" || ! -S "${SSH_AUTH_SOCK}" ]]; then
        die "macOS SSH agent socket (SSH_AUTH_SOCK) is not available. Ensure launchd ssh-agent is running."
    fi

    if [[ $ssh_has_passphrase -eq 1 ]]; then
        SETUP_MACOS_PGP_SSH_PW_FILE="$ssh_pw_file" \
            SSH_ASKPASS="$askpass_script" \
            SSH_ASKPASS_REQUIRE=force \
            /usr/bin/ssh-add --apple-use-keychain "$SSH_DEST" >/dev/null
    else
        /usr/bin/ssh-add --apple-use-keychain "$SSH_DEST" >/dev/null
    fi

    # Wipe temporary SSH passphrase immediately
    SSH_PASS=""
    /bin/rm -fP "$ssh_pw_file" 2>/dev/null || /bin/rm -f "$ssh_pw_file"

    # Verify the enrolled key is present in ssh-agent
    if ! /usr/bin/ssh-add -l 2>/dev/null | grep -qF "$SSH_FPR"; then
        die "SSH key (${SSH_FPR}) did not appear in ssh-add -l after enrollment. Source keys were NOT deleted."
    fi

    log_ok "Installed SSH key to ${SSH_DEST} (${key_type}, ${SSH_FPR}) and enrolled into Apple Keychain."
}

# ---------------------------------------------------------------------------
# Step 6: Configure shell startup files (~/.zshrc, and ~/.bash_profile if present)
# ---------------------------------------------------------------------------
configure_shell() {
    local shell_block
    shell_block=$(cat << EOF
if [ -x "${BREW_PREFIX}/bin/brew" ]; then
  eval "\$("${BREW_PREFIX}/bin/brew" shellenv)"
fi
if tty -s 2>/dev/null; then
  GPG_TTY="\$(tty)"
  export GPG_TTY
fi
if command -v gpgconf >/dev/null 2>&1; then
  gpgconf --launch gpg-agent >/dev/null 2>&1
fi
EOF
)

    upsert_managed_block "$ZSHRC_FILE" "$BLOCK_SHELL_BEGIN" "$BLOCK_SHELL_END" "$shell_block" 644
    log_ok "Updated ${ZSHRC_FILE} with Homebrew, GPG_TTY, and gpg-agent initialization."

    if [[ -f "$BASH_PROFILE_FILE" ]]; then
        upsert_managed_block "$BASH_PROFILE_FILE" "$BLOCK_SHELL_BEGIN" "$BLOCK_SHELL_END" "$shell_block" 644
        log_ok "Updated ${BASH_PROFILE_FILE} as well."
    fi
}

# ---------------------------------------------------------------------------
# Step 7: Optional one-time pinentry-mac GUI prompt to persist GPG passphrase
# ---------------------------------------------------------------------------
verify_pinentry_mac_gui() {
    # Flush agent cache so pinentry-mac actually triggers
    "$GPGCONF_BIN" --kill gpg-agent >/dev/null 2>&1 || true
    "$GPGCONF_BIN" --launch gpg-agent
    "$GPG_CONNECT_AGENT_BIN" updatestartuptty /bye >/dev/null 2>&1 || true

    if [[ "${PGP_HAS_PASSPHRASE:-1}" -eq 0 ]]; then
        return 0
    fi

    if [[ -n "${SSH_CONNECTION:-}" ]]; then
        log_warn "SSH session detected; skipping GUI pinentry-mac Keychain prompt."
        log_warn "Run 'echo test | gpg --clearsign' locally once to save your GPG passphrase in macOS Keychain."
        return 0
    fi

    printf '\n'
    log_info "Triggering pinentry-mac once so you can verify the GUI dialog and check 'Save in Keychain'..."
    if printf 'pinentry-mac keychain verification\n' | "$GPG_BIN" --local-user "$PGP_FPR" --clearsign >/dev/null 2>&1; then
        log_ok "pinentry-mac GUI signing succeeded."
    else
        log_warn "pinentry-mac GUI prompt was cancelled or failed. Your key IS enrolled; run 'echo test | gpg --clearsign' later to save it in Keychain."
    fi
}

# ---------------------------------------------------------------------------
# Step 8: Final verification & secure deletion of source keys
# ---------------------------------------------------------------------------
verify_and_delete_source_keys() {
    # Final hard verification before deleting anything irreversible
    "$GPG_BIN" --list-secret-keys --with-colons "$PGP_FPR" 2>/dev/null | grep -q '^sec:' || \
        die "Final verification failed: GPG secret key ${PGP_FPR} not found in keyring. Keeping source keys."
    [[ -f "$SSH_DEST" && -f "${SSH_DEST}.pub" ]] || \
        die "Final verification failed: Installed SSH key files missing at ${SSH_DEST}. Keeping source keys."
    /usr/bin/ssh-add -l 2>/dev/null | grep -qF "$SSH_FPR" || \
        die "Final verification failed: SSH key ${SSH_FPR} not active in ssh-agent. Keeping source keys."
    [[ "$(git config --global --get user.signingkey)" == "$PGP_FPR" ]] || \
        die "Final verification failed: Git signing key mismatch. Keeping source keys."

    if [[ "$KEEP_KEYS" -eq 1 ]]; then
        log_warn "--keep-keys specified; leaving ${PGP_KEY_FILE} and ${SSH_KEY_FILE} intact."
        return 0
    fi

    chmod 600 "$PGP_KEY_FILE" "$SSH_KEY_FILE"
    /bin/rm -fP "$PGP_KEY_FILE" "$SSH_KEY_FILE"

    if [[ -e "$PGP_KEY_FILE" || -e "$SSH_KEY_FILE" ]]; then
        die "Failed to delete one or both source key files!"
    fi

    log_ok "Deleted source key files: ${PGP_KEY_FILE} and ${SSH_KEY_FILE}"
}

print_summary() {
    cat << EOF

===============================================================================
  macOS PGP + SSH Enrollment Complete
===============================================================================
  GPG Binary:      ${GPG_BIN}
  Pinentry:        ${PINENTRY_BIN} (Keychain enabled)
  GPG Fingerprint: ${PGP_FPR}
  GPG Identity:    ${PGP_UID:-"(none)"}
  Git Signing:     commit.gpgsign=true, tag.gpgsign=true

  SSH Private Key: ${SSH_DEST}
  SSH Public Key:  ${SSH_DEST}.pub
  SSH Fingerprint: ${SSH_FPR}
  SSH Keychain:    Enrolled via /usr/bin/ssh-add --apple-use-keychain

  Source Keys:     $(if [[ "$KEEP_KEYS" -eq 1 ]]; then echo "Kept (--keep-keys)"; else echo "Deleted (${PGP_KEY_FILE}, ${SSH_KEY_FILE})"; fi)

Next steps:
  $(if [[ "$RELOAD_SHELL" -eq 1 && -t 0 && -t 1 ]]; then echo "1. Your shell will now reload automatically (~/.zshrc)."; else echo "1. Reload your shell:  source ~/.zshrc"; fi)
  2. Test GitHub SSH:    ssh -T git@github.com
  3. Test GPG signing:   echo "test" | gpg --clearsign
===============================================================================
EOF
}

reload_shell() {
    if [[ "$RELOAD_SHELL" -ne 1 || ! -t 0 || ! -t 1 ]]; then
        return 0
    fi

    local target_shell="${SHELL:-/bin/zsh}"
    if [[ ! -x "$target_shell" ]]; then
        target_shell="/bin/zsh"
    fi

    log_info "Reloading shell (${target_shell} -l) so ~/.zshrc takes effect immediately..."
    # exec replaces this process and skips EXIT traps, so run cleanup explicitly first
    cleanup
    trap - EXIT INT TERM
    exec "$target_shell" -l
}

main() {
    parse_args "$@"
    preflight_checks
    install_packages
    configure_gnupg
    enroll_pgp_key
    configure_git
    enroll_ssh_key
    configure_shell
    verify_pinentry_mac_gui
    verify_and_delete_source_keys
    print_summary
    reload_shell
}

main "$@"
