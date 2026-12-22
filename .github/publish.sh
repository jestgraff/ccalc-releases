#!/usr/bin/env bash
set -euo pipefail
shopt -s inherit_errexit

[[ "$GITHUB_REF_NAME" =~ ^incoming/(check|publish)-v([0-9]+\.[0-9]+\.[0-9]+)-[0-9a-f]{12}$ ]]
mode=${BASH_REMATCH[1]}
version=${BASH_REMATCH[2]}
apk="ccalc-$version.apk"
repo="repos/$GITHUB_REPOSITORY"
base=$(gh api "$repo/git/refs/heads/main" --jq .object.sha)
test "$(git show -s --format=%P HEAD)" = "$base"
test "$(git diff --name-status "$base" HEAD)" = $'A\t'"$apk"
[[ -f "$apk" && ! -L "$apk" ]]
(( $(stat -c %s "$apk") <= 67108864 ))
tools="$ANDROID_HOME/build-tools/36.0.0"
cert=18339ef3971e98103ecc1b33310427f5419d36e020e570027725b4a40372b8a7

check_apk() {
  local file=$1 expected=$2 signature badging
  signature=$("$tools/apksigner" verify --print-certs "$file")
  test "$(sed -nE 's/^Signer #[0-9]+ certificate SHA-256 digest: //p' <<<"$signature")" = "$cert"
  badging=$("$tools/aapt" dump badging "$file")
  [[ "$badging" =~ ^package:\ name=\'ru\.ccalc\.diary\'\ versionCode=\'([1-9][0-9]*)\'\ versionName=\'([0-9.]+)\' ]]
  local code=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]}
  test "$name" = "$expected"
  if grep -q '^application-debuggable' <<<"$badging"; then exit 1; fi
  grep -qF "name='android.permission.INTERNET'" <<<"$badging"
  grep -qF "name='android.permission.REQUEST_INSTALL_PACKAGES'" <<<"$badging"
  echo "$code"
}

code=$(check_apk "$apk" "$version")
sha=$(sha256sum "$apk" | cut -d' ' -f1)
latest=$(gh api "$repo/releases/latest")
previous=$(jq -er .tag_name <<<"$latest")
[[ "$previous" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
old_apk="ccalc-${previous#v}.apk"
old_digest=$(jq -er --arg name "$old_apk" '.assets[] | select(.name==$name and .state=="uploaded") | .digest' <<<"$latest")
echo "$apk versionCode=$code SHA-256=$sha"
gh release download "$previous" -p "$old_apk" -D "$RUNNER_TEMP"
echo "${old_digest#sha256:}  $RUNNER_TEMP/$old_apk" | sha256sum -c -
old_code=$(check_apk "$RUNNER_TEMP/$old_apk" "${previous#v}")
if [[ "$mode" == check ]]; then
  test "$previous" = "v$version"
  test "$old_digest" = "sha256:$sha"
  echo 'Verified the current public APK. No release created.'
  exit 0
fi

# Never change an existing release or point the tag at the temporary binary commit.
test "$previous" != "v$version"
test "$(printf '%s\n' "$previous" "v$version" | sort -V | tail -1)" = "v$version"
(( code > old_code ))
tags=$(git ls-remote --tags origin "refs/tags/v$version")
test -z "$tags"
printf 'Счёт КБЖУ %s для Android 9 и новее.\n\nУстановите **%s** поверх предыдущей версии.\n\nSHA-256 \x60%s\x60\n' \
  "$version" "$apk" "$sha" > "$RUNNER_TEMP/notes.md"
gh release create "v$version" "$apk" --draft --target "$base" \
  --title "Счёт КБЖУ $version" --notes-file "$RUNNER_TEMP/notes.md"
id=$(gh api "$repo/releases?per_page=100" | jq -er --arg tag "v$version" '.[] | select(.draft and .tag_name==$tag) | .id')
[[ "$id" =~ ^[0-9]+$ ]]
gh api "$repo/releases/$id" | jq -e --arg digest "sha256:$sha" --arg name "$apk" \
  '.draft and (.assets | length == 1) and .assets[0].name == $name and
   .assets[0].state == "uploaded" and .assets[0].digest == $digest'
gh api --method PATCH "$repo/releases/$id" -F draft=false -f make_latest=true --jq .html_url
test "$(gh api "$repo/releases/latest" --jq .id)" = "$id"
