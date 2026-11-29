# Decision log

Why this apt repository is the way it is: each decision, when it was made,
and why. Newest first. Add an entry in the same commit or pull request that
makes a decision.

## 2026-11-29: A signed apt repository on GitHub Pages

- **Decision:** reka18's projects are installed on Debian and Ubuntu from
  this repository, a plain apt repository served by GitHub Pages and
  updated by each project's release scripts on the maintainer's Mac.
- **Why:**
  - Homebrew is rarely used on Ubuntu, and apt is how Debian and Ubuntu
    users expect to install and upgrade software.
  - GitHub Pages is free, already hosts the code, and adds no third party
    to the install path. A hosted service such as Cloudsmith would need an
    upload token on the Mac and its own trust.
  - A Launchpad PPA builds from source on Ubuntu's machines, for Ubuntu
    only, and is hard for Rust projects. Packaging the static musl
    binaries works on every Debian and Ubuntu release.
- **Cost:** Pages limits a site to 1 GB. Each package is about 0.5 MB, so
  old versions can stay for a long time before any need pruning.

## 2026-11-29: Its own OpenPGP key

- **Decision:** the index is signed with a dedicated ed25519 key,
  `reka18 apt repository` (fingerprint
  `8BAB28C8B9044ECA064E16963B603A6D653C16C7`), which expires after three
  years.
- **Why:**
  - apt checks repositories with OpenPGP, so the projects' minisign keys
    can't sign it.
  - A key used only here can be rotated or revoked without touching the
    maintainer's commit-signing key, and users' apt trusts it, through
    `signed-by`, for this repository only.
  - An expiry date limits how long a lost key stays useful. It's extended
    before it runs out.

## 2026-11-29: One suite, `stable`, for every release

- **Decision:** one suite (`stable`) and one component (`main`), for
  amd64 and arm64, not a suite per Debian or Ubuntu release.
- **Why:** the packages hold static binaries with no library dependencies,
  so the same package works everywhere.

## 2026-11-29: The index is built by a shell script, not apt's tools

- **Decision:** `scripts/publish.sh` writes `Packages`, `Release`,
  `InRelease` and `Release.gpg` itself, with `ar`, `tar`, `shasum` and
  `gpg`.
- **Why:** it runs on a Mac, where `dpkg-scanpackages`, `apt-ftparchive`
  and `reprepro` aren't available. The format it writes was checked with
  apt on Debian 12 and Ubuntu 24.04, on amd64 and arm64, and a tampered
  index was refused.
