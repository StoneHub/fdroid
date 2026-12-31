#!/usr/bin/env bash
# Per-app signing keys for Monroe's Android apps. Each key is stored in the
# macOS Keychain, backed up to 1Password (Personal vault by default when `op`
# is signed in), and copied to the app repo's GitHub Actions secrets. The script
# never prints a password or key, only certificate fingerprints.
#
# Agents may run (they only write to the Keychain, never read it):
#   scripts/app-key.sh new <owner/repo> [--cn "App Name"] [--vault <vault>] [--no-1password]
#       Generate a keystore, store it in the Keychain, back it up to 1Password,
#       and set the repo's secrets.
#   scripts/app-key.sh import <owner/repo> <release-signing.properties> [--vault <vault>] [--no-1password]
#       Store an existing key described by a properties file with storeFile,
#       storePassword, keyAlias and keyPassword (storeFile relative to the
#       file's folder), back it up to 1Password, then set the repo's secrets.
#   scripts/app-key.sh index-new <owner/repo> [--vault <vault>] [--no-1password]
#       Generate the F-Droid repo index key (alias "repokey"), back it up to
#       1Password, and set the FDROID_KEYSTORE_* secrets on <owner/repo>.
#
# Monroe only (they read the Keychain, which agents are not allowed to do):
#   scripts/app-key.sh push <owner/repo>          Copy the Keychain key to the repo secrets again.
#   scripts/app-key.sh fingerprint <owner/repo>   Print the cert SHA-256 from the Keychain copy.
#   scripts/app-key.sh export <owner/repo> <dir>  Write the keystore to <dir> (for a backup).
#   scripts/app-key.sh backup-1password <owner/repo> [--vault <vault>]
#       Back up one Keychain key (or index:<owner/repo>) to 1Password (default vault: Personal).
#   scripts/app-key.sh backup-1password --all [--vault <vault>]
#       Back up every key in the Keychain service fdroid-signing to 1Password (idempotent).
#   Use "index:<owner/repo>" as the repo for the index key.
#
# Keychain layout: service "fdroid-signing", account "<owner/repo>:<field>",
# fields keystore (base64 PKCS12), storepass, keypass, alias. The index key's
# accounts start with "index:<owner/repo>".
set -euo pipefail

SERVICE="fdroid-signing"
OP_VAULT="${FDROID_OP_VAULT:-Personal}"
OP_ENABLED=1
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

die() { echo "app-key: $*" >&2; exit 1; }

kc_set() { # account value
  security add-generic-password -U -s "$SERVICE" -a "$1" -l "$SERVICE $1" -w "$2" >/dev/null
}

kc_exists() { # account (attributes only, no secret)
  security find-generic-password -s "$SERVICE" -a "$1" >/dev/null 2>&1
}

kc_get() { # account  (Monroe-only commands)
  security find-generic-password -s "$SERVICE" -a "$1" -w 2>/dev/null || die "no Keychain item $SERVICE/$1"
}

random_password() { openssl rand -hex 24; }

cert_sha256() { # keystore alias storepass
  STOREPASS="$3" keytool -list -v -keystore "$1" -alias "$2" -storepass:env STOREPASS 2>/dev/null \
    | sed -n 's/^[[:space:]]*SHA256: //p' | head -1 | tr -d ':' | tr 'A-F' 'a-f'
}

OP_EXISTING_TITLES=""
OP_PREFLIGHT_DONE=0

op_item_title() { # prefix
  printf 'F-Droid Signing Key - %s' "$1"
}

