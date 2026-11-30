# mercurius-printer: a CUPS queue that uploads every job to Paperless.
#   docs/services/mercurius.md#printer
FROM debian:trixie-20261123-slim

RUN apt-get update \
 && apt-get install --yes --no-install-recommends \
      cups \
      cups-client \
      cups-filters \
      avahi-daemon \
      dbus \
      curl \
      ca-certificates \
      iproute2 \
 && rm -rf /var/lib/apt/lists/* \
 && sed --in-place --regexp-extended \
      --expression 's|^ErrorLog .*|ErrorLog stderr|' \
      --expression 's|^AccessLog .*|AccessLog stderr|' \
      --expression 's|^PageLog .*|PageLog /dev/null|' \
      /etc/cups/cups-files.conf

COPY paperless.ppd /usr/share/ppd/paperless/paperless.ppd
# Mode 0755 (not 0700) so CUPS runs the backend as the unprivileged lp user.
COPY --chmod=0755 paperless-backend /usr/lib/cups/backend/paperless
COPY cupsd.conf.template /usr/local/share/mercurius-printer/cupsd.conf.template
COPY --chmod=0755 create-paperless-queue.sh entrypoint.sh /usr/local/bin/

# The queue ships in the image: cupsd loads spooled jobs at startup, before the
# entrypoint could run lpadmin, and drops jobs whose queue does not exist.
RUN create-paperless-queue.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
