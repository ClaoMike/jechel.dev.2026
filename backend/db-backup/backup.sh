#!/bin/sh
# Backs the database up every night at BACKUP_HOUR (UTC, default 3), under the weekday's name: the last seven days
# are always there, each night replacing last week's. Into BACKUP_DIR (a volume, which the host backs up itself),
# or else uploaded to S3-compatible storage. A failure, or taking longer than BACKUP_TIMEOUT, stops it and rings the
# phone when NTFY_URL is set. RUN_NOW=1 also takes one at start (to try it out).
#
#   mon.dump … sun.dump     everything but the uploaded files' contents (pg_dump)
#   mon.files … sun.files   which uploaded files there were that day (id, name, type, date, size)
#   files/<id>              each uploaded file, once: they never change, so only new ones are copied
#
# The files are read a few MB at a time. pg_dump reads each one whole, and needs several times its size in memory on
# both sides: with large uploads that froze the 1 GB server, and the site with it.
#
# Needs: POSTGRES_HOST, POSTGRES_DB, POSTGRES_USER, POSTGRES_PASSWORD, and either
#        BACKUP_DIR (e.g. /backups, a mounted volume), or
#        S3_ENDPOINT (https://…), S3_BUCKET, S3_ACCESS_KEY_ID, S3_SECRET_ACCESS_KEY, optional S3_REGION (auto);
#        optional S3_PREFIX (e.g. "jechel/"), BACKUP_HOUR, BACKUP_TIMEOUT (seconds, default 3600),
#        NTFY_URL (https://ntfy.sh/<topic>), NTFY_TOKEN.
set -u

. "$(dirname "$0")/common.sh"

hour=$(printf '%02d' "${BACKUP_HOUR:-3}")
limit=${BACKUP_TIMEOUT:-3600}
# How much of a file is read at once.
CHUNK_BYTES=$((4 * 1024 * 1024))
# Unfinished work: next to where it ends up when that's a folder, so moving it there is instant.
work=${dir:-/tmp}/.backup

alert() {
  [ -n "${NTFY_URL:-}" ] || return 0
  message=$1
  if [ -n "${NTFY_TOKEN:-}" ]; then set -- -H "Authorization: Bearer $NTFY_TOKEN"; else set --; fi
  curl --silent --show-error --max-time 30 -H "Title: Database backup failed" -H "Priority: high" -H "Tags: warning" "$@" \
    -d "$message" "$NTFY_URL" >/dev/null || true
}

# The uploaded files there are now, one a line (tab-separated, as COPY writes them and restore.sh reads them back).
list_files() {
  sql -c "COPY (SELECT id, file_name, content_type, created_at, octet_length(content) FROM $FILES_TABLE ORDER BY id) TO STDOUT"
}

# Copies the file $1 ($2 bytes) into the storage, a chunk at a time.
copy_file() {
  : >"$work/file" || return 1
  from=1
  while [ "$from" -le "$2" ]; do
    sql -c "SELECT encode(substring(content FROM $from FOR $CHUNK_BYTES), 'base64') FROM $FILES_TABLE WHERE id = '$1'" |
      base64 -d >>"$work/file" || return 1
    from=$((from + CHUNK_BYTES))
  done
  if [ "$(wc -c <"$work/file")" -ne "$2" ]; then
    # Deleted from the site meanwhile: nothing to keep.
    [ "$(sql -c "SELECT count(*) FROM $FILES_TABLE WHERE id = '$1'")" = 0 ] && return 0
    log "The file $1 came out the wrong size."
    return 1
  fi
  store "$work/file" "files/$1"
}

# Copies the files listed in $1 that aren't in the storage yet.
copy_new_files() {
  while IFS='	' read -r id _ _ _ size; do
    stored "files/$id" && continue
    log "Copying the new file $id ($size bytes)…"
    # Its input is the list: nothing inside may read it.
    copy_file "$id" "$size" </dev/null || return 1
  done <"$1"
}

# Deletes the copies no day's list has any more. Only in a folder: S3 keeps them (a lifecycle rule can't tell them apart).
delete_old_files() {
  [ -n "$dir" ] || return 0
  cat "$dir"/*.files | cut -f1 | sort -u >"$work/kept" || return 1
  for file in "$dir"/files/*; do
    [ -f "$file" ] || continue
    grep -qxF "$(basename "$file")" "$work/kept" || rm -f "$file"
  done
}

take_backup() {
  rm -rf "$work"
  mkdir -p "$work" || return 1
  [ -z "$dir" ] || mkdir -p "$dir/files" || return 1

  # The files before the dump and again after it, so none the dump mentions is missing: not one deleted while it ran, nor
  # one uploaded then.
  list_files >"$work/before" && copy_new_files "$work/before" || return 1
  log "Dumping $POSTGRES_DB…"
  run pg_dump --format=custom --no-owner --no-privileges --exclude-table-data="$FILES_TABLE" \
    -h "$POSTGRES_HOST" -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f "$work/dump" || return 1
  list_files >"$work/after" && copy_new_files "$work/after" || return 1

  sort -u "$work/before" "$work/after" >"$work/files" || return 1
  size=$(du -h "$work/dump" | cut -f1)
  count=$(wc -l <"$work/files")
  store "$work/files" "$day.files" && store "$work/dump" "$day.dump" || return 1
  delete_old_files || return 1
  log "Backed up as $day.dump ($size) and $((count)) uploaded files."
}

backup() {
  day=$(date -u +%a | tr '[:upper:]' '[:lower:]')
  deadline=$(($(date +%s) + limit))
  take_backup
  result=$?
  rm -rf "$work"
  [ "$result" -ne 0 ] || return 0
  if [ "$(date +%s)" -ge "$deadline" ]; then reason="took longer than $limit seconds and was stopped"; else reason="failed"; fi
  log "The backup $reason."
  alert "The backup $reason: see the backup service's logs."
  return 1
}

[ "${RUN_NOW:-0}" = 1 ] && backup

log "Backing up every night at $hour:00 UTC."
done_on=""
while true; do
  today=$(date -u +%F)
  if [ "$(date -u +%H)" = "$hour" ] && [ "$today" != "$done_on" ]; then
    backup || true
    done_on=$today
  fi
  sleep 300
done