op_preflight() { # required:0|1
  local required="${1:-0}" accts titles
  [[ "$OP_PREFLIGHT_DONE" -eq 1 ]] && return 0
  if ! command -v op >/dev/null 2>&1; then
    if [[ "$required" -eq 1 ]]; then
      die "1Password CLI (op) is not installed"
    fi
    echo "Warning: 1Password CLI (op) not found; run 'scripts/app-key.sh backup-1password <repo>' later." >&2
    return 1
  fi

  accts="$(op account list --format json </dev/null 2>/dev/null || true)"
  if ! python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if isinstance(d, list) and len(d) > 0 else 1)' <<<"$accts" 2>/dev/null; then
    local msg="1Password CLI sees no accounts in this terminal. Check: (1) 1Password -> Settings -> Developer -> Integrate with 1Password CLI is ON, and (2) macOS System Settings -> Privacy & Security -> Files & Folders -> allow this terminal app to access 1Password (or run from a terminal that already has access)."
    if [[ "$required" -eq 1 ]]; then
      die "$msg"
    fi
    echo "Warning: $msg" >&2
    return 1
  fi

  if ! titles="$(op item list --vault "$OP_VAULT" --format json </dev/null | python3 -c 'import json,sys
for item in json.load(sys.stdin):
    t = item.get("title")
    if t:
        print(t)')" ; then
    local msg="failed to list items in 1Password vault '$OP_VAULT' (unlock 1Password / approve Touch ID and retry)"
    if [[ "$required" -eq 1 ]]; then
      die "$msg"
    fi
    echo "Warning: $msg" >&2
    return 1
  fi

  OP_EXISTING_TITLES="$titles"
  OP_PREFLIGHT_DONE=1
  return 0
}

# op_backup <prefix> <keystore-file> <alias> <storepass> <keypass> <cert-sha256> <required:0|1>
op_backup() {
  local prefix="$1" ks="$2" alias="$3" sp="$4" kp="$5" fp="$6" required="${7:-0}"
  local title p12_name b64
  if ! op_preflight "$required"; then
    return 1
  fi

  title="$(op_item_title "$prefix")"
  if [[ -n "$OP_EXISTING_TITLES" ]] && grep -Fxq -- "$title" <<<"$OP_EXISTING_TITLES"; then
    echo "1Password ($OP_VAULT): '$title' already exists (skipping)."
    return 0
  fi

  p12_name="$(tr '/:' '__' <<<"$prefix").p12"
  b64="$(base64 -i "$ks" | tr -d '\n')"

  if OP_TITLE="$title" OP_REPO="$prefix" OP_ALIAS="$alias" OP_FP="$fp" \
     OP_SP="$sp" OP_KP="$kp" OP_B64="$b64" python3 - <<'PY' \
       | op item create --vault "$OP_VAULT" --tags "$SERVICE" "${p12_name}[file]=${ks}" - >/dev/null
import json, os

item = {
    "title": os.environ["OP_TITLE"],
    "category": "SECURE_NOTE",
    "tags": ["fdroid-signing"],
    "fields": [
        {
            "id": "notesPlain",
            "type": "STRING",
            "purpose": "NOTES",
            "label": "notesPlain",
            "value": (
                f"Android release signing key for {os.environ['OP_REPO']}.\n"
                f"Certificate SHA-256: {os.environ['OP_FP']}\n"
                "Backed up by StoneHub/fdroid scripts/app-key.sh."
            ),
        },
        {"id": "repo", "label": "repo", "type": "STRING", "value": os.environ["OP_REPO"]},
        {"id": "alias", "label": "alias", "type": "STRING", "value": os.environ["OP_ALIAS"]},
        {"id": "cert_sha256", "label": "cert_sha256", "type": "STRING", "value": os.environ["OP_FP"]},
        {"id": "storepass", "label": "storepass", "type": "CONCEALED", "value": os.environ["OP_SP"]},
        {"id": "keypass", "label": "keypass", "type": "CONCEALED", "value": os.environ["OP_KP"]},
        {"id": "keystore_base64", "label": "keystore_base64", "type": "CONCEALED", "value": os.environ["OP_B64"]},
    ],
}
print(json.dumps(item))
PY
  then
    OP_EXISTING_TITLES="${OP_EXISTING_TITLES:+${OP_EXISTING_TITLES}$'\n'}${title}"
    echo "Backed up to 1Password (vault '$OP_VAULT', item '$title', attachment '$p12_name')."
  else
    if [[ "$required" -eq 1 ]]; then
      die "failed to back up $prefix to 1Password vault '$OP_VAULT'"
    fi
    echo "Warning: 1Password backup failed for $prefix; run 'scripts/app-key.sh backup-1password $prefix' later." >&2
    return 1
  fi
}

