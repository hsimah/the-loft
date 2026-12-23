#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail

readonly PRINTER_QUEUE_NAME="Paperless"
readonly BACKEND_CONFIGURATION_FILE="/etc/cups/paperless-backend.conf"
readonly CUPSD_CONFIGURATION_TEMPLATE="/usr/local/share/mercurius-printer/cupsd.conf.template"
readonly CUPSD_CONFIGURATION_FILE="/etc/cups/cupsd.conf"
readonly AVAHI_CONFIGURATION_FILE="/etc/avahi/avahi-daemon.conf"
readonly LAN_ADDRESS_WAIT_SECONDS=120

: "${PAPERLESS_URL:?Set PAPERLESS_URL, e.g. https://paperless.loft.hsimah.com}"
: "${PAPERLESS_API_TOKEN:?Set PRINTER_PAPERLESS_TOKEN in services/mercurius/.env}"
: "${PRINTER_LAN_ADDRESS:?Set PRINTER_LAN_ADDRESS, the host address CUPS listens on}"
: "${PRINTER_LAN_SUBNET:?Set PRINTER_LAN_SUBNET, the subnet allowed to print}"

write_backend_configuration() {
  # printf %q keeps the values safe to source from bash inside the backend.
  {
    printf 'PAPERLESS_URL=%q\n' "${PAPERLESS_URL}"
    printf 'PAPERLESS_API_TOKEN=%q\n' "${PAPERLESS_API_TOKEN}"
    printf 'PAPERLESS_TAG_IDS=%q\n' "${PAPERLESS_TAG_IDS:-}"
  } >"${BACKEND_CONFIGURATION_FILE}"
  chown root:lp "${BACKEND_CONFIGURATION_FILE}"
  chmod 0640 "${BACKEND_CONFIGURATION_FILE}"
}

# Listening on an address the host does not hold yet would leave CUPS on
# loopback only until the next restart, so wait for it.
find_lan_interface_name() {
  local _attempt lan_interface_name
  for _attempt in $(seq 1 "${LAN_ADDRESS_WAIT_SECONDS}"); do
    lan_interface_name="$(ip -o -4 address show to "${PRINTER_LAN_ADDRESS}" | awk '{ print $2; exit }')"
    if [[ -n "${lan_interface_name}" ]]; then
      printf '%s' "${lan_interface_name}"
      return 0
    fi
    sleep 1
  done
  echo "No interface holds ${PRINTER_LAN_ADDRESS} after ${LAN_ADDRESS_WAIT_SECONDS} seconds" >&2
  return 1
}

write_cupsd_configuration() {
  sed --expression "s|@PRINTER_LAN_ADDRESS@|${PRINTER_LAN_ADDRESS}|g" \
    --expression "s|@PRINTER_LAN_SUBNET@|${PRINTER_LAN_SUBNET}|g" \
    "${CUPSD_CONFIGURATION_TEMPLATE}" >"${CUPSD_CONFIGURATION_FILE}"
  chown root:lp "${CUPSD_CONFIGURATION_FILE}"
  chmod 0640 "${CUPSD_CONFIGURATION_FILE}"
}

# Advertise on the LAN interface only, IPv4 only: CUPS does not listen on the
# host's IPv6 addresses, so an AAAA record would send clients to a closed port.
write_avahi_configuration() {
  local lan_interface_name="$1"
  cat >"${AVAHI_CONFIGURATION_FILE}" <<EOF
[server]
use-ipv4=yes
use-ipv6=no
allow-interfaces=${lan_interface_name}
ratelimit-interval-usec=1000000
ratelimit-burst=1000

[wide-area]
enable-wide-area=no

[publish]
publish-hinfo=no
publish-workstation=no
publish-aaaa-on-ipv4=no

[reflector]
enable-reflector=no
EOF
}

# A private D-Bus and avahi: the host's system bus is never mounted.
start_mdns_advertising() {
  echo "Starting container-local dbus and avahi-daemon"
  mkdir -p /run/dbus
  rm -f /run/dbus/pid /run/dbus/system_bus_socket /run/avahi-daemon/pid
  dbus-daemon --system --fork
  avahi-daemon --daemonize --no-chroot
  local _attempt
  for _attempt in $(seq 1 10); do
    avahi-daemon --check 2>/dev/null && return 0
    sleep 1
  done
  echo "avahi-daemon did not start" >&2
  return 1
}

# lpstat -r exits 0 whether or not cupsd answers; only its output tells.
wait_for_cupsd_to_accept_requests() {
  local _attempt
  for _attempt in $(seq 1 30); do
    if [[ "$(lpstat -r 2>/dev/null)" == "scheduler is running" ]]; then
      return 0
    fi
    sleep 1
  done
  echo "cupsd did not start within 30 seconds" >&2
  return 1
}

# A job the backend asked to retry is held until a release time that CUPS keeps
# only in /var/cache/cups/job.cache, not in the spool. After a recreate the job
# reloads from the spool held with no release time and would never run again.
# Nothing else holds jobs on this queue, so resume them all.
resume_jobs_held_for_retry() {
  local job_id
  for job_id in $(lpstat -o "${PRINTER_QUEUE_NAME}" | cut -d ' ' -f 1); do
    if lp -i "${job_id}" -H resume; then
      echo "Resumed spooled job ${job_id}"
    else
      echo "Could not resume spooled job ${job_id}" >&2
    fi
  done
}

# The queue itself is created at image build (create-paperless-queue.sh).
# Enabling here lets a restart resume a queue that a bad token paused.
update_paperless_queue() {
  lpadmin -p "${PRINTER_QUEUE_NAME}" -L "${PRINTER_LOCATION:-space-needle}"
  cupsenable "${PRINTER_QUEUE_NAME}"
  cupsaccept "${PRINTER_QUEUE_NAME}"
  resume_jobs_held_for_retry
  echo "Queue '${PRINTER_QUEUE_NAME}' ready at ipp://${PRINTER_LAN_ADDRESS}:631/printers/${PRINTER_QUEUE_NAME}"
}

write_backend_configuration
lan_interface_name="$(find_lan_interface_name)"
write_cupsd_configuration
write_avahi_configuration "${lan_interface_name}"
start_mdns_advertising

cupsd -f &
readonly CUPSD_PROCESS_ID=$!
trap 'kill -TERM "${CUPSD_PROCESS_ID}"' TERM INT

wait_for_cupsd_to_accept_requests
update_paperless_queue
# The first wait returns when the trap fires; the second waits for cupsd to stop.
wait "${CUPSD_PROCESS_ID}" || wait "${CUPSD_PROCESS_ID}"
