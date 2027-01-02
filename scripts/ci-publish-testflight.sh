#!/usr/bin/env bash
# CI half of the TestFlight release (.github/workflows/testflight.yml), in two halves, so that Ouro Feel and the build wait
# for a Mac at the same time:
#   build    on a Mac, beside Ouro Feel: picks the next build number, archives and exports with the long-lived signing
#            identity the workflow installed, and uploads. The build is then with Apple and with nobody else.
#   testers  on Linux, once Ouro Feel has passed on the same commit: waits for App Store Connect to process the build, then
#            hands it to Gatefold Internal with What's New through apple-distribution-kit and checks the tester can see it.
#
# Inputs (environment):
#   APPLE_DISTRIBUTION_KIT_BIN     the pinned kit's dist/cli.js
#   APPLE_DISTRIBUTION_KIT_CONFIG  the App Store Connect key config the workflow wrote
#   GATEFOLD_SIGNING_XCCONFIG, GATEFOLD_EXPORT_OPTIONS_PLIST  build: written by `signing profiles`
#   GATEFOLD_BUILD_NUMBER          build: optional override, otherwise the number after Apple's highest; testers: the build
#   GATEFOLD_VERSION               testers: that build's version
#   GATEFOLD_WHATS_NEW_FILE        testers: their notes (at most 4000 characters)
#   GATEFOLD_TESTFLIGHT_TESTER     testers: optional; the tester whose access is checked (else any tester)
#   GATEFOLD_ARTIFACT_DIR          where every App Store Connect answer and log is kept
#
# No key, token, issuer ID or certificate is printed: the kit redacts its own output, altool gets
# the key file by path (its argv is dropped from altool-upload.json), tester answers are kept only
# as counts, and xcodebuild signs with the imported identity without Apple's servers.
set -euo pipefail
cd "$(dirname "$0")/.."

MANIFEST="distribution/apple-distribution.json"
BUNDLE_ID="bot.ouro.gatefold"
GROUP_NAME="Gatefold Internal"
out="${GATEFOLD_ARTIFACT_DIR:-$PWD/build/ci-testflight}"
mkdir -p "$out"

fail() { echo "ci-publish-testflight: $*" >&2; exit 1; }
kit() { node "$APPLE_DISTRIBUTION_KIT_BIN" "$@"; }
# One App Store Connect GET to stdout; on failure, says which path failed and the kit's redacted error.
asc_get() {
  local body
  body="$(kit asc get "$@" --config "$APPLE_DISTRIBUTION_KIT_CONFIG" --json)" \
    || { printf '%s\n' "$body" | jq -c '.error // .' >&2 || true; echo "ci-publish-testflight: App Store Connect GET failed: $*" >&2; return 1; }
  printf '%s\n' "$body"
}

needs() { local v; for v in "$@"; do [[ -n "${!v:-}" ]] || fail "$v is not set"; done; }
needs APPLE_DISTRIBUTION_KIT_BIN APPLE_DISTRIBUTION_KIT_CONFIG KIT_WHY

