#!/usr/bin/env bash
# Migrate the Cosmo ledger database kanbanos_bridge from the current Databend
# (default http://127.0.0.1:18000, substrate-prod-databend) to the Nomad
# Databend (default http://127.0.0.1:8000, cosmo-databend job), table by
# table: DDL + rows, then compare row counts and fail loudly on any mismatch.
#
# Credentials are read from ~/.omega-bridge/databend-omega.pass (mode 600,
# never echoed or passed on a command line; read by the embedded python from
# the path below). By default the source connection is user omega_prime and
# the target is user root with the same password (the cosmo-databend job's
# QUERY_DEFAULT_PASSWORD Nomad variable is set from this same file; see
# docs/deploy-nomad.md).
#
# --dry-run reads only the source, prints the table list and row counts, and
# makes no changes to either endpoint.
# A real run creates the database/tables on the target (CREATE TABLE IF NOT
# EXISTS) and inserts rows. It refuses to overwrite a target table that
# already has rows unless --force is given (which truncates each non-empty
# target table before inserting). The legacy substrate-prod-databend container
# is NOT stopped by this script; stop it only after the counts match and
# cosmo-host has been pointed at the new Databend.
#
# Usage: cosmo_host/deploy/nomad/migrate-databend.sh [options]
#   --dry-run              source-only plan; no writes
#   --source-url URL       default http://127.0.0.1:18000
#   --target-url URL       default http://127.0.0.1:8000
#   --database NAME        default kanbanos_bridge
#   --password-file PATH   default ~/.omega-bridge/databend-omega.pass
#   --source-user USER     default omega_prime
#   --target-user USER     default root
#   --force                truncate non-empty target tables before importing
set -euo pipefail

