setup() {
  load 'helpers/setup'
  source "${SCAFFOLD_ROOT}/lib/log.sh"
  source "${SCAFFOLD_ROOT}/lib/contract.sh"
  source "${SCAFFOLD_ROOT}/lib/lint.sh"
}

@test "the contract has exactly nine task names" {
  [ "${#CONTRACT_TASKS[@]}" -eq 9 ]
}

@test "lint_adapters accepts an adapter that satisfies the contract" {
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/complete"
  assert_ok
  [ -z "$output" ]
}

@test "lint_adapters reports a missing contract task" {
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/missing-task"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: missing task check"* ]]
}

@test "lint_adapters reports a missing required file" {
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/missing-file"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: missing file Dockerfile"* ]]
}

@test "lint_adapters reports the broken adapter but not the complete one" {
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/mixed"
  [ "$status" -eq 1 ]
  [[ "$output" == *"broken: missing file Dockerfile"* ]]
  [[ "$output" != *"good:"* ]]
}

@test "lint_adapters accepts a quoted task header" {
  run grep -q '^\[tasks\."format-fix"\]' \
    "${SCAFFOLD_ROOT}/tests/fixtures/lint/complete/sample/mise.toml"
  assert_ok
}

@test "test-unit's suites never run an adapter generator to completion" {
  # mise.toml's test-unit membership is an explicit file list backed by a
  # comment claiming "no adapter generator anywhere in setup" — a claim that
  # drifts silently if trusted, so this greps it instead.
  local run_line files f
  run_line="$(awk '/^\[tasks\."test-unit"\]/{f=1} f && /^run = /{print; exit}' "${SCAFFOLD_ROOT}/mise.toml")"
  files="$(grep -oE 'tests/[A-Za-z0-9_-]+\.bats' <<<"$run_line")"
  [ -n "$files" ]
  # The whole file, not just setup(): a generator call in a test body costs the
  # lane the same, and one added here reached CI before anyone noticed the lane
  # had stopped being offline. A call the next two lines assert fails does not
  # count — those are refused before any generator runs, which is the point of
  # the error suite.
  for f in $files; do
    run bash -c "grep -A2 -E 'scaffold (new|add) .*--(api|web|app|adapter)' '${SCAFFOLD_ROOT}/${f}' \
      | grep -B2 -E '^\s*\[ .status. -eq 0 \]|^\s*assert_ok' \
      | grep -E 'scaffold (new|add) .*--(api|web|app|adapter)'"
    [ "$status" -ne 0 ] || {
      echo "${f} runs an adapter generator to completion, so test-unit is no longer offline:"
      echo "$output"
      false
    }
  done
}

@test "lint_adapters rejects a checking task that repairs its own input" {
  # ADR-0011 states the read-only split is "enforced by the linter rather than
  # by convention". It was not: lint_adapters checked that a task exists, never
  # what it runs, so an adapter whose `lint` ran `prettier --write .` passed.
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/writing-check"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: lint writes"* ]]
}

@test "lint_adapters reports an adapter.env with no generator" {
  # apply_adapter evals ADAPTER_GENERATOR, so an adapter missing it passed lint
  # and then died mid-generation with `unbound variable`.
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/no-generator"
  [ "$status" -eq 1 ]
  [[ "$output" == *"adapter.env does not set ADAPTER_GENERATOR"* ]]
}

@test "lint_services accepts the services that ship" {
  run lint_services "${SCAFFOLD_ROOT}/services" "${SCAFFOLD_ROOT}/adapters"
  assert_ok
  [ -z "$output" ]
}

@test "lint_services reports a service missing a driver" {
  # The gate exists so an adapter in a new family cannot merge until every
  # service has been taught about it. A gate that cannot fail is worse than
  # no gate, so this fixture proves this one can.
  run lint_services \
    "${SCAFFOLD_ROOT}/tests/fixtures/lint-services/missing-driver" \
    "${SCAFFOLD_ROOT}/adapters"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: no driver for laravel"* ]]
}

@test "lint_services reports a driver that does not define a required function" {
  # The missing-driver fixture above proves a family with no driver file
  # fails; nothing proved the mirror case — a driver file that exists and
  # sources cleanly but omits one of REQUIRED_DRIVER_FUNCTIONS. Deleting the
  # whole `for fn` loop in lint_services would leave this suite green too: a
  # gate that cannot fail either way.
  run lint_services \
    "${SCAFFOLD_ROOT}/tests/fixtures/lint-services/missing-driver-function" \
    "${SCAFFOLD_ROOT}/adapters"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: nest driver does not define service_driver_compose_migrate"* ]]
}

@test "lint_services reports a missing required file" {
  run lint_services \
    "${SCAFFOLD_ROOT}/tests/fixtures/lint-services/missing-file" \
    "${SCAFFOLD_ROOT}/adapters"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: missing file env.fragment"* ]]
}

