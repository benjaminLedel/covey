#!/bin/sh
# Builds the Android app bundle for the release and, when the means are there,
# hands it to a track of Google Play, whose installations update themselves.
#
#   cd mobile && tool/android_release.sh <build-name> <build-number> <out-dir>
#
# Signing, from the environment (see android/app/build.gradle.kts):
#   COVEY_ANDROID_KEY_PROPERTIES  the file that describes the upload key
#   not set: the bundle carries the debug key, and nothing is uploaded
# Upload, only with a signature:
#   PLAY_ACCOUNT_PATH  the key file (JSON) of a Google Cloud service account
#                      that Play Console lets release this app
#   PLAY_TRACK         internal (the default), alpha, beta or production
#
# Google takes a bundle through the API only once a first one has been
# uploaded in Play Console by hand, and an app that was never published takes
# drafts only: PLAY_STATUS=draft.
#
# Writes <out-dir>/covey-app_<build-name>_android.aab when signed.
set -eu

name="$1"
number="$2"
out="$3"
package="work.covey.covey_mobile"
mkdir -p "$out"

[ -f android/app/google-services.json ] ||
  echo "no android/app/google-services.json — this build has no push notifications"

flutter build appbundle --release --build-name "$name" --build-number "$number"

if [ -z "${COVEY_ANDROID_KEY_PROPERTIES:-}" ]; then
  echo "no upload key — nothing is uploaded"
  exit 0
fi
aab="$out/covey-app_${name}_android.aab"
cp build/app/outputs/bundle/release/app-release.aab "$aab"

if [ -z "${PLAY_ACCOUNT_PATH:-}" ]; then
  echo "no Google Play service account — $aab is signed and not uploaded"
  exit 0
fi

track="${PLAY_TRACK:-internal}"
api="${PLAY_API:-https://androidpublisher.googleapis.com}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Google's answer on stdout; its reason, and a failure, when it refuses.
call() {
  code="$(curl -sS -o "$work/answer" -w '%{http_code}' "$@")"
  case "$code" in
    2*) cat "$work/answer" ;;
    *)
      echo "Google Play refused ($code):" >&2
      cat "$work/answer" >&2
      return 1
      ;;
  esac
}
b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# A signed assertion for a token of a few minutes. The private key goes
# through a file of its own and the token through a header file, so neither
# stands in a process list.
umask 077
jq -r .private_key "$PLAY_ACCOUNT_PATH" > "$work/key.pem"
token_uri="$(jq -r .token_uri "$PLAY_ACCOUNT_PATH")"
now="$(date +%s)"
head="$(printf '{"alg":"RS256","typ":"JWT"}' | b64)"
claims="$(jq -c --argjson now "$now" '{iss: .client_email, aud: .token_uri, iat: $now, exp: ($now + 600),
  scope: "https://www.googleapis.com/auth/androidpublisher"}' "$PLAY_ACCOUNT_PATH" | tr -d '\n' | b64)"
signature="$(printf '%s.%s' "$head" "$claims" | openssl dgst -sha256 -sign "$work/key.pem" -binary | b64)"
printf 'grant_type=urn%%3Aietf%%3Aparams%%3Aoauth%%3Agrant-type%%3Ajwt-bearer&assertion=%s.%s.%s' \
  "$head" "$claims" "$signature" > "$work/assertion"
call --data @"$work/assertion" "$token_uri" > "$work/token"
printf 'Authorization: Bearer %s\n' "$(jq -r .access_token "$work/token")" > "$work/auth"

# An edit collects the changes and takes effect when it is committed.
app="androidpublisher/v3/applications/$package/edits"
call -X POST -H @"$work/auth" -H 'Content-Length: 0' "$api/$app" > "$work/edit"
edit="$(jq -r .id "$work/edit")"
call -X POST -H @"$work/auth" -H 'Content-Type: application/octet-stream' -T "$aab" \
  "$api/upload/$app/$edit/bundles?uploadType=media" > "$work/bundle"
jq -n --arg track "$track" --arg name "$name" --arg status "${PLAY_STATUS:-completed}" \
  --arg code "$(jq -r .versionCode "$work/bundle")" \
  '{track: $track, releases: [{name: $name, versionCodes: [$code], status: $status}]}' > "$work/release"
call -X PUT -H @"$work/auth" -H 'Content-Type: application/json' --data @"$work/release" \
  "$api/$app/$edit/tracks/$track" > /dev/null
call -X POST -H @"$work/auth" -H 'Content-Length: 0' "$api/$app/$edit:commit" > /dev/null
echo "covey $name ($number) is on the $track track of Google Play"
