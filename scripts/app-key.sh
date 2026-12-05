#!/usr/bin/env bash
# Per-app signing keys for Monroe's Android apps. Each key is stored in the
# macOS Keychain and copied to the app repo's GitHub Actions secrets. The script
# never prints a password or key, only certificate fingerprints.
#
# Agents may run (they only write to the Keychain, never read it):
#   scripts/app-key.sh new <owner/repo> [--cn "App Name"]
#       Generate a keystore, store it in the Keychain, set the repo's secrets.
#   scripts/app-key.sh import <owner/repo> <release-signing.properties>
#       Store an existing key described by a properties file with storeFile,
#       storePassword, keyAlias and keyPassword (storeFile relative to the
#       file's folder), then set the repo's secrets.
#   scripts/app-key.sh index-new <owner/repo>
#       Generate the F-Droid repo index key (alias "repokey") and set the
#       FDROID_KEYSTORE_* secrets on <owner/repo> (the hub, StoneHub/fdroid).
#
# Monroe only (they read the Keychain, which agents are not allowed to do):
#   scripts/app-key.sh push <owner/repo>          Copy the Keychain key to the repo secrets again.
#   scripts/app-key.sh fingerprint <owner/repo>   Print the cert SHA-256 from the Keychain copy.
#   scripts/app-key.sh export <owner/repo> <dir>  Write the keystore to <dir> (for a backup).
#   Use "index:<owner/repo>" as the repo for the index key.
#
# Keychain layout: service "fdroid-signing", account "<owner/repo>:<field>",
# fields keystore (base64 PKCS12), storepass, keypass, alias. The index key's
# accounts start with "index:<owner/repo>".
set -euo pipefail

SERVICE="fdroid-signing"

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

# store <prefix> <secret-repo> <secret-name-prefix> <keystore> <alias> <storepass> <keypass>
store() {
  local prefix="$1" repo="$2" np="$3" ks="$4" alias="$5" sp="$6" kp="$7" b64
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
  store "$prefix" "$repo" "$np" "$tmp/k" "$alias" "$pass" "$pass"
  rm -f "$tmp/k"; rmdir "$tmp"
  echo "cert-sha256: $fp"
}

prop() { # file key
  sed -n "s/^[[:space:]]*$2[[:space:]]*[=:][[:space:]]*//p" "$1" | tail -1 | sed 's/[[:space:]]*$//'
}

cmd="${1:-}"; repo="${2:-}"
[[ -n "$cmd" && "$repo" == */* ]] || { sed -n '2,27p' "$0"; exit 2; }

case "$cmd" in
  new)
    cn="${repo#*/}"
    if [[ "${3:-}" == "--cn" ]]; then cn="${4:?--cn needs a value}"; fi
    [[ "$cn" != *,* && "$cn" != *=* ]] || die "--cn may not contain , or ="
    generate "$repo" "$repo" "ANDROID_" "release" "CN=$cn, O=StoneHub"
    ;;
  import)
    props="${3:?properties file}"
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
    store "$repo" "$repo" "ANDROID_" "$ks" "$alias" "$sp" "$kp"
    echo "cert-sha256: $fp"
    ;;
  index-new)
    generate "index:$repo" "$repo" "FDROID_" "repokey" "CN=Monroe Stone F-Droid repo, O=StoneHub"
    echo "The F-Droid repo fingerprint is that cert-sha256 in upper case."
    ;;
  push)
    target="${repo#index:}"; np="ANDROID_"; [[ "$repo" == index:* ]] && np="FDROID_"
    tmp="$(mktemp -d)"; chmod 700 "$tmp"
    kc_get "$repo:keystore" | base64 -D > "$tmp/k"
    sp="$(kc_get "$repo:storepass")"; kp="$(kc_get "$repo:keypass")"; alias="$(kc_get "$repo:alias")"
    printf '%s' "$(kc_get "$repo:keystore")" | gh secret set "${np}KEYSTORE_BASE64" -R "$target" >/dev/null
    printf '%s' "$sp"    | gh secret set "${np}KEYSTORE_PASSWORD" -R "$target" >/dev/null
    printf '%s' "$alias" | gh secret set "${np}KEY_ALIAS"         -R "$target" >/dev/null
    printf '%s' "$kp"    | gh secret set "${np}KEY_PASSWORD"      -R "$target" >/dev/null
    rm -rf "$tmp"
    echo "Set ${np}* secrets on $target from the Keychain."
    ;;
  fingerprint)
    tmp="$(mktemp -d)"; chmod 700 "$tmp"
    kc_get "$repo:keystore" | base64 -D > "$tmp/k"
    cert_sha256 "$tmp/k" "$(kc_get "$repo:alias")" "$(kc_get "$repo:storepass")"
    rm -rf "$tmp"
    ;;
  export)
    dir="${3:?output directory}"; mkdir -p "$dir"
    out="$dir/$(tr '/:' '__' <<<"$repo").p12"
    (umask 077; kc_get "$repo:keystore" | base64 -D > "$out")
    echo "Wrote $out (alias $(kc_get "$repo:alias")); its password is in the Keychain item $SERVICE/$repo:storepass."
    ;;
  *)
    die "unknown command $cmd"
    ;;
esac
