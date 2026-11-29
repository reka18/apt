#!/bin/sh
# Add .deb packages to this apt repository and re-sign its index.
#
#   scripts/publish.sh [--check] PACKAGE.deb...
#
# Each .deb is copied to pool/main/<letter>/<package>/, then every
# dists/stable/main/binary-<arch>/Packages file is rebuilt from the whole
# pool, and dists/stable/Release is rewritten and signed, as InRelease
# (clearsigned) and Release.gpg (detached), with the repository's key.
#
# The key is REKA18_APT_KEY (a key ID or fingerprint), default the
# fingerprint in KEY_FINGERPRINT. The key's public half is reka18-apt.asc.
# --check only checks gpg and the key, then exits.
#
# A package already in the pool is left alone when it's identical, and
# refused when it isn't: a published version never changes. When nothing
# is new, the index isn't touched.
#
# Only each package's newest KEEP versions (default 10) stay in the pool;
# older ones are removed when a new one is added. Versions are ordered with
# sort -V, which matches Debian's order for plain X.Y.Z-N versions (it
# doesn't know '~').
#
# Nothing here commits or pushes. The caller (a project's ship-release.sh)
# commits the result as a signed commit and pushes it.
set -eu

die() { printf 'publish: error: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*" >&2; }

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

archs="amd64 arm64"
suite=stable
component=main
keep=${KEEP:-10}
case "$keep" in ''|*[!0-9]*|0) echo "publish: error: KEEP must be a positive number" >&2; exit 1 ;; esac

key=${REKA18_APT_KEY:-}
if [ -z "$key" ]; then
    [ -f KEY_FINGERPRINT ] || die "no KEY_FINGERPRINT file and no REKA18_APT_KEY"
    key=$(tr -d ' \n' < KEY_FINGERPRINT)
fi

command -v gpg >/dev/null || die "gpg not found (brew install gnupg)"
gpg --batch --list-secret-keys "$key" >/dev/null 2>&1 \
    || die "no secret key $key in this keyring"
[ -f reka18-apt.asc ] || die "no reka18-apt.asc (the public key users install)"
pub=$(gpg --batch --with-colons --import-options show-only --import reka18-apt.asc 2>/dev/null \
    | awk -F: '$1=="fpr"{print $10; exit}')
want=$(gpg --batch --with-colons --list-secret-keys "$key" | awk -F: '$1=="fpr"{print $10; exit}')
[ "$pub" = "$want" ] || die "reka18-apt.asc is $pub, but the signing key is $want"

if [ "${1:-}" = "--check" ]; then
    say "publish: gpg and key $want ok"
    exit 0
fi
[ $# -gt 0 ] || die "usage: scripts/publish.sh [--check] PACKAGE.deb..."

sha256() { shasum -a 256 "$1" | awk '{print $1}'; }

# The control file of a .deb: an ar archive holding control.tar.{xz,gz,zst}.
control_of() {
    members=$(ar -t "$1") || die "$1: not a .deb"
    case "$members" in
        *control.tar.xz*) ar -p "$1" control.tar.xz | tar -xJOf - ./control ;;
        *control.tar.gz*) ar -p "$1" control.tar.gz | tar -xzOf - ./control ;;
        *) die "$1: no control.tar.xz or control.tar.gz" ;;
    esac
}
field() { printf '%s\n' "$2" | awk -v f="$1" -F': ' '$1==f{print $2; exit}'; }

# ---------------------------------------------------------------- add

added=0
for deb in "$@"; do
    [ -f "$deb" ] || die "$deb: no such file"
    ctl=$(control_of "$deb")
    pkg=$(field Package "$ctl")
    ver=$(field Version "$ctl")
    arch=$(field Architecture "$ctl")
    [ -n "$pkg" ] && [ -n "$ver" ] && [ -n "$arch" ] || die "$deb: control lacks Package, Version or Architecture"
    case " $archs " in *" $arch "*) ;; *) die "$deb: architecture $arch isn't one of: $archs" ;; esac
    case "$pkg" in *[!a-z0-9.+-]*|"") die "$deb: bad package name $pkg" ;; esac
    dir="pool/${component}/$(printf %.1s "$pkg")/${pkg}"
    dest="${dir}/${pkg}_${ver}_${arch}.deb"
    if [ -f "$dest" ]; then
        [ "$(sha256 "$dest")" = "$(sha256 "$deb")" ] \
            || die "$dest is already published with different contents; bump the version"
        say "publish: $dest already published"
        continue
    fi
    mkdir -p "$dir"
    cp "$deb" "$dest"
    added=$((added + 1))
    say "publish: added $dest"
