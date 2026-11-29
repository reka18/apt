#!/bin/sh
# Add .deb packages to reka18's apt repository and re-sign its index.
#
#   scripts/publish.sh [--check] PACKAGE.deb...
#
# The repository is a "flat" apt repository held in one GitHub release
# (REKA18_APT_RELEASE, default `stable`, on REKA18_APT_REPO, default
# reka18/apt): the packages and the index (Packages, Packages.gz, Release,
# InRelease, Release.gpg) are its assets, side by side. Users point apt at
#
#   https://github.com/reka18/apt/releases/download/stable ./
#
# Nothing goes into git. This downloads the current Packages, adds a stanza
# for each new package, keeps each package's newest KEEP versions (default
# 10) on every architecture, writes and signs Release, then uploads the new
# packages, then the index, and only then deletes the pruned packages.
#
# The key is REKA18_APT_KEY (a key ID or fingerprint), default the
# fingerprint in KEY_FINGERPRINT. The key's public half is reka18-apt.asc.
# --check checks gh, gpg and the key, and signs a test message, so a wrong
# or missing passphrase shows up then (gpg-agent then remembers it for a
# while). Run it before a release goes public, then exits.
#
# Only one publish runs at a time: each takes a lock by uploading a
# `publish.lock` asset, which GitHub refuses while one exists, and deletes
# it when done. Another publish waits up to ten minutes for it.
#
# A package already published is left alone when it's identical (same
# SHA256), and refused when it isn't: a published version never changes.
# When nothing is new, nothing is uploaded.
#
# Versions are ordered with sort -V, which matches Debian's order for plain
# X.Y.Z-N versions (it doesn't know '~').
set -eu

die() { printf 'publish: error: %s\n' "$*" >&2; exit 1; }
say() { printf 'publish: %s\n' "$*" >&2; }

root=$(cd "$(dirname "$0")/.." && pwd)

repo=${REKA18_APT_REPO:-reka18/apt}
rel=${REKA18_APT_RELEASE:-stable}
archs="amd64 arm64"
keep=${KEEP:-10}
case "$keep" in ''|*[!0-9]*|0) die "KEEP must be a positive number" ;; esac

key=${REKA18_APT_KEY:-}
if [ -z "$key" ]; then
    [ -f "$root/KEY_FINGERPRINT" ] || die "no KEY_FINGERPRINT file and no REKA18_APT_KEY"
    key=$(tr -d ' \n' < "$root/KEY_FINGERPRINT")
fi

command -v gh >/dev/null || die "gh not found"
command -v gpg >/dev/null || die "gpg not found (brew install gnupg)"
gpg --batch --list-secret-keys "$key" >/dev/null 2>&1 \
    || die "no secret key $key in this keyring"
[ -f "$root/reka18-apt.asc" ] || die "no reka18-apt.asc (the public key users install)"
pub=$(gpg --batch --with-colons --import-options show-only --import "$root/reka18-apt.asc" 2>/dev/null \
    | awk -F: '$1=="fpr"{print $10; exit}')
want=$(gpg --batch --with-colons --list-secret-keys "$key" | awk -F: '$1=="fpr"{print $10; exit}')
[ "$pub" = "$want" ] || die "reka18-apt.asc is $pub, but the signing key is $want"
gh repo view "$repo" --json name >/dev/null 2>&1 || die "gh cannot see $repo"

# A real signature, so a wrong passphrase is found now, not after signing
# the index.
printf 'publish.sh check\n' | gpg --batch --yes --local-user "$want" --clearsign 2>/dev/null \
    | gpg --batch --verify 2>/dev/null \
    || die "cannot sign with key $want (wrong passphrase? export GPG_TTY=\$(tty) first)"

if [ "${1:-}" = "--check" ]; then
    say "gh, gpg and key $want ok; a test signature worked"
    exit 0
