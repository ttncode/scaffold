#!/usr/bin/env bats
# common/install.sh is the source of truth `scaffold new` copies into a
# generated project — sourcing it here tests the same code sooner and for
# free, with no adapter generation anywhere in this suite.

setup() {
  load 'helpers/setup'
  source "${SCAFFOLD_ROOT}/common/install.sh"
  cd "$BATS_TEST_TMPDIR" || exit 1
}

@test "release_asset_id picks the asset's own id, not the uploader's" {
  # Measured document order: "id" (the asset's) precedes "name", and a second
  # "id" (the uploader's) follows it. One key per line, like the real API
  # response — a compact "id" and "name" sharing one line would put the
  # asset's own id ahead of "name" in the same grep match, masking the bug
  # this fixture exists to catch. A grep for the name that then takes the
  # next id yields 41898282 for every asset — a valid object that downloads
  # something else entirely, with no error anywhere.
  cat >release.fixture.json <<'INNER_EOF'
{
  "tag_name": "v0.2.1",
  "assets": [
    {
      "id": 548466515,
      "name": "compose.yaml",
      "uploader": { "id": 41898282, "login": "github-actions[bot]" }
    },
    {
      "id": 548466513,
      "name": "example.env",
      "uploader": { "id": 41898282, "login": "github-actions[bot]" }
    }
  ]
}
INNER_EOF
  run release_asset_id example.env <release.fixture.json
  assert_ok
  [ "$output" = "548466513" ]
}

@test "release_asset_id fails when the release has no such asset" {
  cat >release.empty.json <<'INNER_EOF'
{ "tag_name": "v0.2.1", "assets": [] }
INNER_EOF
  run release_asset_id compose.yaml <release.empty.json
  [ "$status" -ne 0 ]
  [[ "$output" == *"compose.yaml"* ]]
}

@test "fetch_release_asset uses the browser URL when no token is set" {
  # The public path must not change: no API call, no jq, no token. Asserting
  # api.github.com is absent, not just that the browser URL is present, is
  # what would catch a fetch that called both and quietly required a token
  # for every public client.
  mkdir -p stub
  cat >stub/curl <<'INNER_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${CURL_LOG}"
INNER_EOF
  chmod +x stub/curl
  CURL_LOG="${PWD}/curl.log" PATH="${PWD}/stub:${PATH}" \
    run fetch_release_asset compose.yaml ./out
  assert_ok
  run cat curl.log
  [[ "$output" == *"releases/latest/download/compose.yaml"* ]]
  [[ "$output" != *"api.github.com"* ]]
}

@test "fetch_release_asset uses the api asset endpoint when a token is set" {
  # A Bearer token on the browser URL returns 404 for a private repository,
  # so the endpoint has to change, not just the headers.
  mkdir -p stub2
  cat >stub2/curl <<'INNER_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${CURL_LOG}"
case "$*" in
  *releases/latest*) printf '{"assets":[{"id":42,"name":"compose.yaml"}]}' ;;
esac
INNER_EOF
  chmod +x stub2/curl
  CURL_LOG="${PWD}/curl2.log" GITHUB_TOKEN=t0ken PATH="${PWD}/stub2:${PATH}" \
    run fetch_release_asset compose.yaml ./out
  assert_ok
  run cat curl2.log
  [[ "$output" == *"releases/assets/42"* ]]
  [[ "$output" == *"application/octet-stream"* ]]
}

@test "require_private_tools requires jq only when a token is set" {
  # jq lands on a client's production host, so the public path must not
  # acquire a dependency it never needed.
  #
  # PATH is replaced with a directory holding no jq for both halves, not left
  # unmodified for this one: jq is always present on this project's own PATH,
  # so an unmodified PATH would stay green here even if the GITHUB_TOKEN gate
  # were deleted outright. Only a PATH where `command -v jq` would genuinely
  # fail proves the no-token case returns before that lookup ever runs.
  mkdir -p nojq
  PATH="${PWD}/nojq" run require_private_tools
  assert_ok

  # An exit-127 stub is still a match for `command -v jq`, and a
  # non-executable one is skipped in favor of whatever real jq sits later in
  # PATH — measured against this file's own dependency. Only replacing PATH
  # outright, with no directory in it holding jq, makes the lookup fail the
  # way a client host without jq installed actually would.
  GITHUB_TOKEN=t0ken PATH="${PWD}/nojq" run require_private_tools
  [ "$status" -ne 0 ]
  [[ "$output" == *"jq"* ]]
}