@test "lint_services reports service.env missing a required variable" {
  run lint_services \
    "${SCAFFOLD_ROOT}/tests/fixtures/lint-services/missing-var" \
    "${SCAFFOLD_ROOT}/adapters"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: service.env does not set SERVICE_KIND"* ]]
}

@test "lint_services reports SERVICE_IMAGE not pinned by digest" {
  run lint_services \
    "${SCAFFOLD_ROOT}/tests/fixtures/lint-services/unpinned-image" \
    "${SCAFFOLD_ROOT}/adapters"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: SERVICE_IMAGE is not pinned by digest"* ]]
}

@test "lint_services does not misreport a driver gap when no adapter drives any family" {
  # "${families[@]-}" looped once with family="" whenever families was empty
  # (bash 5.2: an empty array under the "-" default operator still yields one
  # blank element), printing "$service: no driver for " for every service.
  run lint_services \
    "${SCAFFOLD_ROOT}/services" \
    "${SCAFFOLD_ROOT}/tests/fixtures/lint-services/web-only-adapters"
  assert_ok
  [ -z "$output" ]
}

@test "lint_adapters requires a framework family" {
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/no-generator"
  [ "$status" -eq 1 ]
  [[ "$output" == *"adapter.env does not set ADAPTER_FAMILY"* ]]
}

@test "lint_adapters requires a readiness path for a role that takes a driver" {
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/no-readiness-path"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: adapter.env does not set ADAPTER_READINESS_PATH"* ]]
}

@test "lint_adapters does not require a readiness path for a role that takes no driver" {
  # a web adapter opens no connection, so demanding one here would fail every
  # web adapter for a check it can never satisfy honestly.
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/web-no-readiness-path"
  assert_ok
  [ -z "$output" ]
}

@test "lint_adapters rejects a readiness path declared but left empty" {
  # Both checks above only grep that the line is present, not that it holds
  # a route: an empty value passed both, and downstream that same empty
  # value collapses tests/compose.bats' HEALTHCHECK assertion and the deploy
  # gate's readiness curl into matching any localhost probe on 8080 — the
  # exact defect those checks exist to stop.
  run lint_adapters "${SCAFFOLD_ROOT}/tests/fixtures/lint/empty-readiness-path"
  [ "$status" -eq 1 ]
  [[ "$output" == *'sample: adapter.env sets ADAPTER_READINESS_PATH to "", not a path starting with /'* ]]
}

@test "scaffold lint covers the services that ship" {
  run scaffold lint
  assert_ok
}

@test "every suite runs somewhere" {
  # A suite in no lane is a suite that never runs, so this checks every suite
  # file in the directory against mise.toml directly rather than keeping a
  # hardcoded list that could itself go stale.
  #
  # Scoped to each lane's own `run = ` line, not the whole file: a name greps
  # clean out of a comment, or out of [tasks.test]'s "tests/" glob, which CI
  # never invokes — passing for a suite that never actually runs is the exact
  # failure being guarded against.
  local unit integration adapters provenance suite name missing=""
  unit="$(awk '/^\[tasks\."test-unit"\]/{f=1} f && /^run = /{print; exit}' "${SCAFFOLD_ROOT}/mise.toml")"
  integration="$(awk '/^\[tasks\."test-integration"\]/{f=1} f && /^run = /{print; exit}' "${SCAFFOLD_ROOT}/mise.toml")"
  [ -n "$unit" ] && [ -n "$integration" ]

  # The two suites that deliberately run outside the lanes, each verified
  # rather than listed: an exemption nobody checks is how a suite stops
  # running without anyone editing the thing that stopped it.
  adapters="$(cat "${SCAFFOLD_ROOT}/.github/workflows/adapters.yml")"
  provenance="$(cat "${SCAFFOLD_ROOT}/.github/workflows/provenance.yml")"
  # shellcheck disable=SC2016 # literal text matched against adapters.yml, not expanded
  [[ "$adapters" == *'bats "tests/new-${ADAPTER}.bats"'* ]] ||
    {
      echo "adapters.yml no longer runs tests/new-<adapter>.bats"
      false
    }
  [[ "$provenance" == *"bats tests/provenance.bats"* ]] ||
    {
      echo "provenance.yml no longer runs tests/provenance.bats"
      false
    }

  for suite in "${SCAFFOLD_ROOT}"/tests/*.bats; do
    name="tests/$(basename "$suite")"
    case "$name" in
      tests/new-*.bats) continue ;;      # adapters.yml, per-adapter matrix
      tests/provenance.bats) continue ;; # provenance.yml, needs an upstream clone
    esac
    case "${unit}${integration}" in
      *"$name"*) ;;
      *) missing="${missing} ${name}" ;;
    esac
  done

  [ -z "$missing" ] || {
    echo "in no lane, so never run by CI:${missing}"
    echo "add each to test-unit or test-integration in mise.toml"
    false
  }
}

@test "every adapter declares a liveness path" {
  local missing=""
  for dir in "${SCAFFOLD_ROOT}"/adapters/*/; do
    grep -q '^ADAPTER_LIVENESS_PATH=' "${dir}adapter.env" ||
      missing="${missing}$(basename "$dir")"$'\n'
  done
  [ -z "$missing" ] || {
    echo "missing ADAPTER_LIVENESS_PATH:"
    echo "$missing"
    false
  }
}