fi
[ $# -gt 0 ] || die "usage: scripts/publish.sh [--check] PACKAGE.deb..."

sha256() { shasum -a 256 "$1" | awk '{print $1}'; }
md5of() { md5 -q "$1" 2>/dev/null || md5sum "$1" | awk '{print $1}'; }

# The control file of a .deb: an ar archive holding control.tar.{xz,gz}.
control_of() {
    members=$(ar -t "$1") || die "$1: not a .deb"
    case "$members" in
        *control.tar.xz*) ar -p "$1" control.tar.xz | tar -xJOf - ./control ;;
        *control.tar.gz*) ar -p "$1" control.tar.gz | tar -xzOf - ./control ;;
        *) die "$1: no control.tar.xz or control.tar.gz" ;;
    esac
}
field() { printf '%s\n' "$2" | awk -v f="$1" -F': ' '$1==f{print $2; exit}'; }

work=$(mktemp -d)
locked=""
unlock() {
    [ -z "$locked" ] || gh release delete-asset "$rel" publish.lock --repo "$repo" --yes >/dev/null 2>&1 \
        || say "could not delete publish.lock; delete it from release $rel by hand"
    locked=""
}
trap 'unlock; rm -rf "$work"' EXIT
trap 'exit 1' INT TERM

# ---------------------------------------------------------------- current index

if ! gh release view "$rel" --repo "$repo" --json tagName >/dev/null 2>&1; then
    say "creating release $rel on $repo"
    gh release create "$rel" --repo "$repo" --title "apt repository" --latest=false \
        --notes "reka18's apt repository. Don't download from here by hand: see the README." >/dev/null \
        || die "cannot create release $rel"
fi
printf '%s %s %s\n' "$(hostname -s)" "$$" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" > "$work/publish.lock"
tries=0
until gh release upload "$rel" --repo "$repo" "$work/publish.lock" >/dev/null 2>&1; do
    gh release view "$rel" --repo "$repo" --json assets --jq '.assets[].name' | grep -qx publish.lock \
        || die "cannot upload publish.lock to $rel"
    tries=$((tries + 1))
    [ "$tries" -le 60 ] || die "another publish has held the lock for ten minutes; if none is running, delete it: gh release delete-asset $rel publish.lock --repo $repo"
    [ "$tries" -gt 1 ] || say "waiting for another publish to finish"
    sleep 10
done
locked=1

gh release view "$rel" --repo "$repo" --json assets --jq '.assets[].name' > "$work/assets" \
    || die "cannot list $rel's assets"

# One stanza per paragraph; stanzas/<file name> holds each.
mkdir "$work/stanzas"
if grep -qx Packages "$work/assets"; then
    gh release download "$rel" --repo "$repo" --pattern Packages --dir "$work/old" >/dev/null \
        || die "cannot download $rel's Packages"
    awk -v d="$work/stanzas" '
        /^$/ { if (name != "") close(d "/" name); name = ""; buf = ""; next }
        /^Filename: / { name = substr($0, 11); sub(/^\.\//, "", name)
                        printf "%s", buf > (d "/" name); buf = "" }
        { if (name == "") buf = buf $0 "\n"; else print > (d "/" name) }
    ' "$work/old/Packages"
fi

# ---------------------------------------------------------------- add

mkdir "$work/up"
added=0
for deb in "$@"; do
    [ -f "$deb" ] || die "$deb: no such file"
    ctl=$(control_of "$deb")
    pkg=$(field Package "$ctl")
    ver=$(field Version "$ctl")
    arch=$(field Architecture "$ctl")
    [ -n "$pkg" ] && [ -n "$ver" ] && [ -n "$arch" ] || die "$deb: control lacks Package, Version or Architecture"
    case " $archs " in *" $arch "*) ;; *) die "$deb: architecture $arch isn't one of: $archs" ;; esac
    name="${pkg}_${ver}_${arch}.deb"
    # GitHub renames assets with other characters, which would break Filename.
    case "$name" in *[!A-Za-z0-9._-]*) die "$name: GitHub would rename this asset" ;; esac
    if [ -f "$work/stanzas/$name" ]; then
        old=$(awk -F': ' '$1=="SHA256"{print $2}' "$work/stanzas/$name")
        [ "$old" = "$(sha256 "$deb")" ] \
            || die "$name is already published with different contents; bump the version"
        say "$name already published"
        continue
    fi
    cp "$deb" "$work/up/$name"
    {
        printf '%s\n' "$ctl" | sed -e '/^$/d' -e '/^Depends: *$/d'
        printf 'Filename: ./%s\n' "$name"
        printf 'Size: %s\n' "$(wc -c < "$deb" | tr -d ' ')"
        printf 'MD5sum: %s\n' "$(md5of "$deb")"
        printf 'SHA1: %s\n' "$(shasum -a 1 "$deb" | awk '{print $1}')"
        printf 'SHA256: %s\n' "$(sha256 "$deb")"
    } > "$work/stanzas/$name"
    added=$((added + 1))
    say "adding $name"
