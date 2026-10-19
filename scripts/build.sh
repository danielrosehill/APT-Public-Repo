#!/usr/bin/env bash
# Rebuild and publish the APT repo. Runs in CI (.github/workflows/publish.yml) and locally
# the same way. Nothing schedules it: run it when a package has a new release.
#
# Env: AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY (R2 token scoped to apps-public),
#      R2_ACCOUNT_ID, GH_TOKEN, APT_SIGNING_KEY (ASCII-armoured secret key, no passphrase).
#      FORCE=1 rebuilds the index even when no new release was found.
#      R2_BUCKET overrides the bucket (default apps-public); the prefix is always apt/.
set -euo pipefail
cd "$(dirname "$0")/.."

R2_BUCKET=${R2_BUCKET:-apps-public}
BUCKET=s3://$R2_BUCKET/apt
SUITE=stable
export AWS_DEFAULT_REGION=auto
ENDPOINT="https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com"
S3=(aws s3 --endpoint-url "$ENDPOINT" --only-show-errors)

rm -rf tmp dists && mkdir -p tmp pool

# 1. Pull the published pool. It is the only state.
"${S3[@]}" sync "$BUCKET/pool/" pool/ --delete

# 2. Stage new releases and prune old versions.
GITHUB_OUTPUT=tmp/out python3 scripts/sync_releases.py --pool pool
staged=$(sed -n 's/^staged=//p' tmp/out)
if [[ "$staged" == 0 && "${FORCE:-0}" != 1 ]]; then
  echo "Nothing new; index left as is."
  exit 0
fi

# 3. Index. Architecture: all packages are listed under binary-amd64 too.
mkdir -p "dists/$SUITE/main/binary-amd64"
apt-ftparchive --arch amd64 packages pool > "dists/$SUITE/main/binary-amd64/Packages"
gzip -9kf "dists/$SUITE/main/binary-amd64/Packages"
apt-ftparchive \
  -o APT::FTPArchive::Release::Origin="Daniel Rosehill" \
  -o APT::FTPArchive::Release::Label="Daniel Rosehill Apps" \
  -o APT::FTPArchive::Release::Suite="$SUITE" \
  -o APT::FTPArchive::Release::Codename="$SUITE" \
  -o APT::FTPArchive::Release::Architectures="amd64" \
  -o APT::FTPArchive::Release::Components="main" \
  -o APT::FTPArchive::Release::Description="Linux apps by Daniel Rosehill, built from their GitHub releases" \
  release "dists/$SUITE" > tmp/Release
mv tmp/Release "dists/$SUITE/Release"

# 4. Sign (InRelease for current apt, Release.gpg for old clients).
export GNUPGHOME=$(mktemp -d)
trap 'rm -rf "$GNUPGHOME"' EXIT
gpg --batch --quiet --import <<< "$APT_SIGNING_KEY"
gpg --batch --yes --clearsign -o "dists/$SUITE/InRelease" "dists/$SUITE/Release"
gpg --batch --yes --armor --detach-sign -o "dists/$SUITE/Release.gpg" "dists/$SUITE/Release"

# 5. Publish: new .debs first, index next, pruned .debs last, so a client never sees an
#    index entry whose file is missing. Index files get a 60 s Cache-Control: the same
#    Cloudflare edge-cache mismatch that broke the F-Droid repo (signed file cached,
#    index not) would make apt reject the Packages hash.
"${S3[@]}" sync pool/ "$BUCKET/pool/" --cache-control 'public, max-age=31536000, immutable'
"${S3[@]}" sync dists/ "$BUCKET/dists/" --delete --cache-control 'public, max-age=60' --exact-timestamps
"${S3[@]}" cp key.gpg "$BUCKET/key.gpg"
"${S3[@]}" cp key.asc "$BUCKET/key.asc"
"${S3[@]}" sync pool/ "$BUCKET/pool/" --delete
echo "Published $staged new package(s)."
