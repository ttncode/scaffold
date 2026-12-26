# Failure paths for `scaffold add`: locating the project (outside git, inside
# a non-scaffold git repo), a pre-existing target surviving a refused add with
# its contents intact, resolving the target relative to the project root from
# a subdirectory, and the cleanup trap actually firing on a partial failure —
# all without a real adapter's network-hitting generator, so this file stays
# fast.

setup() {
  load 'helpers/setup'
  WORKDIR="$(mktemp -d)"
  PROJECT="${WORKDIR}/demo"
}

teardown() {
  remove_workdir "$WORKDIR"
}

@test "add refuses to run outside a git repository" {
  cd "$WORKDIR"
  run scaffold add apps/api --adapter nestjs
  [ "$status" -eq 1 ]
  [[ "$output" == *"not inside a git repository"* ]]
}

@test "add refuses a git repo with no scaffold mise.toml" {
  mkdir -p "$WORKDIR/plain"
  git -C "$WORKDIR/plain" init --initial-branch=main --quiet
  cd "$WORKDIR/plain"
  run scaffold add apps/api --adapter nestjs
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a scaffold project"* ]]
}

@test "add refuses a git repo whose mise.toml is not a scaffold root" {
  mkdir -p "$WORKDIR/plain"
  git -C "$WORKDIR/plain" init --initial-branch=main --quiet
  printf 'monorepo_root = false\n' >"$WORKDIR/plain/mise.toml"
  cd "$WORKDIR/plain"
  run scaffold add apps/api --adapter nestjs
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a scaffold project"* ]]
}

@test "add refuses a path that already exists, and the existing app survives untouched" {
  scaffold new "$PROJECT"
  mkdir -p "${PROJECT}/apps/api"
  echo "keep me" >"${PROJECT}/apps/api/marker"

  cd "$PROJECT"
  run scaffold add apps/api --adapter nestjs
  [ "$status" -eq 1 ]
  [[ "$output" == *"already exists"* ]]

  [ -d "${PROJECT}/apps/api" ]
  [ -f "${PROJECT}/apps/api/marker" ]
  [ "$(cat "${PROJECT}/apps/api/marker")" = "keep me" ]
}

@test "add resolves the target against the project root, not the caller's cwd" {
  scaffold new "$PROJECT"
  cd "${PROJECT}/docs"
  run "${SCAFFOLD_ROOT}/tests/fixtures/add-fixtures/scaffold" add apps/worker --adapter ok
  assert_ok
  [ -f "${PROJECT}/apps/worker/marker" ]
  [ ! -e "${PROJECT}/docs/apps" ]
}

# apply_adapter's own overlay copy and ADAPTER_POST_GENERATE both run after
# the generator has already written real files; the "broken" fixture adapter
# creates a marker file and then fails in ADAPTER_POST_GENERATE, so this
# proves the trap removes actual content, not just an empty directory.
@test "a failure inside cmd_add removes what it created" {
  scaffold new "$PROJECT"
  cd "$PROJECT"
  run "${SCAFFOLD_ROOT}/tests/fixtures/add-fixtures/scaffold" add apps/worker --adapter broken
  [ "$status" -eq 1 ]
  [[ "$output" == *"removed incomplete app: ${PROJECT}/apps/worker"* ]]
  [ ! -e "${PROJECT}/apps/worker" ]
}

# Dockerfile.workspace filters pnpm by the app's own directory name (`pnpm
# --filter worker`), which only holds because create-next-app/@nestjs/cli
# happen to name the package after the directory today. The "mismatched-name"
# fixture adapter ships a Dockerfile.workspace and a generator that names its
# package.json something else, standing in for a future generator version
# that would too.
@test "add refuses an app whose package.json does not match its directory" {
  scaffold new "$PROJECT"
  cd "$PROJECT"
  run "${SCAFFOLD_ROOT}/tests/fixtures/add-fixtures/scaffold" add apps/worker --adapter mismatched-name
  [ "$status" -eq 1 ]
  [[ "$output" == *"wrong-name"* ]]
  [[ "$output" == *"worker"* ]]
  [ ! -e "${PROJECT}/apps/worker" ]
}