die() { printf 'migrate-databend.sh: ERROR: %s\n' "$*" >&2; exit 1; }
usage() {
	sed -n '2,45p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

dry_run=0
source_url=${SOURCE_URL:-http://127.0.0.1:18000}
target_url=${TARGET_URL:-http://127.0.0.1:8000}
database=${DATABASE:-kanbanos_bridge}
password_file=${PASSWORD_FILE:-$HOME/.omega-bridge/databend-omega.pass}
source_user=${SOURCE_USER:-omega_prime}
target_user=${TARGET_USER:-root}
force=0

while (($# > 0)); do
	case "$1" in
	--dry-run)
		dry_run=1
		shift
		;;
	--source-url)
		(($# >= 2)) || die "--source-url needs a value"
		source_url=$2
		shift 2
		;;
	--target-url)
		(($# >= 2)) || die "--target-url needs a value"
		target_url=$2
		shift 2
		;;
	--database)
		(($# >= 2)) || die "--database needs a value"
		database=$2
		shift 2
		;;
	--password-file)
		(($# >= 2)) || die "--password-file needs a value"
		password_file=$2
		shift 2
		;;
	--source-user)
		(($# >= 2)) || die "--source-user needs a value"
		source_user=$2
		shift 2
		;;
	--target-user)
		(($# >= 2)) || die "--target-user needs a value"
		target_user=$2
		shift 2
		;;
	--force)
		force=1
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		die "unknown argument: $1 (try --help)"
		;;
	esac
done

command -v python3 >/dev/null || die "python3 is required"
[[ -r $password_file ]] || die "credential file $password_file is missing or unreadable"
perms=$(stat -c '%a' "$password_file" 2>/dev/null || true)
if [[ -n $perms && $perms != 600 && $perms != 400 ]]; then
	printf 'migrate-databend.sh: WARN: %s has mode %s, expected 600\n' "$password_file" "$perms" >&2
fi
[[ ${#database} -gt 0 ]] || die "database name must not be empty"
[[ $database =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "database name must be a simple identifier: $database"

export MD_DRY_RUN="$dry_run"
export MD_SOURCE_URL="$source_url"
export MD_TARGET_URL="$target_url"
export MD_DATABASE="$database"
export MD_PASSWORD_FILE="$password_file"
export MD_SOURCE_USER="$source_user"
export MD_TARGET_USER="$target_user"
export MD_FORCE="$force"

python3 - <<'PY'
import base64
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

BATCH_ROWS = 500
BATCH_BYTES = 900_000


def fail(message):
    print(f"migrate-databend.sh: ERROR: {message}", file=sys.stderr)
    sys.exit(1)


def password():
    path = Path(os.environ["MD_PASSWORD_FILE"]).expanduser()
    try:
        value = path.read_text().strip()
    except OSError as exc:
        fail(f"cannot read credential file {path}: {exc.strerror or exc}")
    if not value:
        fail(f"credential file {path} is empty")
    return value


class Databend:
    def __init__(self, url, user, secret, database):
        self.url = url.rstrip("/")
        self.database = database
        token = base64.b64encode(f"{user}:{secret}".encode()).decode()
        self.headers = {"Authorization": "Basic " + token, "Content-Type": "application/json"}

    def _request(self, url, body=None):
        data = None if body is None else json.dumps(body).encode()
        req = urllib.request.Request(url, data=data, headers=self.headers, method="POST" if body is not None else "GET")
        try:
            with urllib.request.urlopen(req, timeout=120) as resp:
                return json.loads(resp.read())
        except urllib.error.HTTPError as exc:
            snippet = exc.read().decode(errors="replace")[:400]
            raise RuntimeError(f"HTTP {exc.code} from {self.url}: {snippet}") from exc
        except urllib.error.URLError as exc:
            raise RuntimeError(f"cannot reach {self.url}: {exc.reason}") from exc
        except json.JSONDecodeError as exc:
            raise RuntimeError(f"non-JSON response from {self.url}: {exc}") from exc

    def query(self, sql):
        body = {
            "sql": sql,
            "session": {"database": self.database},
            "pagination": {
                "wait_time_secs": 30,
                "max_rows_in_buffer": 50_000,
                "max_rows_per_page": 50_000,
            },
        }
        response = self._request(self.url + "/v1/query", body)
        rows = []
        schema = []
        while True:
            if isinstance(response, dict):
                err = response.get("error")
                if err:
                    message = err.get("message") if isinstance(err, dict) else str(err)
                    raise RuntimeError(f"SQL failed: {message}")
                if not schema:
                    schema = response.get("schema") or []
                rows.extend(response.get("data") or [])
                next_uri = response.get("next_uri")
            else:
                next_uri = None
            if not next_uri:
                break
            response = self._request(self.url + next_uri)
        return schema, rows


def ident(name):
    if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", name):
        raise RuntimeError(f"unsafe identifier: {name!r}")
    return f"`{name}`"


def sql_quote(value):
    text = str(value).replace("\\", "\\\\").replace("'", "''")
    return "'" + text + "'"


def base_type(coltype):
    t = (coltype or "").strip()
    if t.startswith("Nullable(") and t.endswith(")"):
        t = t[9:-1]
    return t.upper()


def sql_literal(value, coltype):
    if value is None:
        return "NULL"
    base = base_type(coltype)
    if base in ("BOOLEAN", "BOOL"):
        if isinstance(value, bool):
            return "TRUE" if value else "FALSE"
        return "TRUE" if str(value).strip().lower() in ("true", "1") else "FALSE"
    if any(base.startswith(p) for p in ("INT", "UINT", "FLOAT", "DECIMAL", "DOUBLE")):
        text = str(value)
        if re.fullmatch(r"-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?", text):
            return text
        return sql_quote(text)
    if isinstance(value, bool):
        return "TRUE" if value else "FALSE"
    if isinstance(value, (dict, list)):
        return sql_quote(json.dumps(value, separators=(",", ":"), ensure_ascii=False))
    return sql_quote(value)


def adapt_ddl(ddl, database, table):
    pattern = re.compile(
        r"^\s*CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?[`\"]?[^`\"\s(]+[`\"]?\s*",
        re.IGNORECASE,
    )
    if not pattern.match(ddl):
        raise RuntimeError(f"unsupported object DDL for {table}: {ddl[:120]}")
    return pattern.sub(f"CREATE TABLE IF NOT EXISTS {ident(database)}.{ident(table)} ", ddl, count=1)


def list_tables(client, database):
    _, rows = client.query(f"SHOW TABLES FROM {ident(database)}")
    tables = []
    for row in rows:
        if row and row[0] is not None:
            tables.append(str(row[0]))
    return sorted(tables)


def count_rows(client, database, table):
    _, rows = client.query(f"SELECT COUNT(*) FROM {ident(database)}.{ident(table)}")
    return int(rows[0][0])


def main():
    dry_run = os.environ["MD_DRY_RUN"] == "1"
    database = os.environ["MD_DATABASE"]
    force = os.environ["MD_FORCE"] == "1"
    source_url = os.environ["MD_SOURCE_URL"]
    target_url = os.environ["MD_TARGET_URL"]
    secret = password()

    source = Databend(source_url, os.environ["MD_SOURCE_USER"], secret, database)
    try:
        tables = list_tables(source, database)
    except Exception as exc:
        fail(f"source {source_url}: {exc}")

    counts = {}
    print(f"source: {source_url} database {database} ({len(tables)} tables)")
    for table in tables:
        try:
            counts[table] = count_rows(source, database, table)
        except Exception as exc:
            fail(f"source {source_url}: cannot count {database}.{table}: {exc}")
        print(f"  {table} rows={counts[table]}")
    total = sum(counts.values())
    print(f"source total: {len(tables)} tables, {total} rows")

    if dry_run:
        print(f"DRY RUN: {len(tables)} tables, {total} rows in {database}; no target writes")
        return

    target = Databend(target_url, os.environ["MD_TARGET_USER"], secret, "default")
    try:
        target.query("SELECT 1")
    except Exception as exc:
        fail(f"target {target_url}: {exc}")
    try:
        target.query(f"CREATE DATABASE IF NOT EXISTS {ident(database)}")
    except Exception as exc:
        fail(f"target {target_url}: cannot create database {database}: {exc}")

    try:
        existing = set(list_tables(target, database))
    except Exception as exc:
        fail(f"target {target_url}: cannot list {database} tables: {exc}")

    failures = []
    for table in tables:
        try:
            schema, rows = source.query(f"SELECT * FROM {ident(database)}.{ident(table)}")
            _, ddl_rows = source.query(f"SHOW CREATE TABLE {ident(database)}.{ident(table)}")
        except Exception as exc:
            fail(f"source {source_url}: cannot export {database}.{table}: {exc}")
        if not ddl_rows or len(ddl_rows[0]) < 2:
            fail(f"source {source_url}: SHOW CREATE TABLE {database}.{table} returned no DDL")
        ddl = adapt_ddl(str(ddl_rows[0][1]), database, table)
        columns = [entry["name"] for entry in schema]
        col_types = [entry.get("type", "String") for entry in schema]
        expected = counts[table]
        if len(rows) != expected:
            fail(f"source {source_url}: {table} changed during migration (counted {expected}, exported {len(rows)})")

        try:
            if table not in existing:
                target.query(ddl)
            else:
                current = count_rows(target, database, table)
                if current > 0:
                    if not force:
                        fail(
                            f"target table {database}.{table} already has {current} rows; "
                            "rerun with --force to truncate and re-import"
                        )
                    target.query(f"TRUNCATE TABLE {ident(database)}.{ident(table)}")
                    print(f"  truncated target {table} ({current} rows) because --force")
        except SystemExit:
            raise
        except Exception as exc:
            fail(f"target {target_url}: cannot prepare {database}.{table}: {exc}")

        col_sql = ", ".join(ident(c) for c in columns)
        batch = []
        batch_bytes = 0
        inserted = 0

        def flush():
            nonlocal batch, batch_bytes, inserted
            if not batch:
                return
            sql = f"INSERT INTO {ident(database)}.{ident(table)} ({col_sql}) VALUES " + ", ".join(batch)
            try:
                target.query(sql)
            except Exception as exc:
                fail(f"target {target_url}: insert into {database}.{table} failed after {inserted} rows: {exc}")
            inserted += len(batch)
            batch = []
            batch_bytes = 0

        for row in rows:
            values = []
            for idx, value in enumerate(row):
                coltype = col_types[idx] if idx < len(col_types) else "String"
                values.append(sql_literal(value, coltype))
            tuple_sql = "(" + ", ".join(values) + ")"
            batch.append(tuple_sql)
            batch_bytes += len(tuple_sql)
            if len(batch) >= BATCH_ROWS or batch_bytes >= BATCH_BYTES:
                flush()
        flush()

        try:
            got = count_rows(target, database, table)
        except Exception as exc:
            fail(f"target {target_url}: cannot count {database}.{table}: {exc}")
        if got != expected:
            print(f"MISMATCH {table} source={expected} target={got}", file=sys.stderr)
            failures.append((table, expected, got))
        else:
            print(f"OK {table} rows={expected}")

    if failures:
        for table, expected, got in failures:
            print(f"MISMATCH {table} source={expected} target={got}", file=sys.stderr)
        fail(f"{len(failures)} table(s) row count mismatch; migration INCOMPLETE")
    print(f"SUMMARY: {len(tables)} tables migrated, {total} rows, all row counts match")


try:
    main()
except SystemExit:
    raise
except Exception as exc:
    fail(str(exc))
PY
