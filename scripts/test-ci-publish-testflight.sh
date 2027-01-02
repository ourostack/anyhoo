#!/usr/bin/env bash
# Offline test of scripts/ci-publish-testflight.sh's two halves, its upload step (gatefold#337) and its TestFlight push switch
# (5a) against a fake kit, xcodebuild, xcodegen, unzip and plutil: no network, no App Store Connect, no secrets.
#   bash scripts/test-ci-publish-testflight.sh
# The fake kit answers the upload with FAKE_UPLOAD_EXIT, FAKE_UPLOAD_STDOUT and FAKE_UPLOAD_STDERR, and a build
# lookup by number with one build in FAKE_PROCESSING (none when it is "none"). Step 5's first App Store Connect call prints "FAKE: reached step 5" and fails, so a run that
# got past the poll is told apart from one that stopped before it.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
mkdir -p "$work/bin"
# Stand-ins for the key config's values; none may appear in the script's output or its artifacts.
KEY_ID="FAKEKEYID0123" ISSUER_ID="fake-issuer-0000-1111" KEY_PATH="$work/AuthKey_FAKE.p8"
printf 'fake key\n' > "$KEY_PATH"
printf '{"keyId":"%s","issuerId":"%s","privateKeyPath":"%s"}\n' "$KEY_ID" "$ISSUER_ID" "$KEY_PATH" > "$work/asc.json"
printf 'Fixed a thing.\n' > "$work/whats-new.txt"

cat > "$work/bin/node" <<'FAKE'
#!/usr/bin/env bash
# Fake `node <kit> ...`: the kit's JSON answers. Fake `node scripts/asc-build-auto-notify.mjs ...`: the PATCH,
# answering FAKE_PATCH_STATUS.
if [[ "$1" == */asc-build-auto-notify.mjs ]]; then
  echo "auto-notify $4 $5" >> "$FAKE/kit-calls"
  [[ "$2" == fake-cli.js && -f "$3" ]] || { echo "fake auto-notify: bad kit or config" >&2; exit 2; }
  if [ "$FAKE_PATCH_STATUS" = 200 ]; then
    echo "$5" > "$FAKE/auto-notify"
    echo "{\"detailId\":\"$4\",\"status\":200,\"autoNotifyEnabled\":$5}"
  else
    echo "{\"detailId\":\"$4\",\"status\":$FAKE_PATCH_STATUS,\"code\":\"fake\",\"message\":\"fake failure\"}"
    exit 1
  fi
  exit 0
fi
if [ "$1" = --input-type=module ]; then echo "${FAKE_NOT_FELT:-}"; exit; fi
if [[ "$1" == */testflight/lane.mjs ]]; then
  [ "$BUNDLE_ID" = bot.ouro.gatefold ] || exit 2
  case "$2" in
    held-back) [ -z "${FAKE_GETS_EVERY_BUILD:-}" ] || { echo "error: Nothing was sent: Apple gives every build to Gatefold Internal" >&2; exit 1; } ;;
    number) echo "$FAKE_BUILD" ;;
  esac
  exit
fi
shift
echo "$*" >> "$FAKE/kit-calls"
# The kit refuses a command other people see without --why and its reason (needs-why, exit 2), as the real one does:
# run 51355257840 built build 130 and its upload was refused for it.
case "$1 $2" in
  "xcode run"|"testflight publish")
    [[ " $* " =~ \ --why\ [^-] ]] || { echo '{"error":{"code":"needs-why","exit":2}}'; exit 2; } ;;