# Discover every prefix that has a :keystore item in the Keychain service.
discover_keychain_prefixes() {
  python3 - "$REPO_ROOT" "$SERVICE" <<'PY'
import re, subprocess, sys
from pathlib import Path

repo_root = Path(sys.argv[1])
service = sys.argv[2]
prefixes: set[str] = set()

# 1. Inspect login Keychain attributes (no -d flag, so no secret values are ever read).
proc = subprocess.run(["security", "dump-keychain"], capture_output=True, text=True)
if proc.returncode == 0:
    cur_svce = None
    cur_acct = None
    for line in proc.stdout.splitlines():
        if line.startswith("keychain:"):
            if cur_svce == service and cur_acct and cur_acct.endswith(":keystore"):
                prefixes.add(cur_acct[:-len(":keystore")])
            cur_svce = None
            cur_acct = None
            continue
        m_s = re.search(r'"svce"<blob>="([^"]+)"', line)
        if m_s:
            cur_svce = m_s.group(1)
        m_a = re.search(r'"acct"<blob>="([^"]+)"', line)
        if m_a:
            cur_acct = m_a.group(1)
    if cur_svce == service and cur_acct and cur_acct.endswith(":keystore"):
        prefixes.add(cur_acct[:-len(":keystore")])

# 2. Also include known hub entries in case dump-keychain omitted any.
candidates = {"index:StoneHub/fdroid"}
for yml in (repo_root / "apps.yml", repo_root / "pending-apps.yml"):
    if yml.is_file():
        for m in re.finditer(r"^\s*repo:\s*([^\s#]+)", yml.read_text(), re.M):
            candidates.add(m.group(1).strip())

for c in candidates:
    if c in prefixes:
        continue
    chk = subprocess.run(
        ["security", "find-generic-password", "-s", service, "-a", f"{c}:keystore"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if chk.returncode == 0:
        prefixes.add(c)

for p in sorted(prefixes):
    print(p)
PY
}

backup_from_keychain() { # prefix
  local prefix="$1" tmp ks sp kp alias fp rc=0
  tmp="$(mktemp -d)"; chmod 700 "$tmp"
  ks="$tmp/k.p12"
  (umask 077; kc_get "$prefix:keystore" | base64 -D > "$ks") || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    sp="$(kc_get "$prefix:storepass")" || rc=$?
  fi
  if [[ "$rc" -eq 0 ]]; then
    kp="$(kc_get "$prefix:keypass")" || rc=$?
  fi
  if [[ "$rc" -eq 0 ]]; then
    alias="$(kc_get "$prefix:alias")" || rc=$?
  fi
  if [[ "$rc" -eq 0 ]]; then
    fp="$(cert_sha256 "$ks" "$alias" "$sp")" || rc=$?
  fi
  if [[ "$rc" -eq 0 ]]; then
    op_backup "$prefix" "$ks" "$alias" "$sp" "$kp" "$fp" 0 || rc=$?
  fi
  rm -f "$ks"; rmdir "$tmp" 2>/dev/null || true
  [[ "$rc" -eq 0 ]] || die "failed to back up $prefix to 1Password vault '$OP_VAULT'"
}

# store <prefix> <secret-repo> <secret-name-prefix> <keystore> <alias> <storepass> <keypass> <cert-sha256>
store() {
  local prefix="$1" repo="$2" np="$3" ks="$4" alias="$5" sp="$6" kp="$7" fp="$8" b64
  b64="$(base64 -i "$ks" | tr -d '\n')"
  kc_set "$prefix:keystore" "$b64"
  kc_set "$prefix:storepass" "$sp"
  kc_set "$prefix:keypass" "$kp"
  kc_set "$prefix:alias" "$alias"
  printf '%s' "$b64"   | gh secret set "${np}KEYSTORE_BASE64"   -R "$repo" >/dev/null
  printf '%s' "$sp"    | gh secret set "${np}KEYSTORE_PASSWORD" -R "$repo" >/dev/null
  printf '%s' "$alias" | gh secret set "${np}KEY_ALIAS"         -R "$repo" >/dev/null
  printf '%s' "$kp"    | gh secret set "${np}KEY_PASSWORD"      -R "$repo" >/dev/null
  echo "Stored in the Keychain (service $SERVICE, accounts $prefix:*)."
  echo "Set ${np}KEYSTORE_BASE64, ${np}KEYSTORE_PASSWORD, ${np}KEY_ALIAS and ${np}KEY_PASSWORD on $repo."
  if [[ "$OP_ENABLED" -eq 1 ]]; then
    op_backup "$prefix" "$ks" "$alias" "$sp" "$kp" "$fp" 0 || true
  fi
}

generate() { # prefix repo name-prefix alias dname
  local prefix="$1" repo="$2" np="$3" alias="$4" dname="$5" tmp pass fp
  kc_exists "$prefix:keystore" && die "$prefix already has a key in the Keychain; refusing to replace it"
  tmp="$(mktemp -d)"; chmod 700 "$tmp"
  pass="$(random_password)"
  STOREPASS="$pass" keytool -genkeypair -keystore "$tmp/k" -storetype PKCS12 -alias "$alias" \
    -keyalg RSA -keysize 4096 -validity 10000 -dname "$dname" \
    -storepass:env STOREPASS -keypass:env STOREPASS >/dev/null 2>&1 || { rm -rf "$tmp"; die "keytool failed"; }
  fp="$(cert_sha256 "$tmp/k" "$alias" "$pass")"
  # PKCS12 uses one password for the store and the key.
  store "$prefix" "$repo" "$np" "$tmp/k" "$alias" "$pass" "$pass" "$fp"
  rm -f "$tmp/k"; rmdir "$tmp"
  echo "cert-sha256: $fp"
}

prop() { # file key
  sed -n "s/^[[:space:]]*$2[[:space:]]*[=:][[:space:]]*//p" "$1" | tail -1 | sed 's/[[:space:]]*$//'
}

cmd="${1:-}"
[[ -n "$cmd" ]] || { sed -n '2,32p' "$0"; exit 2; }
shift

case "$cmd" in
  new)
    repo="${1:-}"; [[ "$repo" == */* ]] || { sed -n '2,32p' "$0"; exit 2; }
    shift
    cn="${repo#*/}"
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --cn) cn="${2:?--cn needs a value}"; shift 2 ;;
        --vault) OP_VAULT="${2:?--vault needs a value}"; shift 2 ;;
        --no-1password) OP_ENABLED=0; shift ;;
        *) die "unknown option for new: $1" ;;
      esac
    done
    [[ "$cn" != *,* && "$cn" != *=* ]] || die "--cn may not contain , or ="
    generate "$repo" "$repo" "ANDROID_" "release" "CN=$cn, O=StoneHub"
    ;;
  import)
    repo="${1:-}"; props="${2:-}"
    [[ "$repo" == */* && -n "$props" ]] || { sed -n '2,32p' "$0"; exit 2; }
    shift 2
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --vault) OP_VAULT="${2:?--vault needs a value}"; shift 2 ;;
        --no-1password) OP_ENABLED=0; shift ;;
        *) die "unknown option for import: $1" ;;
      esac
    done
    [[ -f "$props" ]] || die "no such file: $props"
    kc_exists "$repo:keystore" && die "$repo already has a key in the Keychain; refusing to replace it"
    ks="$(prop "$props" storeFile)"; alias="$(prop "$props" keyAlias)"
    sp="$(prop "$props" storePassword)"; kp="$(prop "$props" keyPassword)"
    [[ -n "$ks" && -n "$alias" && -n "$sp" ]] || die "$props needs storeFile, keyAlias and storePassword"
    [[ "$ks" = /* ]] || ks="$(cd "$(dirname "$props")" && pwd)/$ks"
    [[ -f "$ks" ]] || die "keystore not found: $ks"
    kp="${kp:-$sp}"
    fp="$(cert_sha256 "$ks" "$alias" "$sp")"
    [[ -n "$fp" ]] || die "keytool could not open $ks with alias $alias and that password"
    store "$repo" "$repo" "ANDROID_" "$ks" "$alias" "$sp" "$kp" "$fp"
    echo "cert-sha256: $fp"
    ;;
  index-new)
    repo="${1:-}"; [[ "$repo" == */* ]] || { sed -n '2,32p' "$0"; exit 2; }
    shift
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --vault) OP_VAULT="${2:?--vault needs a value}"; shift 2 ;;
        --no-1password) OP_ENABLED=0; shift ;;
        *) die "unknown option for index-new: $1" ;;
      esac
    done
    generate "index:$repo" "$repo" "FDROID_" "repokey" "CN=Monroe Stone F-Droid repo, O=StoneHub"
    echo "The F-Droid repo fingerprint is that cert-sha256 in upper case."
    ;;
  push)
    repo="${1:-}"; [[ "$repo" == */* ]] || { sed -n '2,32p' "$0"; exit 2; }
    target="${repo#index:}"; np="ANDROID_"; [[ "$repo" == index:* ]] && np="FDROID_"
    sp="$(kc_get "$repo:storepass")"; kp="$(kc_get "$repo:keypass")"; alias="$(kc_get "$repo:alias")"
    printf '%s' "$(kc_get "$repo:keystore")" | gh secret set "${np}KEYSTORE_BASE64" -R "$target" >/dev/null
    printf '%s' "$sp"    | gh secret set "${np}KEYSTORE_PASSWORD" -R "$target" >/dev/null
    printf '%s' "$alias" | gh secret set "${np}KEY_ALIAS"         -R "$target" >/dev/null
    printf '%s' "$kp"    | gh secret set "${np}KEY_PASSWORD"      -R "$target" >/dev/null
    echo "Set ${np}* secrets on $target from the Keychain."
    ;;
  fingerprint)
    repo="${1:-}"; [[ "$repo" == */* ]] || { sed -n '2,32p' "$0"; exit 2; }
    tmp="$(mktemp -d)"; chmod 700 "$tmp"
    kc_get "$repo:keystore" | base64 -D > "$tmp/k"
    cert_sha256 "$tmp/k" "$(kc_get "$repo:alias")" "$(kc_get "$repo:storepass")"
    rm -rf "$tmp"
    ;;
  export)
    repo="${1:-}"; dir="${2:-}"
    [[ "$repo" == */* && -n "$dir" ]] || { sed -n '2,32p' "$0"; exit 2; }
    mkdir -p "$dir"
    out="$dir/$(tr '/:' '__' <<<"$repo").p12"
    (umask 077; kc_get "$repo:keystore" | base64 -D > "$out")
    echo "Wrote $out (alias $(kc_get "$repo:alias")); its password is in the Keychain item $SERVICE/$repo:storepass."
    ;;
  backup-1password)
    command -v op >/dev/null 2>&1 || die "1Password CLI (op) is not installed"
    all=0
    repo=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --all) all=1; shift ;;
        --vault) OP_VAULT="${2:?--vault needs a value}"; shift 2 ;;
        */*) repo="$1"; shift ;;
        *) die "unknown argument for backup-1password: $1" ;;
      esac
    done
    op_preflight 1
    if [[ "$all" -eq 1 ]]; then
      prefixes="$(discover_keychain_prefixes)"
      [[ -n "$prefixes" ]] || die "no $SERVICE keys found in Keychain"
      while IFS= read -r p <&3; do
        [[ -n "$p" ]] || continue
        backup_from_keychain "$p"
      done 3<<<"$prefixes"
    else
      [[ "$repo" == */* ]] || { sed -n '2,32p' "$0"; exit 2; }
      backup_from_keychain "$repo"
    fi
    ;;
  *)
    die "unknown command $cmd"
    ;;
esac
