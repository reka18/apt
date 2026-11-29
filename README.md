# reka18's apt repository

Debian and Ubuntu packages for reka18's projects, served from GitHub Pages
at <https://reka18.github.io/apt>.

| Package | What it is |
|---|---|
| [tailbus](https://github.com/reka18/tailbus) | Direct messages between AI agents on a tailnet, queued until they're read |
| [tailhop](https://github.com/reka18/tailhop) | Pick a machine on your tailnets and ssh into it, with preflight checks |

Each package holds the project's static (musl) Linux binary, so one package
per architecture (amd64 and arm64) runs on any Debian or Ubuntu release.

## Set it up once

```sh
sudo install -d -m 755 /etc/apt/keyrings
sudo curl -fsSL https://reka18.github.io/apt/reka18-apt.asc -o /etc/apt/keyrings/reka18-apt.asc
echo "deb [signed-by=/etc/apt/keyrings/reka18-apt.asc] https://reka18.github.io/apt stable main" \
  | sudo tee /etc/apt/sources.list.d/reka18.list
sudo apt update
```

`signed-by` limits the key to this repository: apt trusts it for these
packages only, not for any other source.

## Install and upgrade

Only each package's ten newest versions are kept here. Older releases are
still on each project's GitHub releases page.

```sh
sudo apt install tailbus tailhop
sudo apt upgrade
```

After installing:

- **tailbus:** run `tailbus setup all` as your own user (not with `sudo`) to
  start the bus and add the Claude Code plugin. After an upgrade, run
  `tailbus service install`. tailbus is built to work with Tailscale; without
  it, it runs as a local bus on one machine.
- **tailhop** needs [Tailscale](https://tailscale.com/download) installed and
  signed in.

## The signing key

The index is signed with the key `reka18 apt repository`, fingerprint:

```
8BAB 28C8 B904 4ECA 064E  1696 3B60 3A6D 653C 16C7
```

Its public half is [`reka18-apt.asc`](reka18-apt.asc). Check it after
downloading:

```sh
gpg --show-keys /etc/apt/keyrings/reka18-apt.asc
```

It expires on 2029-11-28 and will be extended before then. A new expiry
date reaches you with the next `curl` of the key above; apt warns when the
key it has is close to expiring.

## How packages get here

Each project's release scripts build its `.deb` files from the same static
binaries as the release tarballs, on the maintainer's own Mac. They then
run [`scripts/publish.sh`](scripts/publish.sh) here, which:

1. copies each `.deb` to `pool/main/<letter>/<package>/`, and refuses to
   replace a published version with different contents;
2. removes all but each package's ten newest versions;
3. rebuilds `dists/stable/main/binary-<arch>/Packages` from the whole pool;
4. writes `dists/stable/Release` and signs it as `InRelease` and
   `Release.gpg`.

The result is pushed as a signed commit. No CI system builds a package or
holds the key. Don't edit `dists/` or `pool/` by hand.

Why it's built this way is in [DECISIONLOG.md](DECISIONLOG.md).