@test "an adapter whose role takes a driver declares a readiness path" {
  # a web adapter opens no connection (DRIVEN_ROLES), so it has nothing to
  # probe; anything else must, or the deploy gate has no way to prove the
  # application actually reaches its database.
  local missing=""
  for dir in "${SCAFFOLD_ROOT}"/adapters/*/; do
    role="$(grep '^ADAPTER_ROLE=' "${dir}adapter.env" | cut -d'"' -f2)"
    case " ${DRIVEN_ROLES[*]} " in *" ${role} "*) ;; *) continue ;; esac
    grep -q '^ADAPTER_READINESS_PATH=' "${dir}adapter.env" ||
      missing="${missing}$(basename "$dir")"$'\n'
  done
  [ -z "$missing" ] || {
    echo "missing ADAPTER_READINESS_PATH:"
    echo "$missing"
    false
  }
}

@test "every caller of scaffold new supplies the environment it demands" {
  # scaffold new refuses to run without a GitHub owner, because the workflows
  # it generates carry a `you/` placeholder that has to be substituted, and
  # every caller outside the test suite must export it. Grepping the call
  # sites, rather than checking a hardcoded list of them, is what catches a
  # caller that forgets to.
  #
  # tests/*.bats are excluded deliberately: they reach scaffold through
  # tests/helpers/setup.bash, which exports the variable once for all of them,
  # so scanning them would report a hundred false callers.
  local file hits=0
  while IFS= read -r file; do
    grep -qE '(\./)?scaffold new ' "$file" || continue
    hits=$((hits + 1))
    grep -q 'SCAFFOLD_GITHUB_OWNER' "$file" || {
      echo "${file} calls 'scaffold new' but never supplies SCAFFOLD_GITHUB_OWNER;"
      echo "it will fail on any machine without 'gh auth login' or git's github.user."
      false
    }
  done < <(git -C "$SCAFFOLD_ROOT" ls-files -- 'scripts/*.sh' '.github/workflows/*')

  # A grep that matches nothing passes for free — the exact shape this file
  # exists to refuse elsewhere. Assert the search found the call sites it is
  # written against; a rename that moves them out of this glob fails here
  # rather than silently checking nothing.
  [ "$hits" -eq 2 ] || {
    echo "expected 2 callers of 'scaffold new', found ${hits}"
    false
  }
}

@test "the toolbox pins every tool a generated project pins, at the same version" {
  # Unpinned here, a project tool installs lazily inside each test; the unit
  # lane's parallel jobs then race those installs, and mise 2026.9.11+ fails
  # the losers with `"pnpm" couldn't exec process`.
  local tool want got missing=""
  while IFS= read -r tool; do
    want="$(yq -p toml -oy ".tools.\"${tool}\"" "${SCAFFOLD_ROOT}/common/mise.root.toml")"
    got="$(yq -p toml -oy ".tools.\"${tool}\"" "${SCAFFOLD_ROOT}/mise.toml")"
    [ "$got" = "$want" ] || missing="${missing}${tool}: toolbox ${got}, project ${want}"$'\n'
  done < <(yq -p toml -oy '.tools | keys | .[]' "${SCAFFOLD_ROOT}/common/mise.root.toml")
  [ -z "$missing" ] || {
    printf '%s' "$missing"
    false
  }
}

@test "no pnpm setting is passed through an npm_config_ variable" {
  # pnpm 11 reads only pnpm_config_*; an npm_config_ override is silently
  # ignored, and CI=true's frozen lockfile then fails the second app of a
  # `scaffold new`.
  run git -C "$SCAFFOLD_ROOT" grep -nE '(^|[^p])npm_config_' -- scaffold lib adapters common services
  [ "$status" -ne 0 ] || {
    echo "$output"
    false
  }
}

@test "the read-only check sees a writing flag that ends a quoted command" {
  local file="${BATS_TEST_TMPDIR}/mise.toml"
  printf '[tasks.lint]\nrun = "eslint . --fix"\n\n[tasks.check]\nrun = ["tsc --noEmit", "prettier --write"]\n' >"$file"

  run lint_read_only_tasks sample "$file"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sample: lint writes (--fix)"* ]]
  [[ "$output" == *"sample: check writes (--write)"* ]]
}
