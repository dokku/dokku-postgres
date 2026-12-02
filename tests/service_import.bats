#!/usr/bin/env bats
load test_helper

setup() {
  dokku "$PLUGIN_COMMAND_PREFIX:create" l
}

teardown() {
  dokku "$PLUGIN_COMMAND_PREFIX:destroy" l -f
  if [[ -d "$PLUGIN_DATA_ROOT/new_service" ]]; then
    dokku "$PLUGIN_COMMAND_PREFIX:destroy" new_service -f
  fi
  rm -f "$BATS_TMPDIR/export.dump"
}

# Reads and writes the record the round trip follows, so that an import is
# judged by the data it moved rather than by the status it exited with.
probe() {
  local action="$1" service="$2" value="${3:-}"
  local password
  password="$(sudo cat "$PLUGIN_DATA_ROOT/$service/PASSWORD")"

  local -a sql=(
    docker container exec --env "PGPASSWORD=$password" -i
    "dokku.$PLUGIN_COMMAND_PREFIX.$service"
    psql -qtAX -h localhost -U postgres -d "$service" -c
  )

  case "$action" in
  write)
    "${sql[@]}" "CREATE TABLE IF NOT EXISTS probe (value text); DELETE FROM probe; INSERT INTO probe VALUES ('$value');" >/dev/null
    ;;
  read)
    "${sql[@]}" "SELECT value FROM probe;"
    ;;
  *)
    echo "unknown probe action $action" >&2
    return 1
    ;;
  esac
}

@test "($PLUGIN_COMMAND_PREFIX:import) error when there are no arguments" {
  run dokku "$PLUGIN_COMMAND_PREFIX:import"
  assert_contains "${lines[*]}" "Please specify a valid name for the service"
  assert_failure
}

@test "($PLUGIN_COMMAND_PREFIX:import) error when service does not exist" {
  run dokku "$PLUGIN_COMMAND_PREFIX:import" not_existing_service
  assert_contains "${lines[*]}" "service not_existing_service does not exist"
  assert_failure
}

@test "($PLUGIN_COMMAND_PREFIX:import) error when data is not provided" {
  if [[ -n "$GITHUB_WORKFLOW" ]]; then
    skip "No tty is available on Github Actions"
  fi
  run dokku "$PLUGIN_COMMAND_PREFIX:import" l
  assert_contains "${lines[*]}" "No data provided on stdin"
  assert_failure
}

@test "($PLUGIN_COMMAND_PREFIX:import) round trip preserves table ownership" {
  dokku "$PLUGIN_COMMAND_PREFIX:create" new_service

  # create a role and a table owned by it in the source service
  sql l l -c "CREATE ROLE appuser;"
  sql l l -c "CREATE TABLE owned_by_app (id int); ALTER TABLE owned_by_app OWNER TO appuser;"

  # single-database dumps carry object ownership but not global role definitions,
  # so the role must exist in the target cluster before the import runs
  sql new_service new_service -c "CREATE ROLE appuser;"

  dokku "$PLUGIN_COMMAND_PREFIX:export" l >"$BATS_TMPDIR/export.dump"
  [[ -s "$BATS_TMPDIR/export.dump" ]]

  run dokku "$PLUGIN_COMMAND_PREFIX:import" new_service <"$BATS_TMPDIR/export.dump"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run sql new_service new_service -c "SELECT tableowner FROM pg_tables WHERE tablename = 'owned_by_app';"
  assert_output "appuser"
}

@test "($PLUGIN_COMMAND_PREFIX:import) round trip preserves grants" {
  dokku "$PLUGIN_COMMAND_PREFIX:create" new_service

  sql l l -c "CREATE ROLE readuser; CREATE TABLE grant_test (id int); GRANT SELECT ON grant_test TO readuser;"
  sql new_service new_service -c "CREATE ROLE readuser;"

  dokku "$PLUGIN_COMMAND_PREFIX:export" l >"$BATS_TMPDIR/export.dump"
  [[ -s "$BATS_TMPDIR/export.dump" ]]

  run dokku "$PLUGIN_COMMAND_PREFIX:import" new_service <"$BATS_TMPDIR/export.dump"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run sql new_service new_service -c "SELECT grantee FROM information_schema.role_table_grants WHERE table_name = 'grant_test' AND privilege_type = 'SELECT' AND grantee = 'readuser';"
  assert_output "readuser"
}

@test "($PLUGIN_COMMAND_PREFIX:import) all-databases round trip preserves roles and ownership" {
  dokku "$PLUGIN_COMMAND_PREFIX:create" new_service

  sql l l -c "CREATE ROLE appuser; CREATE TABLE owned_by_app (id int); ALTER TABLE owned_by_app OWNER TO appuser;"

  # all-databases export carries role definitions, so the role does not need
  # to be pre-created in the target — that is the whole point of this path
  dokku "$PLUGIN_COMMAND_PREFIX:export" l --all-databases >"$BATS_TMPDIR/export.dump"
  [[ -s "$BATS_TMPDIR/export.dump" ]]

  run dokku "$PLUGIN_COMMAND_PREFIX:import" new_service --all-databases <"$BATS_TMPDIR/export.dump"
  echo "output: $output"
  echo "status: $status"
  assert_success

  # the import should have created appuser itself
  run sql new_service new_service -c "SELECT rolname FROM pg_roles WHERE rolname = 'appuser';"
  assert_output "appuser"

  # the table should be owned by appuser in the imported database
  run sql new_service l -c "SELECT tableowner FROM pg_tables WHERE tablename = 'owned_by_app';"
  assert_output "appuser"
}

@test "($PLUGIN_COMMAND_PREFIX:import) round trip" {
  dokku "$PLUGIN_COMMAND_PREFIX:create" new_service

  # the destination holds a record of its own, so reading the source's value
  # back afterwards says the import replaced rather than merged
  probe write l known
  probe write new_service clobbered

  dokku "$PLUGIN_COMMAND_PREFIX:export" l >"$BATS_TMPDIR/export.dump"
  [[ -s "$BATS_TMPDIR/export.dump" ]]

  run dokku "$PLUGIN_COMMAND_PREFIX:import" new_service <"$BATS_TMPDIR/export.dump"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run probe read new_service
  assert_output "known"
}
