#!/bin/sh
# Puts a backup back: takes a day's (e.g. "wed") from BACKUP_DIR, or downloads it, and restores it over the database,
# replacing everything in it, then puts the uploaded files back one by one. Run it by setting the backup service's CMD to
# "/backup/restore.sh wed" and deploying it; afterwards set the CMD back (empty) and deploy again, or a restart would
# restore once more. The same settings as backup.sh. Backups from before the files were kept apart (all in the dump) work too.
set -eu

. "$(dirname "$0")/common.sh"

name=${1:?Say which backup: mon, tue, wed, thu, fri, sat or sun.}
deadline=$(($(date +%s) + ${RESTORE_TIMEOUT:-7200}))
work=/tmp/restore
rm -rf "$work"
mkdir -p "$work"

# Says where <name> is on this machine, downloading it to $2 first when it's in S3.
fetch() {
  if [ -n "$dir" ]; then echo "$dir/$1"; else s3 "$1" -o "$2" && echo "$2"; fi
}

stored "$name.dump" || { echo "There's no $name.dump."; exit 1; }
dump=$(fetch "$name.dump" "$work/dump")

# Everything is checked before the database is touched.
list=""
if ! pg_restore --list "$dump" >"$work/contents"; then
  echo "$name.dump can't be read: nothing was changed."
  exit 1
fi
if ! grep -q 'TABLE DATA public stored_files ' "$work/contents"; then
  stored "$name.files" || { echo "There's no $name.files (the list of uploaded files): nothing was changed."; exit 1; }
  list=$(fetch "$name.files" "$work/files")
  cut -f1 "$list" >"$work/ids"
  while read -r id; do
    stored "files/$id" </dev/null || { echo "The uploaded file $id is missing: nothing was changed."; exit 1; }
  done <"$work/ids"
fi

echo "Restoring $name.dump over $POSTGRES_DB…"
run pg_restore --clean --if-exists --no-owner --no-privileges --single-transaction \
  -h "$POSTGRES_HOST" -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$dump"

if [ -n "$list" ]; then
  while read -r id; do
    echo "Putting back the uploaded file $id…"
    file=$(fetch "files/$id" "$work/file" </dev/null)
    # Sent as a large object (psql streams it), then made into the row's content.
    sql --single-transaction <<SQL
CREATE TEMP TABLE backed_up (id uuid, file_name text, content_type text, created_at timestamptz, size bigint);
\copy backed_up FROM '$list'
\lo_import '$file'
\set uploaded :LASTOID
INSERT INTO $FILES_TABLE (id, file_name, content_type, content, created_at)
SELECT id, file_name, content_type, lo_get(:uploaded), created_at FROM backed_up WHERE id = '$id';
SELECT 1 / (octet_length(f.content) = b.size)::int AS right_size FROM $FILES_TABLE f JOIN backed_up b USING (id) WHERE id = '$id' \g /dev/null
SELECT lo_unlink(:uploaded) \g /dev/null
SQL
    rm -f "$work/file"
  done <"$work/ids"
fi
rm -rf "$work"

echo "Restored $name. Set this service's CMD back (empty) and deploy it, so it goes back to taking backups."
exec sleep infinity
