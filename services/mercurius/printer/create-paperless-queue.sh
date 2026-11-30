#!/usr/bin/env bash
# Image build step: create the Paperless queue so printers.conf is in the image.
set -o errexit -o nounset -o pipefail

readonly PRINTER_QUEUE_NAME="Paperless"
readonly PAPERLESS_PPD_FILE="/usr/share/ppd/paperless/paperless.ppd"
readonly PRINTERS_CONFIGURATION_FILE="/etc/cups/printers.conf"
readonly CUPSD_CONFIGURATION_FILE="/etc/cups/cupsd.conf"

# A minimal cupsd.conf for the build; entrypoint.sh renders the real one.
# cupsd -c would move ServerRoot, and printers.conf with it, to that file's
# directory. DirtyCleanInterval 0 writes printers.conf as soon as lpadmin changes it.
printf 'Listen /run/cups/cups.sock\nDirtyCleanInterval 0\n' >"${CUPSD_CONFIGURATION_FILE}"
mkdir -p /run/cups

cupsd -f &
build_cupsd_process_id=$!

for _attempt in $(seq 1 30); do
  lpstat -r >/dev/null 2>&1 && break
  sleep 1
done

lpadmin -p "${PRINTER_QUEUE_NAME}" \
  -E \
  -v paperless:/ \
  -P "${PAPERLESS_PPD_FILE}" \
  -D "Upload to Paperless-ngx" \
  -o printer-is-shared=true \
  -o printer-error-policy=retry-job

for _attempt in $(seq 1 30); do
  grep -qE "^<(Default)?Printer ${PRINTER_QUEUE_NAME}>" "${PRINTERS_CONFIGURATION_FILE}" 2>/dev/null && break
  sleep 1
done

kill -TERM "${build_cupsd_process_id}"
wait "${build_cupsd_process_id}" || true
rm -f /run/cups/cups.sock

grep -qE "^<(Default)?Printer ${PRINTER_QUEUE_NAME}>" "${PRINTERS_CONFIGURATION_FILE}" \
  || { echo "${PRINTERS_CONFIGURATION_FILE} has no ${PRINTER_QUEUE_NAME} queue" >&2; exit 1; }