@test "start_stack logs in to ghcr only when a token is set" {
  # A package's ghcr visibility is separate from its repository's — a
  # private package refuses an anonymous pull with `unauthorized`. A public
  # client pulling a public image must never be asked to authenticate, so
  # the no-token half here must see no login at all.
  mkdir -p stub3
  cat >stub3/docker <<'INNER_EOF'
#!/usr/bin/env bash
[[ "$1" == login ]] && cat >/dev/null
printf '%s\n' "$*" >> "${DOCKER_LOG}"
INNER_EOF
  chmod +x stub3/docker

  DOCKER_LOG="${PWD}/d1.log" PATH="${PWD}/stub3:${PATH}" run start_stack
  assert_ok
  # The stub has to have run before "no login happened" means anything: if it
  # never did, d1.log does not exist, `cat` fails, and a bare `!= *login*`
  # against its error message passes while start_stack talked to a real
  # docker. Asserting what the stub did record is what closes that.
  [ -f d1.log ] ||
    {
      echo "the docker stub never ran — start_stack reached a real docker"
      false
    }
  run cat d1.log
  # pulled first: `up` alone keeps running a cached `latest` after a release
  [[ "$output" == *"compose pull"*"compose up"* ]]
  [[ "$output" != *"login"* ]]

  DOCKER_LOG="${PWD}/d2.log" GITHUB_TOKEN=t0ken PATH="${PWD}/stub3:${PATH}" run start_stack
  assert_ok
  run cat d2.log
  [[ "$output" == *"login ghcr.io"* ]]
  [[ "$output" == *"--password-stdin"* ]]
  # --password-stdin alone does not prove the token stayed off argv — an
  # implementation could keep that flag decoratively and still pass the token
  # as an argument beside it. Only checking the token's own value is absent
  # catches that.
  [[ "$output" != *"t0ken"* ]]
}

@test "fetch_release_asset with no token names GITHUB_TOKEN on failure" {
  # Without this the operator sees only curl's `(22) ... 404`, which reads as
  # "no such release" rather than "you are not signed in" — see the comment
  # on fetch_release_asset for why a private repository behaves that way.
  mkdir -p stub4
  cat >stub4/curl <<'INNER_EOF'
#!/usr/bin/env bash
exit 22
INNER_EOF
  chmod +x stub4/curl
  PATH="${PWD}/stub4:${PATH}" run fetch_release_asset compose.yaml ./out
  [ "$status" -ne 0 ]
  [[ "$output" == *"GITHUB_TOKEN"* ]]
  [[ "$output" == *"read:packages"* ]]
}

@test "fetch_release_asset with a token blames the token on failure, not its absence" {
  # A supplied token is the problem here, not a missing one — the no-token
  # hint above must not also appear, or an operator who already set
  # GITHUB_TOKEN is told to do what they already did.
  mkdir -p stub5
  cat >stub5/curl <<'INNER_EOF'
#!/usr/bin/env bash
case "$*" in
  *releases/latest*) printf '{"assets":[{"id":42,"name":"compose.yaml"}]}' ;;
  *) exit 22 ;;
esac
INNER_EOF
  chmod +x stub5/curl
  GITHUB_TOKEN=t0ken PATH="${PWD}/stub5:${PATH}" run fetch_release_asset compose.yaml ./out
  [ "$status" -ne 0 ]
  [[ "$output" == *"with the token given"* ]]
  [[ "$output" == *"read:packages"* ]]
  [[ "$output" != *"if this project is private"* ]]
}

@test "run_migrations survives a compose that is still writing when the match is found" {
  # `docker compose ... | grep -qx migrate` reads correctly and fails about one
  # run in seven: grep closes the pipe on its first match, compose dies of
  # SIGPIPE, and install.sh's own `set -o pipefail` reports the pipeline as
  # failed — so the stack refused to migrate, at random, naming a service that
  # was there. The stub keeps writing past the match to make that deterministic.
  mkdir -p stub6
  cat >stub6/docker <<'INNER_EOF'
#!/usr/bin/env bash
case "$*" in
  *"config --services"*)
    printf 'database\nmigrate\napi\n'
    # more than one pipe buffer past the match, so a reader that closes early
    # leaves this write to fail
    head -c 200000 /dev/zero | tr '\0' 'x'
    ;;
  *) printf 'ran: %s\n' "$*" >> "${DOCKER_LOG}" ;;
esac
INNER_EOF
  chmod +x stub6/docker

  DOCKER_LOG="${PWD}/d6.log" PATH="${PWD}/stub6:${PATH}" run run_migrations
  assert_ok
  [[ "$output" == *"running migrations"* ]]

  [ -f d6.log ] ||
    {
      echo "the docker stub never ran the migration"
      false
    }
  run cat d6.log
  [[ "$output" == *"run --rm migrate"* ]]
}

@test "a generated secret meets the common 32-character minimum" {
  printf 'DB_PASSWORD=changeme\nAUTH_SECRET=changeme\n' >.env
  run generate_service_passwords .env
  assert_ok
  local name value
  while IFS='=' read -r name value; do
    ((${#value} >= 32)) || {
      echo "${name} is ${#value} characters"
      false
    }
  done <.env
}

@test "a failed download leaves the running stack's compose.yaml as it was" {
  printf 'services: {}\n' >compose.yaml
  printf 'DB_PASSWORD=real\n' >.env
  fetch_release_asset() {
    printf 'half a fi' >"$2"
    return 1
  }

  run download_release_assets
  [ "$status" -ne 0 ]
  [ "$(cat compose.yaml)" = 'services: {}' ]
  [ ! -e compose.yaml.download ]
}
