setup() {
  REAL_HOME="$HOME"
  # Redirecting HOME to hide a git identity moves mise's data directory with
  # it, and an empty one means every generated project re-downloads node,
  # pnpm, lefthook and gitleaks — minutes per test, and network calls that
  # can fail for reasons this suite is not testing. The tests below point it
  # back at the real store; HOME stays redirected, which is the thing they
  # actually need.
  REAL_MISE_DATA_DIR="${MISE_DATA_DIR:-${HOME}/.local/share/mise}"

  # a test that redirects HOME loses git's identity with it, and
  # GIT_AUTHOR_* does not satisfy `git config --get`. Write a real one.
  printf '[user]\n\tname = test\n\temail = test@example.com\n' \
    >"${BATS_TEST_TMPDIR}/.gitconfig"
  load 'helpers/setup'
  WORKDIR="$(mktemp -d)"
  PROJECT="${WORKDIR}/demo"
  # generation happens per-test below, not here: bats runs setup() before
  # every test in this file, and most of them don't touch $PROJECT at all
  # (see tests/add-app.bats etc. for suites where every test needs it).
  # the reusable-workflow repository is a separate checkout with no fixed
  # relationship to this one; DOT_GITHUB_ROOT lets a caller (e.g. CI) say
  # where it put it, and the sibling-directory default matches how this
  # toolbox and that repository are checked out side by side in dev.
  DOT_GITHUB="${DOT_GITHUB_ROOT:-$(dirname "$SCAFFOLD_ROOT")/dot-github}"
}

teardown() {
  remove_workdir "$WORKDIR"
}

@test "the project ships five workflows" {
  scaffold new "$PROJECT" --api nestjs
  run bash -c "ls '${PROJECT}/.github/workflows' | wc -l"
  [ "$output" = "5" ]
}

