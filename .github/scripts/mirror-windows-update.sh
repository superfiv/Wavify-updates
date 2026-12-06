#!/usr/bin/env bash
set -euo pipefail

origin=https://wavify-updates.wavify-release-c1df4630d6.workers.dev/windows
releases=https://github.com/superfiv/Wavify-updates/releases
part_bytes=$((16 * 1024 * 1024))
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

get_primary() {
  curl --fail --silent --show-error --retry 2 --max-time 30 --max-filesize "$3" "$origin/$1" --output "$2"
}

verify_public() {
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --retry 5 --retry-all-errors --retry-delay 2 --max-time 30 --max-filesize "$3" \
    "$releases/$1" --output downloaded
  cmp -- "$2" downloaded
}

download_binary() {
  local package=$1 remaining=$2 digest=$3 executable=$4 directory=$5
  local i length part
  mkdir -- "$directory"
  for ((i = 0; remaining > 0; i++)); do
    length=$((remaining < part_bytes ? remaining : part_bytes))
    part="$directory/$i.bin"
    get_primary "$package/$i.bin" "$part" "$length"
    [[ "$(wc -c < "$part")" -eq "$length" ]]
    cat -- "$part" >> "$executable"
    remaining=$((remaining - length))
  done
  printf '%s  %s\n' "$digest" "$executable" | sha256sum --check --status
}

get_primary "latest.json?check=$(date -u +%Y%m%d%H%M%S)" latest.json 4096
jq -e '
  def binary:
    (.sha256 | type == "string" and test("\\A[a-f0-9]{64}\\z")) and
    (.bytes | type == "number" and floor == . and . > 0 and . <= 134217728);
  (.version | type == "string" and test("\\A(0|[1-9][0-9]{0,4})(\\.(0|[1-9][0-9]{0,4})){2}\\z")
    and (split(".") | all(tonumber <= 65535))) and
  binary and (.setup == null or (.setup | binary))
' latest.json >/dev/null
version=$(jq -r .version latest.json)
digest=$(jq -r .sha256 latest.json)
size=$(jq -r .bytes latest.json)
if [[ -n "${EXPECTED_VERSION:-}" && "$version" != "$EXPECTED_VERSION" ]]; then
  echo "Expected Wavify $EXPECTED_VERSION, but the primary feed returned $version."
  exit 1
fi

tag="windows-$version-$digest"
current=$(gh release list --repo "$GITHUB_REPOSITORY" --exclude-drafts --exclude-pre-releases \
  --json isLatest,tagName --jq '.[] | select(.isLatest) | .tagName')
if [[ "$tag" == "$current" ]]; then
  verify_public latest/download/latest.json latest.json 4096
  echo "Wavify $version is already mirrored."
  exit 0
fi
if [[ "$current" =~ ^windows-([0-9]+\.[0-9]+\.[0-9]+)-[a-f0-9]{64}$ ]]; then
  current_version="${BASH_REMATCH[1]}"
  if [[ "$(printf '%s\n' "$current_version" "$version" | sort -V | tail -n 1)" != "$version" ]]; then
    echo "Keeping the newer Wavify $current_version release."
    exit 0
  fi
fi

download_binary "$version/$digest" "$size" "$digest" Wavify.exe player
zip -q Wavify-Windows-x64.zip Wavify.exe
parts=(player/*.bin)
assets=(Wavify-Windows-x64.zip latest.json "${parts[@]}")
notes='Скачайте Wavify-Windows-x64.zip, распакуйте архив и запустите Wavify.exe.'
if setup_digest=$(jq -er .setup.sha256 latest.json); then
  setup_size=$(jq -r .setup.bytes latest.json)
  download_binary "$version/setup/$setup_digest" "$setup_size" "$setup_digest" Wavify-Setup.exe setup
  assets+=(Wavify-Setup.exe)
  notes='Скачайте и запустите Wavify-Setup.exe. После установки Wavify появится в меню «Пуск». Портативная версия доступна в Wavify-Windows-x64.zip.'
fi

verify_assets() {
  local part
  for part in "${parts[@]}"; do
    verify_public "download/$tag/${part##*/}" "$part" "$part_bytes"
  done
  verify_public "download/$tag/Wavify-Windows-x64.zip" Wavify-Windows-x64.zip "$((size + 1048576))"
  if [[ -f Wavify-Setup.exe ]]; then
    verify_public "download/$tag/Wavify-Setup.exe" Wavify-Setup.exe "$setup_size"
  fi
}

if draft=$(gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json isDraft --jq .isDraft); then
  if [[ "$draft" == true ]]; then
    gh release upload "$tag" --repo "$GITHUB_REPOSITORY" --clobber \
      "${assets[@]}"
  fi
else
  gh release create "$tag" --repo "$GITHUB_REPOSITORY" --target "$GITHUB_SHA" --draft \
    --title "Wavify $version для Windows" --notes "$notes" "${assets[@]}"
fi

# Verify the finished assets again before reselecting an already published release.
if [[ "${draft:-}" == false ]]; then
  verify_public "download/$tag/latest.json" latest.json 4096
  verify_assets
fi
gh release edit "$tag" --repo "$GITHUB_REPOSITORY" --draft=false --latest
verify_public latest/download/latest.json latest.json 4096
verify_assets
echo "Verified Wavify $version and all GitHub release files."
