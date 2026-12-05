#!/usr/bin/env bash
# test-loft-tui.sh — health_rows against a health --json fixture.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
eval "$(sed -n '/^health_rows() {/,/^}/p' "$ROOT/control-plane/loft-tui.sh")"

json='{"services":[
 {"service":"b","containers":{"containers":[{"name":"b-1","ok":true,"state":"running"}],"missing":[]},
  "endpoints":[{"label":"web","tier":"lan","url":"http://b","result":"ok","warn_only":false}]},
 {"service":"a","containers":{"containers":[{"name":"a-1","ok":false,"state":"exited","health":null}],"missing":["a-2"]},
  "endpoints":[{"label":"web","tier":"lan","url":"http://a","result":"warn","warn_only":true}]},
 {"service":"c","containers":{"containers":[],"missing":[]},"endpoints":[]}]}'

got="$(health_rows <<< "$json")"
want="$(printf '%s\n' \
  $'a\ta-1 [exited]\t-\t-\tfail' \
  $'a\ta-2\t-\t-\tmissing' \
  $'a\tweb (warn-only)\tlan\thttp://a\twarn (warn-only)' \
  $'b\tb-1\t-\t-\tok' \
  $'b\tweb\tlan\thttp://b\tok')"
if [[ "$got" == "$want" ]]; then echo "PASS health_rows"; else echo "FAIL health_rows"; diff <(echo "$want") <(echo "$got"); fail=1; fi
exit "$fail"