esac
# It sends a build that Ouro Feel hasn't passed only to a caller that says it holds the build back.
[[ "$1 $2" != "xcode run" || " $* " == *" --feel-later "* ]] || { echo '{"error":{"message":"Ouro Feel has not run"}}'; exit 1; }
case "$1 $2" in
  "asc get")
    # With FAKE_STEP5 unset, step 5's first call fails. With it set, step 5 and the read-back get answers: the
    # group is internal unless FAKE_GROUP_INTERNAL=false, and lists the build once published or with FAKE_IN_GROUP=1.
    if [ -n "${FAKE_STEP5:-}" ]; then
      case "$*" in
        *"--path /v1/builds/fake-build/buildBetaDetail "*) echo '{"ok":true,"result":{"data":{"id":"fake-detail"}}}'; exit 0 ;;
        *"--path /v1/apps/fake-app/betaGroups "*)
          echo "{\"ok\":true,\"result\":{\"data\":[{\"id\":\"fake-group\",\"attributes\":{\"name\":\"Gatefold Internal\",\"isInternalGroup\":${FAKE_GROUP_INTERNAL:-true}}}]}}"; exit 0 ;;
        *"--path /v1/betaGroups/fake-group/builds "*)
          if [ -f "$FAKE/published" ] || [ "${FAKE_IN_GROUP:-}" = 1 ]; then echo '{"ok":true,"result":{"data":[{"id":"fake-build"}]}}'
          else echo '{"ok":true,"result":{"data":[]}}'; fi; exit 0 ;;
        *"--path /v1/buildBetaDetails/fake-detail "*)
          echo "{\"ok\":true,\"result\":{\"data\":{\"id\":\"fake-detail\",\"attributes\":{\"internalBuildState\":\"IN_BETA_TESTING\",\"autoNotifyEnabled\":$(cat "$FAKE/auto-notify" 2>/dev/null || echo true)}}}}"; exit 0 ;;
        *"--path /v1/builds/fake-build/betaBuildLocalizations "*)
          echo '{"ok":true,"result":{"data":[{"attributes":{"locale":"en-US","whatsNew":"Fixed a thing."}}]}}'; exit 0 ;;
        *"--path /v1/betaGroups/fake-group/betaTesters "*) echo '{"ok":true,"result":{"data":[{"id":"t"}]}}'; exit 0 ;;
      esac
    fi
    case "$*" in
      *"--path /v1/apps "*) echo '{"ok":true,"result":{"data":[{"id":"fake-app"}]}}' ;;
      *"filter[version]="*)
        echo poll >> "$FAKE/polls"
        [ "$FAKE_PROCESSING" = none ] && { echo '{"ok":true,"result":{"data":[]}}'; exit 0; }
        echo "{\"ok\":true,\"result\":{\"data\":[{\"id\":\"fake-build\",\"attributes\":{\"processingState\":\"$FAKE_PROCESSING\",\"uploadedDate\":\"$FAKE_UPLOADED\"}}]}}" ;;
      *) echo "FAKE: reached step 5" >&2; echo '{"ok":false,"error":"fake"}'; exit 1 ;;
    esac ;;
  "xcode run")
    # The kit's answer carries the argv, key and issuer IDs included, as the real one does.
    jq -n --arg stdout "$FAKE_UPLOAD_STDOUT" --arg stderr "$FAKE_UPLOAD_STDERR" --argjson code "$FAKE_UPLOAD_EXIT" \
      --arg argv "$*" '{ok: ($code == 0), mode: "apply", command: ($argv | split(" ")), exitCode: $code, stdout: $stdout, stderr: $stderr}'
    exit "$FAKE_UPLOAD_EXIT" ;;
  "testflight publish")
    # Keeps the manifest it was given; apply does what the real kit does with the manifest's autoNotifyEnabled.
    mode="$(sed -nE 's/.*--mode ([a-z-]+).*/\1/p' <<< "$*")" manifest="$(sed -nE 's/.*--manifest ([^ ]+).*/\1/p' <<< "$*")"
    cp "$manifest" "$FAKE/publish-manifest-$mode.json"
    if [ "$mode" = apply ]; then
      touch "$FAKE/published"
      jq -r '.channels[0].testflight.build.autoNotifyEnabled // empty' "$manifest" > "$FAKE/auto-notify.next"
      [ -s "$FAKE/auto-notify.next" ] && cp "$FAKE/auto-notify.next" "$FAKE/auto-notify"
    fi
    echo '{"ok":true}' ;;
  "store next-version") echo 9.9.1 ;;
  *) echo "fake kit: unexpected $*" >&2; exit 2 ;;