# the "broken" fixture adapter is marked typescript, so cmd_add's
# confirmModulesPurge relaxation is exercised here too: this manufactures an
# already-established workspace (a pnpm-workspace.yaml, no real adapter
# install needed for that) without touching the network, then proves the
# relaxation is removed on the *failure* path specifically, not only on
# success.
@test "a failure inside cmd_add removes both temporary workspace relaxations" {
  scaffold new "$PROJECT"
  printf 'packages:\n  - apps/*\n  - packages/*\n  - docs\n' >"${PROJECT}/pnpm-workspace.yaml"
  cd "$PROJECT"
  run "${SCAFFOLD_ROOT}/tests/fixtures/add-fixtures/scaffold" add apps/worker --adapter broken
  [ "$status" -eq 1 ]
  [ ! -e "${PROJECT}/apps/worker" ]
  # both, not just the first: each is written for the generator's benefit and
  # neither may ship in the caller's project.
  run grep -cE 'confirmModulesPurge|frozenLockfile|minimumReleaseAge: 0' "${PROJECT}/pnpm-workspace.yaml"
  [ "$output" = "0" ]
}

@test "scaffold new rejects an unknown database" {
  run scaffold new "${BATS_TEST_TMPDIR}/p" --api laravel-api --db orable
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown service: orable"* ]]
}

@test "scaffold new rejects a cache in the database slot" {
  run scaffold new "${BATS_TEST_TMPDIR}/p" --api laravel-api --db redis
  [ "$status" -eq 1 ]
  [[ "$output" == *"redis is a cache, not a database"* ]]
}

@test "scaffold new refuses a database for a project with no backend" {
  run scaffold new "${BATS_TEST_TMPDIR}/p" --web nextjs --db mysql
  [ "$status" -eq 1 ]
  [[ "$output" == *"no application to connect it"* ]]
}

@test "scaffold new rejects a repeated --db" {
  run scaffold new "${BATS_TEST_TMPDIR}/p" --db mysql --db postgres
  [ "$status" -eq 1 ]
  [[ "$output" == *"--db given more than once"* ]]
}

# _bare_project — a scaffold root with one compose service and nothing else:
# enough for the checks that run before any generator.
_bare_project() {
  mkdir -p "$PROJECT"
  git -C "$PROJECT" init --initial-branch=main --quiet
  printf 'monorepo_root = true\n' >"${PROJECT}/mise.toml"
  printf 'services:\n  api:\n    image: example\n' >"${PROJECT}/compose.yaml"
}

@test "add refuses a directory name compose, an image or an environment variable cannot carry" {
  _bare_project
  cd "$PROJECT"

  local rel
  for rel in apps/2fa apps/Admin ../outside /tmp/outside 'apps/a;b' 'apps/a b'; do
    run scaffold add "$rel" --adapter nestjs
    [ "$status" -eq 1 ]
    [[ "$output" == *"an app directory must"* ]] || {
      echo "${rel}: ${output}"
      false
    }
  done
}

@test "add refuses a directory name that would overwrite a compose service" {
  _bare_project
  cd "$PROJECT"

  run scaffold add apps/database --adapter nestjs
  [ "$status" -eq 1 ]
  [[ "$output" == *"keeps for itself"* ]]

  run scaffold add services/api --adapter nestjs
  [ "$status" -eq 1 ]
  [[ "$output" == *"already has a service named api"* ]]
  [ "$(yq -r '.services.api.image' compose.yaml)" = example ]
}

@test "new names a mistyped adapter before any generator runs" {
  run scaffold new "${BATS_TEST_TMPDIR}/p" --web nextjs --api nestjss
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown adapter: nestjss"* ]]
  [[ "$output" != *"removed incomplete project"* ]]
  [ ! -e "${BATS_TEST_TMPDIR}/p" ]
}

@test "new names a role mismatch before any generator runs" {
  run scaffold new "${BATS_TEST_TMPDIR}/p" --web nextjs --api vite-react
  [ "$status" -eq 1 ]
  [[ "$output" == *"has role web, not api"* ]]
  [ ! -e "${BATS_TEST_TMPDIR}/p" ]
}