send_build() {
needs GATEFOLD_SIGNING_XCCONFIG GATEFOLD_EXPORT_OPTIONS_PLIST
lane() { BUNDLE_ID="$BUNDLE_ID" node "$(dirname "$APPLE_DISTRIBUTION_KIT_BIN")/../testflight/lane.mjs" "$@"; }
# A group set to get every build would get this one before Ouro Feel has passed it.
lane held-back
key_id="$(jq -er .keyId "$APPLE_DISTRIBUTION_KIT_CONFIG")"
issuer_id="$(jq -er .issuerId "$APPLE_DISTRIBUTION_KIT_CONFIG")"
key_path="$(jq -er .privateKeyPath "$APPLE_DISTRIBUTION_KIT_CONFIG")"
provider_id="$(jq -er .team.providerPublicId "$MANIFEST")"
version="$(sed -nE 's/^ *MARKETING_VERSION: *"?([0-9.]+)"?.*/\1/p' project.yml | head -1)"
[[ -n "$version" ]] || fail "could not read MARKETING_VERSION from project.yml"
# Apple closes a version number once it approves it, so past project.yml's own the kit counts up (1.1, then 1.1.1).
version="$(kit store next-version --bundle-id "$BUNDLE_ID" --project "$version" --config "$APPLE_DISTRIBUTION_KIT_CONFIG")" \
  || fail "could not work out the next version number: $version"

# 1. The next build number.
if [[ -n "${GATEFOLD_BUILD_NUMBER:-}" ]]; then
  [[ "$GATEFOLD_BUILD_NUMBER" =~ ^[0-9]+$ ]] || fail "GATEFOLD_BUILD_NUMBER must be a number"
  build="$GATEFOLD_BUILD_NUMBER"
else
  # Counts what Apple is still taking in too: another run, or this run's earlier attempt, can have sent it minutes ago.
  build="$(lane number)"
fi
[[ "$build" =~ ^[0-9]+$ ]] || fail "resolved build number is not a number"
echo "Building Gatefold $version ($build) from $(git rev-parse --short HEAD)"

# 2. Archive and export, signed manually with the imported identity.
xcodegen generate
xcodebuild archive -disablePackageRepositoryCache -project Gatefold.xcodeproj -scheme Gatefold -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$out/Gatefold.xcarchive" \
  -xcconfig "$GATEFOLD_SIGNING_XCCONFIG" CURRENT_PROJECT_VERSION="$build" MARKETING_VERSION="$version" GATEFOLD_PUBLISHED=YES > "$out/archive.log" 2>&1 \
  || { tail -80 "$out/archive.log"; fail "archive failed"; }
xcodebuild -exportArchive -archivePath "$out/Gatefold.xcarchive" -exportPath "$out/export" \
  -exportOptionsPlist "$GATEFOLD_EXPORT_OPTIONS_PLIST" > "$out/export.log" 2>&1 \
  || { tail -80 "$out/export.log"; fail "export failed"; }
ipa="$out/export/Gatefold.ipa"
[[ -f "$ipa" ]] || fail "no IPA at $ipa"
ipa_build="$(unzip -p "$ipa" 'Payload/*.app/Info.plist' | plutil -extract CFBundleVersion raw -o - - 2>/dev/null || true)"
[[ "$ipa_build" == "$build" ]] || fail "the IPA is build ${ipa_build:-unknown}, expected $build"
ipa_published="$(unzip -p "$ipa" 'Payload/*.app/Info.plist' | plutil -extract GatefoldPublished raw -o - - 2>/dev/null || true)"
[[ "$ipa_published" == YES ]] || fail "the IPA isn't marked as published (GATEFOLD_PUBLISHED), so its copies would report nothing"
shasum -a 256 "$ipa" | tee "$out/Gatefold.ipa.sha256"

# 3. Upload, without altool's own hour-long wait: step 4 judges the build by its processing state. A non-zero exit from
# altool is a failed upload, except when the build did reach App Store Connect: in run 43318514534 it answered three 500s,
# and altool logged "UPLOAD SUCCEEDED" with a delivery UUID and exited 1 (gatefold#337).
upload_ok=true
kit xcode run --kind altool-upload --mode apply --feel-later --no-wait --why "$KIT_WHY" --package-path "$ipa" --platform ios \
  --api-key "$key_id" --api-issuer "$issuer_id" --p8-file-path "$key_path" \
  --provider-public-id "$provider_id" --json > "$out/altool-upload.raw" || upload_ok=false
# Keep the key and issuer IDs, in the argv or in altool's own output, out of the log and the published artifact.
jq --arg k "$key_id" --arg i "$issuer_id" \
  'def scrub: reduce ([$k, $i][] | select(length > 0)) as $s (.; split($s) | join("[REDACTED]"));
   del(.command, .argv, .args) | if type == "object" then (.stdout, .stderr) |= (if type == "string" then scrub else . end) else . end' \
  "$out/altool-upload.raw" > "$out/altool-upload.json" 2>/dev/null \
  || { : > "$out/altool-upload.json"; [[ "$upload_ok" == false ]] || fail "the kit's upload answer is not JSON"; }
: > "$out/altool-upload.raw"
if [[ "$upload_ok" == false ]]; then
  cat "$out/altool-upload.json"
  upload_log="$(jq -r '[.stdout, .stderr] | map(strings) | join("\n")' "$out/altool-upload.json" 2>/dev/null || true)"
  delivery="$(sed -nE 's/^Delivery UUID: ([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})[[:space:]]*$/\1/p' <<< "$upload_log" | tail -1)"
  if grep -q '^UPLOAD SUCCEEDED' <<< "$upload_log" && ! grep -q 'UPLOAD FAILED' <<< "$upload_log" && [[ -n "$delivery" ]]; then
    printf '%s\n' "$delivery" > "$out/delivery-uuid.txt"
    echo "::warning title=altool exited non-zero after delivering::altool logged UPLOAD SUCCEEDED (delivery $delivery) but exited non-zero; App Store Connect's processing state decides (gatefold#337)."
  else
    fail "upload failed"
  fi
fi
# Last, so only a build that is with Apple goes on to testers.
{ echo "build=$build"; echo "version=$version"; } >> "${GITHUB_OUTPUT:-/dev/null}"
echo "Build $build is with Apple. It goes to testers once Ouro Feel has passed on this commit."
}

