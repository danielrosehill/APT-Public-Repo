# APT-Public-Repo

Signed APT repository for Daniel Rosehill's Linux desktop apps, built from the `.deb`
assets on their GitHub releases. Static files on Cloudflare R2, published on demand.

**Add it (Ubuntu / Debian, amd64):**

```bash
curl -fsSL https://apps.danielrosehill.com/apt/setup.sh | sudo sh
# or add and install in one step:
curl -fsSL https://apps.danielrosehill.com/apt/setup.sh | sudo sh -s -- voice-notepad nfc-gui
```

Package list and manual (deb822) setup: <https://apps.danielrosehill.com/apt/>.

`site/setup.sh` checks the key's fingerprint with `gpg --show-keys --with-colons`, installs it
to `/etc/apt/keyrings/danielrosehill-archive-keyring.gpg`, writes
`/etc/apt/sources.list.d/danielrosehill.sources` (deb822, `Signed-By` that keyring) and runs
`apt-get update`. It first deletes the `danielrosehill.list` and `/usr/share/keyrings/danielrosehill-apt.gpg`
that the instructions before 2026-10-21 created: the same repo listed twice with different
`Signed-By` makes apt refuse to update, and with that keyring missing even the `apt-get update` that installs curl/gpg fails (seen in an `ubuntu:26.04` container test, 2026-10-21). It does not check the Ubuntu version, because the
packages differ (several need Python 3.14, i.e. 26.04). Same pattern as the Hebrish repo's
`https://cdn.hebrish.app/apt/setup.sh`.

