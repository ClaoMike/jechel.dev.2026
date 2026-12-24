# Shared by backup.sh and restore.sh: the database, the storage (a folder or S3), and the time limit.

# The table uploads are kept in. Its rows are backed up file by file, not by pg_dump (see backup.sh).
FILES_TABLE=public.stored_files

export PGPASSWORD="$POSTGRES_PASSWORD"
dir=${BACKUP_DIR:-}
dir=${dir%/}

log() { echo "$(date -u '+%Y-%m-%d %H:%M:%S') $*"; }

# Runs a command within what's left until $deadline (seconds since 1970): it's stopped after that, and nothing new starts.
run() {
  left=$((deadline - $(date +%s)))
  [ "$left" -gt 0 ] || return 124
  timeout -k 10 "$left" "$@"
}

# psql with plain output, stopping at the first error. Pass it -c or -f, or the commands on its input.
sql() { run psql -X -A -t -q -v ON_ERROR_STOP=1 -h "$POSTGRES_HOST" -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"; }

s3() {
  key=$1
  shift
  run curl --fail --silent --show-error --aws-sigv4 "aws:amz:${S3_REGION:-auto}:s3" \
    --user "$S3_ACCESS_KEY_ID:$S3_SECRET_ACCESS_KEY" "$@" "${S3_ENDPOINT%/}/$S3_BUCKET/${S3_PREFIX:-}$key"
}

# Whether <name> is in the storage already.
stored() {
  if [ -n "$dir" ]; then [ -f "$dir/$1" ]; else s3 "$1" --head -o /dev/null 2>/dev/null; fi
}

# Puts the finished file $1 into the storage as $2. In a folder it's moved into place whole, never half there.
store() {
  if [ -n "$dir" ]; then mv "$1" "$dir/$2"; else s3 "$2" -T "$1" && rm -f "$1"; fi
}