give_to_testers() {
needs GATEFOLD_BUILD_NUMBER GATEFOLD_VERSION GATEFOLD_WHATS_NEW_FILE
[[ -s "$GATEFOLD_WHATS_NEW_FILE" ]] || fail "the What's New file is empty"
(( $(wc -m < "$GATEFOLD_WHATS_NEW_FILE") <= 4000 )) || fail "What's New is over App Store Connect's 4000 characters"
build="$GATEFOLD_BUILD_NUMBER" version="$GATEFOLD_VERSION"
# The upload didn't ask, because Ouro Feel was still running. This reads every phone's newest result on this commit, from any run.
not_felt="$(node --input-type=module -e '
  import { spawnSync } from "node:child_process";
  const { missingFeelRun } = await import(process.argv[1]);
  const run = async ([command, ...args]) => {
    const { status, stdout, stderr } = spawnSync(command, args, { encoding: "utf8", maxBuffer: 1e8 });
    return { exitCode: status ?? 1, stdout: stdout ?? "", stderr: stderr ?? "" };
  };
  console.log(await missingFeelRun(run, undefined, (text) => console.error(`::warning::${text}`)) ?? "");
' "$(dirname "$APPLE_DISTRIBUTION_KIT_BIN")/feel-run.js")"
[[ -z "$not_felt" ]] || fail "$not_felt Nobody was given build $build."
asc_get --path /v1/apps --query "filter[bundleId]=$BUNDLE_ID" --query limit=1 > "$out/asc-app.json"
app_id="$(jq -r '.result.data[0].id // empty' "$out/asc-app.json")"
[[ -n "$app_id" ]] || fail "no App Store Connect app for $BUNDLE_ID"

# 4. Wait for processing (up to an hour).
build_id=""
for attempt in $(seq 1 120); do
  asc_get --path /v1/builds --query "filter[app]=$app_id" --query "filter[version]=$build" \
    --query "filter[preReleaseVersion.version]=$version" --query limit=5 > "$out/asc-build-poll.json" || true
  state="$(jq -r '[.result.data[]?.attributes.processingState] | unique | join(",")' "$out/asc-build-poll.json" 2>/dev/null || true)"
  build_id="$(jq -r '.result.data[]? | select(.attributes.processingState == "VALID") | .id' "$out/asc-build-poll.json" 2>/dev/null | head -1)"
  [[ -n "$build_id" ]] && break
  [[ "$state" == *FAILED* || "$state" == *INVALID* ]] && fail "App Store Connect processing ended $state"
  echo "build $build not processed yet (state=${state:-not listed}, check $attempt/120)"
  sleep 30
done
[[ -n "$build_id" ]] || fail "build $build was not processed within an hour"
date -u +%FT%TZ > "$out/processed-at.txt"
echo "Build $build is processed ($build_id)"

# 5. Group, What's New, export compliance and, unless 5a turns it off, the tester notification, through the kit.
asc_get --path "/v1/builds/$build_id/buildBetaDetail" > "$out/asc-build-beta-detail.json"
detail_id="$(jq -r '.result.data.id // empty' "$out/asc-build-beta-detail.json")"
[[ -n "$detail_id" ]] || fail "no build beta detail for $build_id"
asc_get --path "/v1/apps/$app_id/betaGroups" --query limit=200 > "$out/asc-beta-groups.json"
group_id="$(jq -r --arg name "$GROUP_NAME" '.result.data[]? | select(.attributes.name == $name) | .id' "$out/asc-beta-groups.json" | head -1)"
[[ -n "$group_id" ]] || fail "no TestFlight group named $GROUP_NAME"
notes="$(cat "$GATEFOLD_WHATS_NEW_FILE")"
jq --arg notes "$notes" '(.channels[] | select(.id == "ios-testflight") | .testflight.build.whatsNew) = $notes' \
  "$MANIFEST" > "$out/apple-distribution.release.json"

# 5a. No TestFlight push for internal-only builds: Ari hears about each build from Slugger, and his phone should hear
# only from Slugger. When every group the build goes to is internal (in the manifest and in App Store Connect),
# autoNotifyEnabled goes off before the build joins its group, and the kit is told not to turn it back on or send
# the tester notification. A build that also goes to an external group keeps TestFlight's push.
external_groups="$(jq -r '[.channels[] | select(.id == "ios-testflight") | .testflight.groups[] | select(.type != "internal") | .name] | join(", ")' "$MANIFEST")"
group_internal="$(jq -r --arg id "$group_id" '.result.data[]? | select(.id == $id) | .attributes.isInternalGroup' "$out/asc-beta-groups.json")"
[[ "$group_internal" == "true" ]] || external_groups="${external_groups:+$external_groups, }$GROUP_NAME (App Store Connect calls it external)"
auto_notify=true
if [[ -z "$external_groups" ]]; then
  # A rerun's build may already be in its group, and so already announced; then a failed PATCH changes nothing.
  asc_get --path "/v1/betaGroups/$group_id/builds" --query limit=200 > "$out/asc-group-builds-before.json"
  distributed="$(jq -r --arg id "$build_id" 'any(.result.data[]?; .id == $id)' "$out/asc-group-builds-before.json")"
  if node scripts/asc-build-auto-notify.mjs "$APPLE_DISTRIBUTION_KIT_BIN" "$APPLE_DISTRIBUTION_KIT_CONFIG" "$detail_id" false \
    > "$out/asc-auto-notify-off.json"; then
    auto_notify=false
    echo "TestFlight's new-build push is off for build $build (HTTP $(jq -r .status "$out/asc-auto-notify-off.json"))"
  elif [[ "$distributed" == "true" ]]; then
    echo "::warning title=TestFlight push not turned off::Build $build is already in $GROUP_NAME, and turning off its push failed: $(jq -c . "$out/asc-auto-notify-off.json" 2>/dev/null)"
  else
    cat "$out/asc-auto-notify-off.json" >&2 || true
    fail "could not turn off TestFlight's new-build push for build $build; not publishing it"
  fi
  jq '(.channels[] | select(.id == "ios-testflight") | .testflight.build) |= (.autoNotifyEnabled = false | .notifyTesters = false)' \
    "$out/apple-distribution.release.json" > "$out/apple-distribution.release.json.tmp"
  mv "$out/apple-distribution.release.json.tmp" "$out/apple-distribution.release.json"
else
  echo "TestFlight's new-build push stays on for build $build: it also goes to $external_groups"
fi
for mode in dry-run apply; do
  kit testflight publish --mode "$mode" --why "$KIT_WHY" --manifest "$out/apple-distribution.release.json" --channel ios-testflight \
    --app-id "$app_id" --build-id "$build_id" --build-beta-detail-id "$detail_id" \
    --group-id "$GROUP_NAME=$group_id" --artifact "$out/testflight-publish-$mode.json" \
    --config "$APPLE_DISTRIBUTION_KIT_CONFIG" --json > "$out/testflight-publish-$mode-output.json" \
    || { cat "$out/testflight-publish-$mode-output.json"; fail "testflight publish $mode failed"; }
done

# 6. Read back: the group lists the build, it is in beta testing, the notes are ours, and the
# tester is in the group.
in_group="false"
for _ in $(seq 1 20); do
  asc_get --path "/v1/betaGroups/$group_id/builds" --query limit=200 > "$out/asc-group-builds.json"
  in_group="$(jq -r --arg id "$build_id" 'any(.result.data[]?; .id == $id)' "$out/asc-group-builds.json")"
  [[ "$in_group" == "true" ]] && break
  sleep 15
done
[[ "$in_group" == "true" ]] || fail "$GROUP_NAME does not list build $build"
internal_state=""
for _ in $(seq 1 20); do
  asc_get --path "/v1/buildBetaDetails/$detail_id" > "$out/asc-build-beta-detail-after.json"
  internal_state="$(jq -r '.result.data.attributes.internalBuildState // empty' "$out/asc-build-beta-detail-after.json")"
  [[ "$internal_state" == "IN_BETA_TESTING" ]] && break
  sleep 15
done
[[ "$internal_state" == "IN_BETA_TESTING" ]] || fail "build $build is ${internal_state:-in no state}, not IN_BETA_TESTING"
if [[ "$auto_notify" == false ]]; then
  [[ "$(jq -r '.result.data.attributes.autoNotifyEnabled' "$out/asc-build-beta-detail-after.json")" == "false" ]] \
    || fail "build $build has TestFlight's new-build push on after publishing"
fi
asc_get --path "/v1/builds/$build_id/betaBuildLocalizations" > "$out/asc-notes.json"
jq -e --arg want "$notes" 'any(.result.data[]?; .attributes.locale == "en-US" and ((.attributes.whatsNew // "") | gsub("^\\s+|\\s+$"; "")) == ($want | gsub("^\\s+|\\s+$"; "")))' \
  "$out/asc-notes.json" > /dev/null || fail "What's New on build $build does not match"
if [[ -n "${GATEFOLD_TESTFLIGHT_TESTER:-}" ]]; then
  asc_get --path /v1/betaTesters --query "filter[email]=$GATEFOLD_TESTFLIGHT_TESTER" --query "filter[betaGroups]=$group_id" \
    --query 'fields[betaTesters]=state' | jq '{testersMatched: (.result.data | length)}' > "$out/tester-check.json"
  [[ "$(jq -r .testersMatched "$out/tester-check.json")" != "0" ]] || fail "the tester is not in $GROUP_NAME"
  testers=1
else
  # Only the count is kept: the answer holds testers' names and emails, and artifacts are public.
  testers="$(asc_get --path "/v1/betaGroups/$group_id/betaTesters" --query limit=200 | jq -r '.result.data | length')"
  (( testers > 0 )) || fail "$GROUP_NAME has no testers"
fi

jq -n --arg sourceSha "$(git rev-parse HEAD)" --arg version "$version" --arg buildNumber "$build" \
  --arg buildId "$build_id" --arg groupName "$GROUP_NAME" --arg groupId "$group_id" \
  --arg internalBuildState "$internal_state" --arg uploadedAt "$(jq -r '[.result.data[]? | select(.attributes.processingState == "VALID") | .attributes.uploadedDate][0] // empty' "$out/asc-build-poll.json")" \
  --arg processedAt "$(cat "$out/processed-at.txt")" --arg availableAt "$(date -u +%FT%TZ)" \
  --argjson testerCheck "$testers" --argjson autoNotifyEnabled "$auto_notify" \
  '{sourceSha:$sourceSha, version:$version, buildNumber:$buildNumber, buildId:$buildId, groupName:$groupName,
    groupId:$groupId, internalBuildState:$internalBuildState, uploadedAt:$uploadedAt, processedAt:$processedAt,
    availableAt:$availableAt, testersChecked:$testerCheck, autoNotifyEnabled:$autoNotifyEnabled}' | tee "$out/testflight-publish-summary.json"
echo "build=$build" >> "${GITHUB_OUTPUT:-/dev/null}"
echo "Gatefold $version ($build) is in $GROUP_NAME with its notes, in beta testing."
}

case "${1:-}" in
  build) send_build ;;
  testers) give_to_testers ;;
  *) fail "say which half: build or testers" ;;
esac