esac
FAKE
cat > "$work/bin/xcodebuild" <<'FAKE'
#!/usr/bin/env bash
# Fake xcodebuild: the archive only notes its arguments; the export writes an IPA where -exportPath says.
echo "$*" >> "$FAKE/xcodebuild-calls"
while [ $# -gt 0 ]; do
  if [ "$1" = -exportPath ]; then mkdir -p "$2" && echo fake-ipa > "$2/Gatefold.ipa"; fi
  shift
done
FAKE
printf '#!/usr/bin/env bash\ntrue\n' > "$work/bin/xcodegen"
printf '#!/usr/bin/env bash\necho fake-plist\n' > "$work/bin/unzip"
cat > "$work/bin/plutil" <<'FAKE'
#!/usr/bin/env bash
# Fake plutil: the IPA's CFBundleVersion, or its mark: YES when the archive was asked for it.
cat > /dev/null
if [ "$2" = GatefoldPublished ]; then grep -q "^archive .* GATEFOLD_PUBLISHED=YES" "$FAKE/xcodebuild-calls" && [ -z "${FAKE_UNMARKED:-}" ] && echo YES
else echo "$FAKE_BUILD"; fi
FAKE
chmod +x "$work/bin/"*

fails=0
# run <name> <upload exit> <processing state> <altool's stderr>: runs the build half and, when it sent a build, the testers
# half with what the first one gave, as the workflow does; their output is in $work/<name>.
run() {
  local name="$1" half
  export FAKE="$work/$name.fake"
  mkdir -p "$FAKE"
  for half in build testers; do
    ( if [ "$half" = testers ]; then
        export GATEFOLD_BUILD_NUMBER GATEFOLD_VERSION
        GATEFOLD_BUILD_NUMBER="$(sed -n 's/^build=//p' "$work/$name.github-output")" GATEFOLD_VERSION="$(sed -n 's/^version=//p' "$work/$name.github-output")"
      fi
      FAKE_UPLOAD_EXIT="$2" FAKE_PROCESSING="$3" FAKE_UPLOAD_STDERR="$4" FAKE_UPLOAD_STDOUT="" FAKE_BUILD=28 \
      FAKE_UPLOADED=2026-11-12T14:28:56-08:00 PATH="$work/bin:$PATH" GITHUB_OUTPUT="$work/$name.github-output" \
      APPLE_DISTRIBUTION_KIT_BIN=fake-cli.js APPLE_DISTRIBUTION_KIT_CONFIG="$work/asc.json" KIT_WHY="a test's reason" \
      GATEFOLD_SIGNING_XCCONFIG=fake.xcconfig GATEFOLD_EXPORT_OPTIONS_PLIST=fake.plist \
      GATEFOLD_WHATS_NEW_FILE="$work/whats-new.txt" GATEFOLD_ARTIFACT_DIR="$work/$name.out" \
      bash "$here/ci-publish-testflight.sh" "$half" >> "$work/$name" 2>&1 )
    echo "$?" > "$work/$name.exit"
    [ "$half" = testers ] || cp "$FAKE/kit-calls" "$FAKE/build-calls" 2>/dev/null
    [ "$(cat "$work/$name.exit")" = 0 ] || break
  done
}
ok() { echo "ok - $1"; }
bad() { echo "not ok - $1"; sed 's/^/    /' "$work/$2"; fails=$((fails + 1)); }
# expect <name> <description> <grep pattern the output must hold> [<pattern it must not hold>...]
expect() {
  local name="$1" what="$2" want="$3"; shift 3
  grep -q -- "$want" "$work/$name" || { bad "$what (no \"$want\")" "$name"; return; }
  local not
  for not in "$@"; do grep -q -- "$not" "$work/$name" && { bad "$what (has \"$not\")" "$name"; return; }; done
  [ "$(cat "$work/$name.exit")" != 0 ] || { bad "$what (exited 0; step 5's fake should fail it)" "$name"; return; }
  # The key and issuer IDs stay out of the log and the artifacts.
  if grep -rqF -e "$KEY_ID" -e "$ISSUER_ID" -e "$KEY_PATH" "$work/$name" "$work/$name.out"; then bad "$what (leaked the key or issuer ID)" "$name"; return; fi
  ok "$what"
}
polled() { [ -s "$work/$1.fake/polls" ]; }

# Run 43318514534's own stderr, shortened: 500s, then the success line and the delivery UUID. A made-up DEBUG line
# names the fake key and issuer IDs, which the script must scrub from what it prints and keeps.
delivered=$'Running altool at path \'/Applications/Xcode_27.1.app/Contents/SharedFrameworks/ContentDelivery.framework/Resources/altool\'...\n\n2026-11-12 22:27:20.001 DEBUG: [ContentDelivery] API key FAKEKEYID0123, issuer fake-issuer-0000-1111\n2026-11-12 22:27:23.496 ERROR: [ContentDelivery.Uploader.753CC8EBC0] CHANGE UPLOAD STATE TO COMPLETE (UPLOADING ASSET DESCRIPTION): received status code 500; internal server error. (7NF5LZ3LK6IJFLQIDES6CHH43E) (500)\n2026-11-12 22:28:55.029 ERROR: [ContentDelivery.Uploader.753CC8D3C0] CHANGE UPLOAD STATE TO COMPLETE (): received status code 500; internal server error. (PB6O5HGYM44NFZBVFOP7L7QW7U) (500)\n2026-11-12 22:28:55.986  INFO: [ContentDelivery.Uploader.753CC8D3C0] \n==========================================\nUPLOAD SUCCEEDED with no errors\nDelivery UUID: 1ff41b62-e50a-4179-a851-cbd916ff509d\nTransferred 22866961 bytes in 16.193 seconds (1.4MB/s, 11.297Mbps)\n==========================================\n'
failed=$'Running altool at path \'/Applications/Xcode_27.1.app/Contents/SharedFrameworks/ContentDelivery.framework/Resources/altool\'...\n\n2026-11-12 22:27:23.496 ERROR: [ContentDelivery.Uploader.753CC8EBC0] CHANGE UPLOAD STATE TO COMPLETE (UPLOADING ASSET DESCRIPTION): received status code 500; internal server error. (7NF5LZ3LK6IJFLQIDES6CHH43E) (500)\n'
uuid_only=$'2026-11-12 22:28:55.029 ERROR: [ContentDelivery.Uploader.753CC8D3C0] CHANGE UPLOAD STATE TO COMPLETE (): received status code 500; internal server error. (PB6O5HGYM44NFZBVFOP7L7QW7U) (500)\nDelivery UUID: 1ff41b62-e50a-4179-a851-cbd916ff509d\n'
then_failed="$delivered"$'UPLOAD FAILED with 1 error\n'
no_uuid=$'==========================================\nUPLOAD SUCCEEDED with no errors\n==========================================\n'

run delivered-exit-1 1 VALID "$delivered"
expect delivered-exit-1 "UPLOAD SUCCEEDED and a delivery UUID, then exit 1: goes on to the poll, which finds it VALID" \
  "Build 28 is processed (fake-build)" "upload failed"
grep -q "FAKE: reached step 5" "$work/delivered-exit-1" || bad "  ...and reaches step 5" delivered-exit-1
grep -qx 1ff41b62-e50a-4179-a851-cbd916ff509d "$work/delivered-exit-1.out/delivery-uuid.txt" 2>/dev/null \
  || bad "  ...and keeps the delivery UUID" delivered-exit-1

FAKE_UNMARKED=1 run unmarked 0 VALID ""
expect unmarked "an app without the published mark, whose copies would report nothing: never uploaded" \
  "the IPA isn't marked as published" "is processed"

run delivered-exit-1-invalid 1 INVALID "$delivered"
expect delivered-exit-1-invalid "UPLOAD SUCCEEDED, then exit 1, then processing INVALID: fails at the poll" \
  "App Store Connect processing ended INVALID" "upload failed" "is processed"

run failed-exit-1 1 VALID "$failed"
expect failed-exit-1 "no UPLOAD SUCCEEDED and exit 1: fails with \"upload failed\" before the poll" \
  "ci-publish-testflight: upload failed" "is processed"
polled failed-exit-1 && bad "  ...and never polls" failed-exit-1

run no-uuid-exit-1 1 VALID "$no_uuid"
expect no-uuid-exit-1 "UPLOAD SUCCEEDED with no delivery UUID and exit 1: fails with \"upload failed\"" \
  "ci-publish-testflight: upload failed" "is processed"
polled no-uuid-exit-1 && bad "  ...and never polls" no-uuid-exit-1

run uuid-only-exit-1 1 VALID "$uuid_only"
expect uuid-only-exit-1 "a delivery UUID with no UPLOAD SUCCEEDED and exit 1: fails with \"upload failed\"" \
  "ci-publish-testflight: upload failed" "is processed"
polled uuid-only-exit-1 && bad "  ...and never polls" uuid-only-exit-1

run then-failed-exit-1 1 VALID "$then_failed"
expect then-failed-exit-1 "UPLOAD SUCCEEDED and a UUID, then UPLOAD FAILED, and exit 1: fails with \"upload failed\"" \
  "ci-publish-testflight: upload failed" "is processed"
polled then-failed-exit-1 && bad "  ...and never polls" then-failed-exit-1

duplicate=$'2026-11-12 23:36:45.726 ERROR: [ContentDelivery.Uploader.7C30C713C0] The bundle version must be higher than the previously uploaded version: 28.\n      code : ENTITY_ERROR.ATTRIBUTE.INVALID.DUPLICATE\n'
run duplicate 1 VALID "$duplicate"
expect duplicate "a number another upload took: fails with \"upload failed\", and its build never goes to testers as this one" \
  "ci-publish-testflight: upload failed" "is processed"
[ -s "$work/duplicate.github-output" ] && bad "  ...and names no build for testers" duplicate

FAKE_GETS_EVERY_BUILD=1 run gets-every-build 0 VALID ""
expect gets-every-build "a group that Apple gives every build, so before Ouro Feel has passed: nothing is built or sent" \
  "Apple gives every build to Gatefold Internal" "Building Gatefold" "is with Apple"

run delivered-exit-0 0 VALID "$delivered"
expect delivered-exit-0 "exit 0: goes on to the poll as before" "Build 28 is processed (fake-build)" "upload failed" "::warning"

# Step 5a: TestFlight's new-build push. run5 <name> <PATCH status> [<env>...]: a whole publish (upload exit 0,
# processed), with step 5 answered.
run5() { ( export FAKE_STEP5=1 FAKE_PATCH_STATUS="$2" "${@:3}"; run "$1" 0 VALID "" ); }
manifest_build() { jq -c '.channels[0].testflight.build | {autoNotifyEnabled, notifyTesters}' "$work/$1.fake/publish-manifest-apply.json" 2>/dev/null; }
no_leak() { ! grep -rqF -e "$KEY_ID" -e "$ISSUER_ID" -e "$KEY_PATH" "$work/$1" "$work/$1.out"; }

run5 push-off 200
if [ "$(cat "$work/push-off.exit")" = 0 ] \
  && grep -q "TestFlight's new-build push is off for build 28 (HTTP 200)" "$work/push-off" \
  && patch_line="$(grep -n '^auto-notify fake-detail false$' "$work/push-off.fake/kit-calls" | cut -d: -f1)" \
  && apply_line="$(grep -n 'testflight publish --mode apply' "$work/push-off.fake/kit-calls" | cut -d: -f1)" \
  && [ -n "$patch_line" ] && [ -n "$apply_line" ] && (( patch_line < apply_line )) \
  && [ "$(manifest_build push-off)" = '{"autoNotifyEnabled":false,"notifyTesters":false}' ] \
  && ! grep -q "testflight publish\|betaGroups" "$work/push-off.fake/build-calls" \
  && grep -qx "build=28" "$work/push-off.github-output" \
  && [ "$(jq -r .autoNotifyEnabled "$work/push-off.out/testflight-publish-summary.json")" = false ] && no_leak push-off; then
  ok "an internal-only build: sent to nobody by the build half, push turned off before it joins the group, and the kit neither turns it on nor notifies"
else bad "an internal-only build: sent to nobody by the build half, push turned off before it joins the group, and the kit neither turns it on nor notifies" push-off; fi

run5 push-off-fails 500
if [ "$(cat "$work/push-off-fails.exit")" != 0 ] \
  && grep -q "could not turn off TestFlight's new-build push for build 28; not publishing it" "$work/push-off-fails" \
  && grep -q '"status":500' "$work/push-off-fails" && [ ! -e "$work/push-off-fails.fake/published" ]; then
  ok "a failed PATCH on a build not yet in its group: the publish fails loudly and never publishes"
else bad "a failed PATCH on a build not yet in its group: the publish fails loudly and never publishes" push-off-fails; fi

run5 push-off-fails-distributed 500 FAKE_IN_GROUP=1
if [ "$(cat "$work/push-off-fails-distributed.exit")" = 0 ] \
  && grep -q "::warning title=TestFlight push not turned off::Build 28 is already in Gatefold Internal" "$work/push-off-fails-distributed"; then
  ok "a failed PATCH on a build already in its group: logged as a warning, and the publish goes on"
else bad "a failed PATCH on a build already in its group: logged as a warning, and the publish goes on" push-off-fails-distributed; fi

run5 push-on-external 200 FAKE_GROUP_INTERNAL=false
if [ "$(cat "$work/push-on-external.exit")" = 0 ] \
  && grep -q "TestFlight's new-build push stays on for build 28: it also goes to Gatefold Internal (App Store Connect calls it external)" "$work/push-on-external" \
  && ! grep -q '^auto-notify' "$work/push-on-external.fake/kit-calls" \
  && [ "$(manifest_build push-on-external)" = '{"autoNotifyEnabled":true,"notifyTesters":true}' ]; then
  ok "a build that goes to an external group: push left on, no PATCH, the manifest unchanged"
else bad "a build that goes to an external group: push left on, no PATCH, the manifest unchanged" push-on-external; fi

run5 not-felt 200 FAKE_NOT_FELT="Ouro Feel failed on this commit: Anyhoo on iPhone SE."
if [ "$(cat "$work/not-felt.exit")" != 0 ] && [ ! -e "$work/not-felt.fake/published" ] \
  && grep -q "Ouro Feel failed on this commit: Anyhoo on iPhone SE. Nobody was given build 28." "$work/not-felt"; then
  ok "a commit that failed Ouro Feel on any phone: its build goes to nobody"
else bad "a commit that failed Ouro Feel on any phone: its build goes to nobody" not-felt; fi

if grep -q "^Building Gatefold 9.9.1 (28)" "$work/push-off" && grep -q "^archive .* MARKETING_VERSION=9.9.1" "$work/push-off.fake/xcodebuild-calls"; then
  ok "the app is built with the version number the kit gives, not project.yml's"
else bad "the app is built with the version number the kit gives, not project.yml's" push-off; fi

[ "$fails" = 0 ] || { echo "$fails failed (work dir $work)"; exit 1; }
echo "all passed"