@test "every workflow starts from a closed permission set" {
  scaffold new "$PROJECT" --api nestjs
  for f in "${PROJECT}"/.github/workflows/*.yml; do
    run yq '.permissions' "$f"
    [ "$output" = "{}" ]
  done
}

@test "every job calling a reusable workflow grants the permissions it needs" {
  scaffold new "$PROJECT" --api nestjs
  # a called workflow cannot request more than its caller was granted, and the
  # caller's workflow-level `permissions: {}` grants nothing — so a job with no
  # permissions block of its own fails at startup, before any step runs.
  run bash -c "yq -r '.jobs[] | select(has(\"uses\")) | .permissions // \"MISSING\"' '${PROJECT}'/.github/workflows/*.yml"
  assert_ok
  [[ "$output" != *MISSING* ]]
}

@test "every workflow only calls into the shared repository" {
  scaffold new "$PROJECT" --api nestjs
  run bash -c "yq -r '.jobs[].uses' '${PROJECT}'/.github/workflows/*.yml | sort -u"
  [[ "$output" != *"null"* ]]
  [[ "$output" == *"${SCAFFOLD_GITHUB_OWNER}/.github/.github/workflows/"* ]]
}

@test "the you/ placeholder is substituted with the resolved account" {
  scaffold new "$PROJECT" --api nestjs
  run grep -rl 'you/' "${PROJECT}/.github/workflows/"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "scaffold new refuses to generate without a resolvable github account" {
  local no_owner_project="${WORKDIR}/no-owner"
  # an empty GH_CONFIG_DIR leaves gh unauthenticated, so the gh fallback finds
  # nothing either; HOME does the same for git config github.user.
  run env -u SCAFFOLD_GITHUB_OWNER -u GH_TOKEN -u GITHUB_TOKEN \
    HOME="$BATS_TEST_TMPDIR" GH_CONFIG_DIR="$BATS_TEST_TMPDIR/gh" \
    scaffold new "$no_owner_project" --api nestjs
  [ "$status" -ne 0 ]
  [[ "$output" == *"GitHub account"* ]]
  [ ! -e "$no_owner_project" ]
}

@test "the owner is detected from gh when the variable is unset" {
  local detected="${WORKDIR}/detected"
  # gh has no credentials on a runner ("set the GH_TOKEN environment
  # variable"), so the account this test detects cannot exist there. Skip with
  # the reason rather than fail on a fact about the environment.
  local account
  account="$(gh api user --jq .login 2>/dev/null)" ||
    skip "gh is not authenticated here, so there is no account to detect"
  # HOME is redirected to hide git config's github.user, so gh's own config
  # has to be pointed back at the real one or this would test an
  # unauthenticated gh instead of a detected account.
  run env -u SCAFFOLD_GITHUB_OWNER HOME="$BATS_TEST_TMPDIR" \
    GH_CONFIG_DIR="${REAL_HOME}/.config/gh" \
    MISE_DATA_DIR="$REAL_MISE_DATA_DIR" \
    scaffold new "$detected" --api nestjs
  assert_ok
  # detection must be announced, not silent: a wrong account is only visible
  # here, never at generation time otherwise.
  [[ "$output" == *"detected from gh"* ]]
  run grep -rh 'uses:' "${detected}/.github/workflows/ci.yml"
  [[ "$output" == *"${account}/.github/"* ]]
}

@test "new succeeds with no ambient git identity, like a CI runner" {
  local no_ident="${WORKDIR}/no-ident"
  # Both are needed to hide the identity: helpers/setup.bash exports a
  # GIT_CONFIG_GLOBAL holding one, and git reads that in preference to HOME.
  # The owner is supplied so this test can't fail on owner detection instead.
  rm -f "${BATS_TEST_TMPDIR}/.gitconfig"
  run env HOME="$BATS_TEST_TMPDIR" GIT_CONFIG_GLOBAL=/dev/null SCAFFOLD_GITHUB_OWNER=someone \
    MISE_DATA_DIR="$REAL_MISE_DATA_DIR" \
    scaffold new "$no_ident" --api nestjs
  assert_ok
  # the finalize commit carries its own identity rather than the caller's —
  # this is what makes the line above pass with no identity anywhere in reach
  run git -C "$no_ident" log -1 --format='%an <%ae>'
  [ "$output" = "scaffold <scaffold@scaffold.invalid>" ]
}

@test "an explicit SCAFFOLD_GITHUB_OWNER beats what gh reports" {
  local explicit="${WORKDIR}/explicit"
  SCAFFOLD_GITHUB_OWNER=someone-else scaffold new "$explicit" --api nestjs
  run grep -rh 'uses:' "${explicit}/.github/workflows/ci.yml"
  [[ "$output" == *"someone-else/.github/"* ]]
}

@test "a web-only project builds and releases from the workspace root" {
  local web_project="${WORKDIR}/web-only"
  scaffold new "$web_project" --web nextjs
  # a solo typescript adapter is still "every app is typescript" —
  # enable_typescript_workspace joins it to the root pnpm workspace the same
  # as any other all-typescript combination, so it needs the same workspace
  # root context and apps/web/Dockerfile.workspace-turned-Dockerfile as the
  # multi-app case, not the standalone shape apps/web alone would suggest.
  local file
  for file in build release; do
    run bash -c "yq -r '[.jobs[] | select(has(\"with\")) | .with.images] | .[0]' \
      '${web_project}/.github/workflows/${file}.yml' \
      | jq -c 'map({context, dockerfile})'"
    assert_ok
    [ "$output" = '[{"context":".","dockerfile":"apps/web/Dockerfile"}]' ] ||
      {
        echo "${file}.yml builds: ${output}"
        false
      }
  done
}

@test "a project with no application publishes no image" {
  # The empty array is the honest answer, and app-targets.yml in the reusable
  # workflow treats it as "nothing to build" rather than a failure — a project
  # generated without an adapter must not go red on every push.
  local bare="${WORKDIR}/bare"
  scaffold new "$bare"
  local file
  for file in build release; do
    run bash -c "yq -r '[.jobs[] | select(has(\"with\")) | .with.images] | .[0]' \
      '${bare}/.github/workflows/${file}.yml'"
    assert_ok
    [ "$output" = "[]" ] || {
      echo "${file}.yml publishes: ${output}"
      false
    }
  done
}

@test "every reusable workflow pins its actions by sha" {
  [ -d "$DOT_GITHUB" ] || skip "dot-github checkout not found at ${DOT_GITHUB} (set DOT_GITHUB_ROOT)"
  run bash -c "grep -rhoE 'uses: [^ ]+@[^ ]+' '${DOT_GITHUB}/.github/workflows/' | grep -vE '@[0-9a-f]{40}$' || true"
  [ -z "$output" ]
}

@test "every checkout disables credential persistence" {
  [ -d "$DOT_GITHUB" ] || skip "dot-github checkout not found at ${DOT_GITHUB} (set DOT_GITHUB_ROOT)"
  run bash -c "grep -c 'persist-credentials: false' '${DOT_GITHUB}/.github/workflows/app-ci.yml'"
  [ "$output" -ge 1 ]
}

@test "the toolbox workflows pin every action by sha" {
  run bash -c "grep -rhoE 'uses: [^ ]+@[^ ]+' '${SCAFFOLD_ROOT}/.github/workflows/' | grep -vE '@[0-9a-f]{40}$' || true"
  [ -z "$output" ]
}

@test "the toolbox workflows start from a closed permission set" {
  for f in "${SCAFFOLD_ROOT}"/.github/workflows/*.yml; do
    run yq '.permissions' "$f"
    [ "$output" = "{}" ]
  done
}

@test "the toolbox workflows declare a cancel-in-progress concurrency group" {
  for f in "${SCAFFOLD_ROOT}"/.github/workflows/*.yml; do
    run yq '.concurrency.cancel-in-progress' "$f"
    [ "$output" = "true" ]
  done
}

@test "every job in the toolbox workflows has a timeout" {
  run bash -c "yq '.jobs.*.timeout-minutes // \"MISSING\"' '${SCAFFOLD_ROOT}'/.github/workflows/*.yml"
  [[ "$output" != *"MISSING"* ]]
}

@test "every checkout in the toolbox workflows disables credential persistence" {
  run bash -c "yq -r '.jobs.*.steps.[] | select(.uses? | test(\"^actions/checkout\")) | .with.\"persist-credentials\"' '${SCAFFOLD_ROOT}'/.github/workflows/*.yml"
  [[ "$output" != *"null"* ]]
  [[ "$output" != *"true"* ]]
  [ -n "$output" ]
}

@test "an adapter with an unrecognised ADAPTER_TIER fails loudly instead of vanishing" {
  local toolbox
  toolbox="$(copy_toolbox)"
  sed -i 's/ADAPTER_TIER="A"/ADAPTER_TIER="Z"/' "${toolbox}/adapters/nextjs/adapter.env"
  run "${toolbox}/scripts/adapter-matrix.sh" schedule "23 2 * * 1"
  [ "$status" -eq 1 ]
  [[ "$output" == *"nextjs"* ]]
  [[ "$output" == *"Z"* ]]
}

@test "an adapter missing ADAPTER_TIER entirely fails loudly instead of crashing blind" {
  local toolbox
  toolbox="$(copy_toolbox)"
  sed -i '/^ADAPTER_TIER=/d' "${toolbox}/adapters/nextjs/adapter.env"
  run "${toolbox}/scripts/adapter-matrix.sh" schedule "23 2 * * 1"
  [ "$status" -eq 1 ]
  [[ "$output" == *"nextjs"* ]]
  [[ "$output" != *"unbound variable"* ]]
}

@test "a pull request runs tier b when its smoke suite or its family's driver changed" {
  local toolbox base path
  toolbox="$(copy_toolbox)"
  git -C "$toolbox" init -q -b main
  git -C "$toolbox" add -A
  git -C "$toolbox" commit -q -m before
  base="$(git -C "$toolbox" rev-parse HEAD)"

  run "${toolbox}/scripts/adapter-matrix.sh" pull_request "" "$base" "$base"
  assert_ok
  [[ "$output" == *"tier-b=[]"* ]]

  for path in tests/new-laravel-inertia.bats services/mysql/drivers/laravel.sh services/shared/laravel.sh; do
    mkdir -p "${toolbox}/$(dirname "$path")"
    printf '# changed\n' >>"${toolbox}/${path}"
    git -C "$toolbox" add -A
    git -C "$toolbox" commit -q -m "$path"

    run "${toolbox}/scripts/adapter-matrix.sh" pull_request "" "HEAD~1" "HEAD"
    assert_ok
    [[ "$output" == *'tier-b=["laravel-inertia"]'* ]] || {
      echo "${path}: ${output}"
      false
    }
  done
}

@test "exactly one of adapters.yml's schedule crons runs tier b" {
  # reads the crons out of the workflow itself rather than hand-typing them
  # here: adapters.yml and adapter-matrix.sh's WEEKLY_CRON could otherwise
  # drift apart silently (one edited, not the other) with nothing to catch
  # it. this fails the moment they disagree.
  local crons cron nonempty=0
  mapfile -t crons < <(yq '.on.schedule[].cron' "${SCAFFOLD_ROOT}/.github/workflows/adapters.yml")
  [ "${#crons[@]}" -eq 2 ]
  for cron in "${crons[@]}"; do
    run "${SCAFFOLD_ROOT}/scripts/adapter-matrix.sh" schedule "$cron"
    assert_ok
    [[ "$output" == *'tier-b=[]'* ]] || nonempty=$((nonempty + 1))
  done
  [ "$nonempty" -eq 1 ]
}

@test "the schedule matrix matches each adapter's own ADAPTER_TIER on the cron that runs tier b" {
  local crons cron weekly=""
  mapfile -t crons < <(yq '.on.schedule[].cron' "${SCAFFOLD_ROOT}/.github/workflows/adapters.yml")
  for cron in "${crons[@]}"; do
    run "${SCAFFOLD_ROOT}/scripts/adapter-matrix.sh" schedule "$cron"
    [[ "$output" == *'tier-b=[]'* ]] || weekly="$cron"
  done
  [ -n "$weekly" ]

  run "${SCAFFOLD_ROOT}/scripts/adapter-matrix.sh" schedule "$weekly"
  assert_ok
  for name in "${SCAFFOLD_ROOT}"/adapters/*/; do
    adapter="$(basename "$name")"
    tier="$(grep '^ADAPTER_TIER=' "${name}/adapter.env" | cut -d'"' -f2)"
    case "$tier" in
      A) [[ "$output" == *"tier-a="*"\"${adapter}\""* ]] ;;
      B) [[ "$output" == *"tier-b="*"\"${adapter}\""* ]] ;;
    esac
  done
}