done

if [ "$added" -eq 0 ] && grep -qx InRelease "$work/assets"; then
    say "nothing new; the repository is unchanged"
    exit 0
fi

# ---------------------------------------------------------------- prune

# Keep each package's newest $keep versions, every architecture of each.
: > "$work/prune"
for pkg in $(ls "$work/stanzas" | sed 's/_.*//' | sort -u); do
    ls "$work/stanzas" | awk -F_ -v p="$pkg" '$1 == p { print $2 }' | sort -u | sort -V \
        | awk -v k="$keep" '{ v[NR] = $0 } END { for (i = 1; i <= NR - k; i++) print v[i] }' \
        | while read -r ver; do
            for f in "$work/stanzas/${pkg}_${ver}"_*.deb; do
                n=${f##*/}
                rm -f "$f" "$work/up/$n"
                printf '%s\n' "$n" >> "$work/prune"
                say "removing $n (only the newest $keep versions are kept)"
            done
        done
done

# ---------------------------------------------------------------- index

idx="$work/index"
mkdir "$idx"
: > "$idx/Packages"
for f in $(ls "$work/stanzas" | LC_ALL=C sort); do
    cat "$work/stanzas/$f" >> "$idx/Packages"
    printf '\n' >> "$idx/Packages"
done
gzip -9nc "$idx/Packages" > "$idx/Packages.gz"

{
    printf 'Origin: reka18\n'
    printf 'Label: reka18\n'
    printf 'Suite: %s\n' "$rel"
    printf 'Date: %s\n' "$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S UTC')"
    printf 'Architectures: %s\n' "$archs"
    printf 'Description: Packages for reka18'"'"'s projects\n'
    for algo in MD5Sum SHA1 SHA256; do
        printf '%s:\n' "$algo"
        for f in Packages Packages.gz; do
            case $algo in
                MD5Sum) h=$(md5of "$idx/$f") ;;
                SHA1) h=$(shasum -a 1 "$idx/$f" | awk '{print $1}') ;;
                SHA256) h=$(sha256 "$idx/$f") ;;
            esac
            printf ' %s %s %s\n' "$h" "$(wc -c < "$idx/$f" | tr -d ' ')" "$f"
        done
    done
} > "$idx/Release"

gpg --batch --yes --local-user "$want" --digest-algo SHA512 --clearsign -o "$idx/InRelease" "$idx/Release"
gpg --batch --yes --local-user "$want" --digest-algo SHA512 -abs -o "$idx/Release.gpg" "$idx/Release"
gpg --batch --verify "$idx/Release.gpg" "$idx/Release" 2>/dev/null || die "Release.gpg doesn't verify"
gpg --batch --verify "$idx/InRelease" 2>/dev/null || die "InRelease doesn't verify"
say "index signed with $want"

# ---------------------------------------------------------------- upload

# Packages first, so the index never names a file that isn't there yet;
# InRelease last. A client that updates in between sees a hash mismatch and
# succeeds on its next update.
set -- "$work/up"/*.deb
if [ -f "$1" ]; then
    gh release upload "$rel" --repo "$repo" "$@" >/dev/null || die "cannot upload the packages"
fi
gh release upload "$rel" --repo "$repo" --clobber \
    "$idx/Packages" "$idx/Packages.gz" "$idx/Release" "$idx/Release.gpg" "$idx/InRelease" >/dev/null \
    || die "cannot upload the index"
while read -r n; do
    grep -qx "$n" "$work/assets" || continue
    gh release delete-asset "$rel" "$n" --repo "$repo" --yes >/dev/null || die "cannot delete $n"
done < "$work/prune"
say "published to https://github.com/$repo/releases/tag/$rel"
