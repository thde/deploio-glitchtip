#!/bin/sh
# Configures GlitchTip from the environment Deploio injects, then runs the given command.
# See https://docs.nine.ch/docs/deplo-io/configuration/deploio-connecting-to-services.md
set -eu

log() {
  echo "entrypoint: $*" >&2
}

die() {
  log "error: $*"
  exit 1
}

# Prints the name of the DSN variable of the attached service, or nothing if none is attached.
# $1: setting naming the service reference to use, $2: service kinds, in order of preference.
find_dsn_var() {
  setting=$1
  kinds=$2
  ref_name=$(printenv "$setting" || true)

  if [ -n "$ref_name" ]; then
    # Nine uppercases the reference name and replaces non-alphanumerics with "_".
    ref=$(printf '%s' "$ref_name" | tr '[:lower:]' '[:upper:]' | tr -c 'A-Z0-9' '_')
    for kind in $kinds; do
      var="NINE_${kind}_${ref}_DSN"
      if [ -n "$(printenv "$var" || true)" ]; then
        echo "$var"
        return
      fi
    done
    die "$setting=$ref_name is set, but no matching NINE_*_${ref}_DSN variable exists"
  fi

  pattern=$(printf '%s' "$kinds" | tr ' ' '|')
  vars=$(env | grep -Eo "^NINE_($pattern)_[A-Z0-9_]+_DSN=" | tr -d '=' | sort -u)
  count=$(printf '%s' "$vars" | grep -c . || true)
  if [ "$count" -gt 1 ]; then
    die "multiple services attached ($(printf '%s' "$vars" | tr '\n' ' ')); set $setting to the reference name to use"
  fi
  echo "$vars"
}

# Adds a database name to a DSN that has none (Business tier DSNs only point at the server).
with_db_name() {
  dsn=$1
  name=$2
  base=${dsn%%\?*}
  query=${dsn#"$base"}
  authority=${base#*://}
  case ${authority##*@} in
  */*) die "GLITCHTIP_DB_NAME is set, but the injected DSN already contains a database name" ;;
  esac
  echo "${base}/${name}${query}"
}

configure_database() {
  if [ -n "${DATABASE_URL:-}" ]; then
    log "using DATABASE_URL from the environment"
    return
  fi

  dsn_var=$(find_dsn_var GLITCHTIP_DB_SERVICE "PGDB PG")
  [ -n "$dsn_var" ] || die "no database configured: attach a PostgreSQL service or set DATABASE_URL"

  DATABASE_URL=$(printenv "$dsn_var")
  if [ -n "${GLITCHTIP_DB_NAME:-}" ]; then
    DATABASE_URL=$(with_db_name "$DATABASE_URL" "$GLITCHTIP_DB_NAME")
  fi

  # The DSN's sslmode=require encrypts but does not verify the server. The URL's
  # sslmode wins over DATABASE_SSLMODE in GlitchTip, so it is replaced here.
  ca_file=$(write_ca "${dsn_var%_DSN}_CA_CERT" db-ca.pem)
  if [ -n "$ca_file" ]; then
    DATABASE_URL=$(with_tls_verification "$DATABASE_URL" "${DATABASE_SSLMODE:-verify-ca}" "$ca_file")
  fi
  export DATABASE_URL
  log "using database from $dsn_var"
}

# Writes the PEM certificate in the given variable to a file and prints its path,
# or prints nothing if the variable is empty or not PEM.
write_ca() {
  ca=$(printenv "$1" || true)
  [ -n "$ca" ] || return 0
  case $ca in
  -----BEGIN*)
    file="${TMPDIR:-/tmp}/$2"
    printf '%s\n' "$ca" >"$file"
    log "trusting CA from $1"
    echo "$file"
    ;;
  *) log "warning: $1 is not a PEM certificate, ignoring it" ;;
  esac
}

# Replaces the DSN's sslmode and sets the CA to verify the server with.
with_tls_verification() {
  dsn=$1
  mode=$2
  ca_file=$3
  base=${dsn%%\?*}
  query=${dsn#"$base"}
  query=$(printf '%s' "${query#\?}" | tr '&' '\n' | grep -vE '^(sslmode|sslrootcert)=' | tr '\n' '&' || true)
  echo "${base}?${query}sslmode=${mode}&sslrootcert=${ca_file}"
}

# DuckDB archival drops Postgres partitions even when it has nowhere to write
# them, so it is only turned on with a bucket.
configure_cold_storage() {
  if [ -n "${GLITCHTIP_ENABLE_DUCKDB+x}" ]; then
    return
  fi
  if [ -n "${GLITCHTIP_COLD_STORAGE_BUCKET:-}${AWS_STORAGE_BUCKET_NAME:-}" ]; then
    export GLITCHTIP_ENABLE_DUCKDB=true
    log "archiving old events to the S3 bucket"
  else
    export GLITCHTIP_ENABLE_DUCKDB=false
  fi
}

configure_valkey() {
  # Set, even if empty: an empty VALKEY_URL is GlitchTip's switch to use Postgres instead.
  if [ -n "${VALKEY_URL+x}${REDIS_URL+x}${VALKEY_HOST:-}${REDIS_HOST:-}" ]; then
    log "using Valkey settings from the environment"
    return
  fi

  dsn_var=$(find_dsn_var GLITCHTIP_KVS_SERVICE "KVS")
  if [ -z "$dsn_var" ]; then
    # GlitchTip would otherwise try redis://redis:6379.
    export VALKEY_URL=""
    log "no Key-Value Store attached, using PostgreSQL for queue, cache and sessions"
    return
  fi

  VALKEY_URL=$(printenv "$dsn_var")
  export VALKEY_URL
  log "using Key-Value Store from $dsn_var"

  # The DSN uses TLS (rediss://). Trust the injected CA, if any, unless one is configured.
  if [ -z "${VALKEY_SSL_CA_CERTS:-}" ]; then
    ca_file=$(write_ca "${dsn_var%_DSN}_CA_CERT" kvs-ca.pem)
    if [ -n "$ca_file" ]; then
      export VALKEY_SSL_CA_CERTS="$ca_file"
    fi
  fi
}

# Restricts ALLOWED_HOSTS to the public URL's host. Health probes send the pod
# IP as Host, which GlitchTip allows only via POD_IP; Deploio does not set it.
configure_hosts() {
  if [ -z "${ALLOWED_HOSTS+x}" ] && [ -n "${GLITCHTIP_DOMAIN:-}" ]; then
    host=${GLITCHTIP_DOMAIN#*://}
    host=${host%%/*}
    export ALLOWED_HOSTS="${host%:*}"
    log "allowing host $ALLOWED_HOSTS"
  fi
  if [ -z "${POD_IP:-}" ]; then
    POD_IP=$(hostname -i | cut -d' ' -f1)
    export POD_IP
  fi
}

configure_database
configure_valkey
configure_cold_storage
configure_hosts

exec "$@"