done

# ---------------------------------------------------------------- prune

# Keep each package's newest $keep versions, every architecture of each.
pruned=0
for dir in pool/"$component"/*/*/; do
    [ -d "$dir" ] || continue
    pkg=$(basename "$dir")
    old=$(find "$dir" -name "${pkg}_*_*.deb" | sed -e 's|.*/||' -e "s|^${pkg}_||" -e 's|_[^_]*\.deb$||' \
        | sort -u | sort -V | awk -v k="$keep" '{v[NR]=$0} END {for (i = 1; i <= NR - k; i++) print v[i]}')
    for ver in $old; do
        for f in "$dir${pkg}_${ver}"_*.deb; do
            rm -f "$f"
            pruned=$((pruned + 1))
            say "publish: removed $f (only the newest $keep versions are kept)"
        done
    done
done

# Re-signing an unchanged index would only change its date.
if [ "$added" -eq 0 ] && [ "$pruned" -eq 0 ] && [ -f "dists/${suite}/InRelease" ]; then
    say "publish: nothing new; the index is unchanged"
    exit 0
fi

# ---------------------------------------------------------------- index

dists="dists/${suite}"
for arch in $archs; do
    out="${dists}/${component}/binary-${arch}"
    mkdir -p "$out"
    : > "${out}/Packages"
    find pool -name "*_${arch}.deb" | LC_ALL=C sort | while read -r deb; do
        control_of "$deb" | sed -e '/^$/d' -e '/^Depends: *$/d'
        printf 'Filename: %s\n' "$deb"
        printf 'Size: %s\n' "$(wc -c < "$deb" | tr -d ' ')"
        printf 'MD5sum: %s\n' "$(md5 -q "$deb" 2>/dev/null || md5sum "$deb" | awk '{print $1}')"
        printf 'SHA1: %s\n' "$(shasum -a 1 "$deb" | awk '{print $1}')"
        printf 'SHA256: %s\n' "$(sha256 "$deb")"
        printf '\n'
    done >> "${out}/Packages"
    gzip -9nc "${out}/Packages" > "${out}/Packages.gz"
done

release="${dists}/Release"
{
    printf 'Origin: reka18\n'
    printf 'Label: reka18\n'
    printf 'Suite: %s\n' "$suite"
    printf 'Codename: %s\n' "$suite"
    printf 'Date: %s\n' "$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S UTC')"
    printf 'Architectures: %s\n' "$archs"
    printf 'Components: %s\n' "$component"
    printf 'Description: Packages for reka18'"'"'s projects\n'
    for algo in MD5Sum SHA1 SHA256; do
        printf '%s:\n' "$algo"
        for arch in $archs; do
            for f in Packages Packages.gz; do
                p="${component}/binary-${arch}/${f}"
                case $algo in
                    MD5Sum) h=$(md5 -q "${dists}/$p" 2>/dev/null || md5sum "${dists}/$p" | awk '{print $1}') ;;
                    SHA1) h=$(shasum -a 1 "${dists}/$p" | awk '{print $1}') ;;
                    SHA256) h=$(sha256 "${dists}/$p") ;;
                esac
                printf ' %s %s %s\n' "$h" "$(wc -c < "${dists}/$p" | tr -d ' ')" "$p"
            done
        done
    done
} > "$release"

rm -f "${dists}/InRelease" "${dists}/Release.gpg"
gpg --batch --yes --local-user "$want" --digest-algo SHA512 --clearsign -o "${dists}/InRelease" "$release"
gpg --batch --yes --local-user "$want" --digest-algo SHA512 -abs -o "${dists}/Release.gpg" "$release"
gpg --batch --verify "${dists}/Release.gpg" "$release" 2>/dev/null || die "Release.gpg doesn't verify"
gpg --batch --verify "${dists}/InRelease" 2>/dev/null || die "InRelease doesn't verify"
say "publish: index signed with $want"
