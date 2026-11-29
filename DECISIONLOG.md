# Decision log

Why this apt repository is the way it is: each decision, when it was made,
and why. Newest first. Add an entry in the same commit or pull request that
makes a decision.

## 2026-11-29: Packages live in a GitHub release, not in git

- **Decision:** the packages and the signed index are the assets of one
  GitHub release, `stable`, laid out as a "flat" apt repository (the
  index and the packages side by side). Users' apt points at
  `https://github.com/reka18/apt/releases/download/stable ./`. Git holds
  only `scripts/publish.sh`, the public key and the docs, and GitHub Pages
  is off. This replaces the Pages entry below, before anything was
  published there.
- **Why:**
  - Release binaries stay out of git. Committed packages would stay in the
    history forever, even after pruning, and CodeSmith's are about 25 MB
    a release.
  - Git LFS doesn't help: Pages serves LFS pointer files instead of their
    contents, and LFS bandwidth has a monthly quota.
  - Release assets have no total size limit that matters here, and GitHub
    serves them from its CDN.
  - A flat repository has no suites or components, which this repository
    didn't need (the static binaries run on every release, see below).
- **Cost:** a publish uploads the index files one after another, so an
  `apt update` in those few seconds can see a hash mismatch, and succeeds
  on the next try.
- Checked with apt on Debian 12 and Ubuntu 24.04, amd64 and arm64, against
  a test release.

## 2026-11-29: Each package keeps its ten newest versions

- **Decision:** only each package's newest ten versions stay published, on
  every architecture. `scripts/publish.sh` deletes older ones when it adds
  a new one (`KEEP` changes the number).
- **Why:** only the ten newest releases are supported, and it keeps the
  release's size bounded.
- **Cost:** anyone pinned to an older version can no longer install it with
  apt. The release tarballs stay on each project's GitHub releases.

## 2026-11-29: One publish at a time, and the passphrase checked first

- **Decision:** `scripts/publish.sh` takes a lock (a `publish.lock` asset,
  which GitHub refuses to upload twice) and waits up to ten minutes for
  another publish. `--check` signs a test message, and each project's
  `ship-release.sh` runs it before anything goes public.
- **Why:** two releases publishing at once would each write an index
  without the other's package. A wrong passphrase found only when signing
  the index would leave a public release with no apt package.
- **Cost:** a publish that dies without cleaning up leaves the lock, and the
  next publish says how to delete it.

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
- **Superseded** the same day, before anything was published, by
  "Packages live in a GitHub release, not in git" above.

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
- **Since then** a flat repository, with no suite or component at all
  ("Packages live in a GitHub release" above). The reason still holds.

## 2026-11-29: The index is built by a shell script, not apt's tools

- **Decision:** `scripts/publish.sh` writes `Packages`, `Release`,
  `InRelease` and `Release.gpg` itself, with `ar`, `tar`, `shasum` and
  `gpg`.
- **Why:** it runs on a Mac, where `dpkg-scanpackages`, `apt-ftparchive`
  and `reprepro` aren't available. The format it writes was checked with
  apt on Debian 12 and Ubuntu 24.04, on amd64 and arm64, and a tampered
  index was refused.