| | |
|---|---|
| Repo URL | `https://apps.danielrosehill.com/apt`, suite `stable`, component `main`, arch `amd64` (`all` packages included) |
| Signing key | RSA 4096, fingerprint `5FAFDD5CBF6E8C1E9AA696DD5E3303E305985278`, no expiry. Public: `key.gpg` (binary, for `signed-by`), `key.asc` |
| Bucket | R2 `apps-public` (account `81ee9810726226b99b56e4d84ffac020`), custom domain `apps.danielrosehill.com`, prefix `apt/` |
| Sibling | [`F-Droid-Public-Repo`](https://github.com/danielrosehill/F-Droid-Public-Repo): same bucket, prefix `fdroid/`, same layout |

## How it works

```
app repo: release with a .deb asset
                 │  (only when asked: gh workflow run / push here)
this repo: scripts/sync_releases.py  adds any release .deb the pool lacks, prunes to 3 versions
           scripts/build.sh          pulls pool from R2, apt-ftparchive, signs, syncs to R2
```

- `packages.yml` lists the GitHub repos (`repo`, optional `tag_prefix` for repos that also
  release Android builds). The newest non-draft release with a `.deb` is added as
  `pool/main/<p>/<Package>/<Package>_<Version>_<Arch>.deb`, named from the control fields.
- The pool in R2 is the only state. No state file.
- Three versions per package are kept, so `apt install pkg=<version>` can downgrade.
- A package whose entry is removed from `packages.yml` is deleted from the pool (all
  versions) at the next publish: `sync_releases.py` drops every pool `.deb` whose `Package`
  no listed repo ships. It skips that step, with a warning, if any entry fails to resolve to
  a release with a `.deb`, because that entry's `Package` name is then unknown.
- Upload order: new `.deb`s, then `dists/` (60 s `Cache-Control`), then `setup.sh` and the
  landing page (60 s), then pruned `.deb`s are deleted. Index files get the short cache because Cloudflare's edge cached the F-Droid
  repo's signed file but not its index, and the hashes stopped matching (2026-10-20).

### Landing page

`scripts/build_landing.py` writes `apt/index.html` on every publish from the `Packages` file
just built and the `{Package: repo}` map `sync_releases.py --owners` writes: one row per
package with its versions, the first line of `Description`, `Homepage` and the GitHub repo.
Package text is HTML-escaped. R2's custom domain serves no directory index, so the page is
uploaded twice: as `apt/index.html` and as the object whose key is `apt/`, which is what
answers `https://apps.danielrosehill.com/apt/` (a key ending in `/` is served at that URL;
verified 2026-10-21). The F-Droid sibling's `/fdroid/` had the same 404 on 2026-10-21.

### No schedule, on purpose

Daniel publishes a new `.deb` every few months, so there is no cron. A new release reaches
users only when a publish runs:

| Event | Rebuilds index |
|---|---|
| `gh workflow run publish.yml -R danielrosehill/APT-Public-Repo` | always (input `force`, default true) |
| push to `packages.yml`, `key.*`, `scripts/**`, `site/**`, the workflow | always |
| `repository_dispatch` type `publish` (for an app repo's release workflow, if wanted) | always |

The private Claude plugin `software-publisher`
(`danielrosehill/Claude-Software-Publisher-Plugin`) has the `deb-*` skills that do this.

## Adding a package

Add `- repo: owner/name` to `packages.yml` and push. The push publishes.

### Rules for a package (the publish fails rather than break them)

- **`Version` in the control file must go up every release.** APT ignores the git tag.
  A rebuilt asset that keeps the old version is a different package with the same
  version, and apt shows it as "upgradable from X to X". Seen 2026-10-20 with
  `voice-notepad` 1.14.25 (AI-Transcription-Notepad): the published file's
  `Installed-Size` is 424148, the copy installed on Daniel's laptop 405884. Fixed in
  1.14.26: local builds there are now `X.Y.Z~local<timestamp>`, which sorts below the release.
- **A package that bundles a venv only runs on the Python minor it was built with.** Its
  `Depends` should pin that (`python3 (>= 3.14), python3 (<< 3.15)`), and it must be built on
  the Ubuntu release it targets. voice-notepad 1.14.25 was built on the 22.04 runner (Python
  3.10 venv), declared `python3 (>= 3.10)`, and installed on 26.04 but could not start.
  1.14.26 builds in an `ubuntu:26.04` container. 1.14.25 stays in the pool (3 versions kept)
  but apt never picks it over 1.14.26.
- **`Package` must be unique** across every entry.
- Parlance and voice-notepad 1.14.26 depend on `python3 (>= 3.14)`, so they install on
  Ubuntu 26.04 but not 24.04. That is the packages' constraint, not the repo's.

## Secrets

| GitHub | Value | Source |
|---|---|---|
| secret `R2_ACCESS_KEY_ID` / `R2_SECRET_ACCESS_KEY` | R2 S3 token for `apps-public` | 1Password `API Keys & Programmatic` (vault id `k6bqzdeflgcb44rqc64y2p2aha`) → "Public Apps R2 Bucket API Key" (`username` / `credential`) |
| secret `APT_SIGNING_KEY` | ASCII-armoured secret key, no passphrase | 1Password `Daniel - Personal` → document "APT signing key - APT Repo (public)" |
| variable `R2_ACCOUNT_ID` | `81ee9810726226b99b56e4d84ffac020` | |
| secret `RELEASES_READ_TOKEN` (optional) | PAT that can read private repos' releases | not set; `github.token` reads public repos |

Local copy of the key: `~/.config/apt-signing/apt-repo-public.secret.asc` (+ `.pub.gpg`, `.pub.asc`).
**Losing the key means every user has to replace `key.gpg` by hand.**

## Running locally

```bash
# R2 env: AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY / R2_ACCOUNT_ID (see Secrets).
# The plugin's scripts/fdroid-env.sh that used to set them was not on disk on 2026-10-21.
export GH_TOKEN=$(gh auth token) APT_SIGNING_KEY="$(cat ~/.config/apt-signing/apt-repo-public.secret.asc)"
FORCE=1 scripts/build.sh
```

Needs `apt-ftparchive` (`apt-utils`), `dpkg-deb`, `gpg`, `aws`, `gh`, `python3-yaml`.

## History

- 2026-10-20: created. First publish run locally with 10 packages (Hebrish, Parlance and
  every package with 2+ stars). Verified on Daniel's Ubuntu 26.04 laptop: `apt update`
  accepted the signature and `apt install --only-upgrade hebrish` went 0.2.0-1 → 0.2.2-1.
- 2026-10-21: **Hebrish dropped** (`Hebrish-ASR/Hebrish-Dictation`, Package `hebrish`). It now
  has its own signed repo at `https://cdn.hebrish.app/apt`
  (`curl -fsSL https://cdn.hebrish.app/apt/setup.sh | sudo sh`). Keeping it here would publish
  the same Package name from two repos, and this one was stale: 0.2.2 against 0.6.3 there.
  Anyone who installed `hebrish` from this repo keeps 0.2.2, with no updates, until they add
  the Hebrish repo. Added orphan pruning to `sync_releases.py` so the drop actually removed
  the `.deb`s, `site/setup.sh` and the landing page.