@test "a pull request runs tier b only when its own directory changed" {
  local commit
  commit="$(git -C "$SCAFFOLD_ROOT" log --format=%H -- adapters/laravel-inertia | tail -1)"
  run "${SCAFFOLD_ROOT}/scripts/adapter-matrix.sh" pull_request "" "${commit}^" "$commit"
  assert_ok
  [[ "$output" == *'tier-b=["laravel-inertia"]'* ]]

  run "${SCAFFOLD_ROOT}/scripts/adapter-matrix.sh" pull_request "" "$commit" "$commit"
  assert_ok
  [[ "$output" == *'tier-b=[]'* ]]
}

@test "adapters.yml's service matrix stays in sync with scaffold list --services" {
  # scripts/adapter-matrix.sh's own header states the principle for tiers:
  # the matrix comes from the source of truth, not a second list baked into
  # the workflow, so they can't drift apart silently. adapters.yml's db: and
  # cache: axes are exactly that second list — ADR-0019 promises a fifth
  # service costs one directory, and this is what makes a missed workflow
  # line fail loudly instead of silently shipping an untested combination.
  local db_expected cache_expected db_actual cache_actual

  db_expected="$({
    scaffold list --services | awk -F'\t' '$2 == "database" { print $1 }'
    echo none
  } | sort)"
  cache_expected="$({
    scaffold list --services | awk -F'\t' '$2 == "cache" { print $1 }'
    echo none
  } | sort)"

  db_actual="$(yq -r '.jobs.services.strategy.matrix.db[]' "${SCAFFOLD_ROOT}/.github/workflows/adapters.yml" | sort)"
  cache_actual="$(yq -r '.jobs.services.strategy.matrix.cache[]' "${SCAFFOLD_ROOT}/.github/workflows/adapters.yml" | sort)"

  [ "$db_expected" = "$db_actual" ]
  [ "$cache_expected" = "$cache_actual" ]
}

