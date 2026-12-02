#!/usr/bin/env bats
load test_helper

setup() {
  dokku "$PLUGIN_COMMAND_PREFIX:create" l
}

teardown() {
  dokku "$PLUGIN_COMMAND_PREFIX:destroy" l -f
  rm -f "$BATS_TMPDIR/export.dump"
}

@test "($PLUGIN_COMMAND_PREFIX:export) error when there are no arguments" {
  run dokku "$PLUGIN_COMMAND_PREFIX:export"
  assert_contains "${lines[*]}" "Please specify a valid name for the service"
}

@test "($PLUGIN_COMMAND_PREFIX:export) error when service does not exist" {
  run dokku "$PLUGIN_COMMAND_PREFIX:export" not_existing_service
  assert_contains "${lines[*]}" "service not_existing_service does not exist"
}

@test "($PLUGIN_COMMAND_PREFIX:export) success with SSH_TTY" {
  if [[ -n "$GITHUB_WORKFLOW" ]]; then
    skip "No tty is available on Github Actions"
  fi
  export SSH_TTY=$(tty)
  run dokku "$PLUGIN_COMMAND_PREFIX:export" l
  echo "output: $output"
  echo "status: $status"
  assert_exit_status 0
}

@test "($PLUGIN_COMMAND_PREFIX:export) dump includes table ownership" {
  sql l l -c "CREATE ROLE appuser; CREATE TABLE owned_by_app (id int); ALTER TABLE owned_by_app OWNER TO appuser;"

  dokku "$PLUGIN_COMMAND_PREFIX:export" l >"$BATS_TMPDIR/export.dump"
  [[ -s "$BATS_TMPDIR/export.dump" ]]

  # pg_restore -f - converts the custom-format dump to plain SQL without
  # connecting to any database; the owner name must appear because --no-owner
  # is no longer passed to pg_dump
  run docker container exec -i "dokku.$PLUGIN_COMMAND_PREFIX.l" pg_restore -f - <"$BATS_TMPDIR/export.dump"
  assert_contains "${output}" "appuser"
}

@test "($PLUGIN_COMMAND_PREFIX:export) dump includes grants" {
  sql l l -c "CREATE ROLE readuser; CREATE TABLE grant_test (id int); GRANT SELECT ON grant_test TO readuser;"

  dokku "$PLUGIN_COMMAND_PREFIX:export" l >"$BATS_TMPDIR/export.dump"
  [[ -s "$BATS_TMPDIR/export.dump" ]]

  run docker container exec -i "dokku.$PLUGIN_COMMAND_PREFIX.l" pg_restore -f - <"$BATS_TMPDIR/export.dump"
  assert_contains "${output}" "readuser"
}

@test "($PLUGIN_COMMAND_PREFIX:export) all-databases dump includes role definitions" {
  sql l l -c "CREATE ROLE appuser;"

  dokku "$PLUGIN_COMMAND_PREFIX:export" l --all-databases >"$BATS_TMPDIR/export.dump"
  [[ -s "$BATS_TMPDIR/export.dump" ]]

  # the dump is plain SQL; grep it directly for the role creation statement
  run grep "appuser" "$BATS_TMPDIR/export.dump"
  assert_success
}

@test "($PLUGIN_COMMAND_PREFIX:export) all-databases dump includes role memberships" {
  sql l l -c "CREATE ROLE grouprole; CREATE ROLE memberrole; GRANT grouprole TO memberrole;"

  dokku "$PLUGIN_COMMAND_PREFIX:export" l --all-databases >"$BATS_TMPDIR/export.dump"
  [[ -s "$BATS_TMPDIR/export.dump" ]]

  run grep "grouprole" "$BATS_TMPDIR/export.dump"
  assert_success
}

@test "($PLUGIN_COMMAND_PREFIX:export) success without SSH_TTY" {
  unset SSH_TTY
  run dokku "$PLUGIN_COMMAND_PREFIX:export" l
  echo "output: $output"
  echo "status: $status"
  assert_exit_status 0
}