@test "the release call site passes secrets down to the reusable workflow" {
  scaffold new "$PROJECT" --api nestjs
  # release please needs the app-token secrets to open its pull request as a
  # real identity; a reusable workflow sees none of the caller's secrets unless
  # the call site says so, and the failure is silent — it just falls back.
  run yq -r '.jobs.release.secrets | keys | .[]' "${PROJECT}/.github/workflows/release.yml"
  assert_ok
  [[ "$output" == *RELEASE_APP_ID* ]]
  [[ "$output" == *RELEASE_APP_PRIVATE_KEY* ]]
}

@test "an owner that could break out of the substitution is refused" {
  # $owner is interpolated into `sed s|you/|...|`, and GNU sed's s///e flag
  # executes the pattern space as a shell command — so an owner carrying `|`
  # is remote code execution at generation time. It reaches here from
  # SCAFFOLD_GITHUB_OWNER, which a mise.toml [env] block or a .envrc in the
  # directory the user runs from can set.
  run env SCAFFOLD_GITHUB_OWNER='x|e;s|.*|touch /tmp/scaffold-rce-probe|e;#' \
    scaffold new "${WORKDIR}/injected" --api nestjs
  [ "$status" -ne 0 ]
  [[ "$output" == *"GitHub account"* ]]
  [ ! -e /tmp/scaffold-rce-probe ]
}
