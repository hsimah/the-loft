# Mercurius — household wiki and documents

[Compose](../../services/mercurius/docker-compose.yml) runs the household wiki and document archive on space-needle. [SilverBullet](https://docs.silverbullet.md) (`silverbullet`) holds plans, trips, places, projects, lists and notes about documents as plain markdown. [Paperless-ngx](https://docs.paperless-ngx.com) (`paperless`) stores financial, medical and personal records, with Postgres (`mercurius-db`), Valkey (`mercurius-redis`), and Gotenberg and Tika (`mercurius-gotenberg`, `mercurius-tika`) for email and office files. Named for the Roman god of commerce and communication, and the planet Mercury. A network [printer](#printer) (`mercurius-printer`) files whatever is printed to it in Paperless. Plan and later work: [automation plans](../automation/mercurius.md).

| Path | Contents |
|---|---|
| `/mammoth/mercurius/paperless` | Paperless's `data`, `media` (originals and archived PDFs), `consume`, `export` |
| `/mammoth/mercurius/gpt` | paperless-gpt's `config`, `db`, `prompts` |
| `/mammoth/mercurius/silverbullet` | SilverBullet's data folder, with each space's revisions |
| `/mammoth/mercurius/printer` | The [printer](#printer)'s CUPS spool: jobs waiting for Paperless |
| `/opt/mercurius/db` | Postgres, on the NVMe like Hubbl's |

Valkey, Celery's broker, is a named volume. Nothing is encrypted at rest. [host.conf](../../hosts/space-needle/host.conf) lists the directories and `loft-ctl setup` creates them. The wiki may hold anything, including amounts, document details and OCR text.

## Isolation

- **Unmounted means down.** Every bind uses `create_host_path: false`, so if `/mammoth` or `/opt` is not mounted Docker refuses to start the group rather than initialise an empty archive or wiki.
- **No route out.** The group's own network and `mercurius-proxy` are both Docker `internal` networks. `mercurius-proxy` is shared only with Caddy, through space-needle's [Mushr override](../../hosts/space-needle/overrides/mushr/docker-compose.override.yml). Nothing in the group is on `loft-proxy`. The one exception is Paperless and paperless-gpt, which may reach llama-swap on helarctos and nothing else ([model egress](#model-egress)).
- **SilverBullet has no route out.** `SB_SHELL_BACKEND=off` disables the server shell for every space, and the `-slim` image has no Runtime API. The HTTP proxy (`net.proxyFetch`) reaches only the group's internal network, where Paperless is `http://paperless:8000`. Libraries and plugs that fetch from the internet cannot be installed.
- **Access.** `https://wiki.loft.hsimah.com` and `https://paperless.loft.hsimah.com`, LAN only; never on the tunnel.

## Accounts

- **SilverBullet:** one account each on the `Home` space: the first is an admin, which gets `write` on every space without being listed as a member; the second is a member with `write`. In SilverBullet, `write` includes authoring Space Lua that runs in the other person's browser, so only trusted people get it. `sputnik` is the chat tools' account: not an admin, a `write` member, with an API token ([Household tools](sputnik.md#household-tools)).
- **Space binding:** `Home` is bound to the path prefix `/home`, not a hostname, so the wiki is `https://wiki.loft.hsimah.com/home/` and its HTTP API `https://wiki.loft.hsimah.com/home/.fs`.
- **Paperless:** one shared archive with an account each, both superusers: owners otherwise hide documents from each other, and either superuser can reset the other's password or two-factor. Enable two-factor authentication on both (Profile → Two-factor authentication).

## Setup

1. Copy [.env.example](../../services/mercurius/.env.example) and generate `DB_PASSWORD` and `PAPERLESS_SECRET_KEY` with `openssl rand -hex 32` **before** the first start.
2. `loft-ctl setup` creates the `mercurius-proxy` and `mercurius-llm` networks and installs the egress firewall. Then `loft-ctl start mushr` recreates Caddy on `mercurius-proxy`.
3. `loft-ctl start mercurius`, then `loft-ctl health mercurius`.
4. Paperless: open `https://paperless.loft.hsimah.com` and create the first account, which becomes the superuser. Create the second under Settings → Users & Groups as a superuser too, and turn on two-factor for both.
5. SilverBullet: open `https://wiki.loft.hsimah.com`. The setup wizard creates the first admin account, then the first space: `Home`, bound to the prefix `/home`. In the dashboard, create the second account and add it to `Home` with `write`; set each account's full name and email, which revisions are attributed to. Turn on revisions in **Managed** mode, with no remote.
6. Confirm the way out is only the model route ([model egress](#model-egress)).

## Wiki revisions

Each space's history is a git repository in its folder, managed by SilverBullet, with no remote ([docs](https://docs.silverbullet.md/Revisions)). SilverBullet commits about 30 seconds after editing stops. Browse and restore pages with the `Revisions: *` commands. Until [backups](#backups) return it is one copy.

## Model egress

Paperless (`paperless`) and [paperless-gpt](https://github.com/icereed/paperless-gpt) (`paperless-gpt`, profile `ocr`) are the only Mercurius containers with a route out, and the route reaches llama-swap on helarctos (`192.168.86.21:8080`) and nothing else. SilverBullet, the database, Valkey, Gotenberg and Tika stay on internal networks.

- **Bridge:** `mercurius-llm`, created by `loft-ctl setup` with a fixed bridge name. Both containers also stay on the group's internal network, where Paperless is `http://paperless:8000`.
- **Firewall:** [mercurius-egress.nft](../../hosts/space-needle/mercurius-egress.nft) allows that one address and port from the bridge and drops everything else, including DNS, IPv6 and traffic to space-needle itself. [loft-mercurius-egress.service](../../hosts/space-needle/loft-mercurius-egress.service) loads it before Docker starts; space-needle's [bootstrap](../../hosts/space-needle/bootstrap) installs both. It owns one nft table and never flushes Docker's rules.
- **Start order:** the group references the external `mercurius-llm` bridge, so run `loft-ctl setup` (which creates it) before `loft-ctl start mercurius`.
- **No DNS:** `helarctos` resolves through `extra_hosts`, pinned to the address the firewall allows. If helarctos's address changes, change both.
- **No login:** paperless-gpt has none, so it has no Caddy route. Its page listens on `127.0.0.1:8081`; reach it with `ssh -L 8081:localhost:8081 adminhabl@space-needle`.

Probe with the profile running. The two `/health` calls must answer and the others must fail, by refusal or timeout:

```bash
sudo docker exec paperless-gpt wget -T 5 -qO- http://192.168.86.21:8080/health
sudo docker exec paperless-gpt wget -T 5 -qO- http://192.168.86.28
sudo docker exec paperless-gpt wget -T 5 -qO- http://1.1.1.1
sudo docker exec paperless curl -sS -m 5 http://192.168.86.21:8080/health
sudo docker exec paperless curl -sS -m 5 http://1.1.1.1
```

## Second-pass OCR

Paperless ingests every document as it arrives and keeps what it extracts: a PDF's embedded text layer, or Tesseract's reading of a scan. A second pass is on demand, for documents whose text is bad (older PDFs, odd layouts, poor scans): tag the document `paperless-gpt-ocr-auto` (bulk edit works for many). paperless-gpt then reads it again with a vision model on helarctos: it polls Paperless's API for documents carrying the tag, renders each page, sends it to `glm-ocr` at temperature 0, and writes the recognised text back. Two independent readings let a later job flag documents where they disagree ([plan](../automation/documents.md#scanning-ocr-and-re-checking)). paperless-gpt's own suggestions (titles, tags) are off; Paperless's [built-in AI](#built-in-ai) does that.

Settings are in [Compose](../../services/mercurius/docker-compose.yml). `glm-ocr` and `paddleocr-vl` expect fixed task prompts (`Text Recognition:` and `OCR:`), so set `ocr_prompt.tmpl` to the one for the model in use. One page at a time goes in as an image, which is how the models skipped regions in [the first test](../automation/models.md#household-roster).

Set up, one step at a time, after the model egress is installed:

1. In Paperless, create an API token (admin → Auth Tokens) and a tag `paperless-gpt-ocr-auto`. Put the token, helarctos's `LLAMA_SWAP_API_KEY` and `COMPOSE_PROFILES=ocr` in Mercurius's `.env`, then `loft-ctl start mercurius`.
2. Run the probes above.
3. Replace the OCR prompt: `printf 'Text Recognition:' | sudo tee /mammoth/mercurius/gpt/prompts/ocr_prompt.tmpl`, then restart `paperless-gpt`. The default prompt gives the model Paperless's Tesseract text and asks it to correct it, which anchors the second reading on the first and defeats the comparison; the plain task prompt gives it the page image alone.
4. Try it on a non-sensitive document: tag it by hand and confirm what changes in its content. No workflow tags new documents, so nothing is re-read unless you ask. Leave `OCR_SKIP_DIGITAL_PAGES` off: with it on, a pass on a born-digital PDF may skip pages it judges to have a clean text layer.

paperless-gpt's `db` holds a run log and undo history.

## Built-in AI

Paperless's own AI is enabled in [Compose](../../services/mercurius/docker-compose.yml) and points at llama-swap (`PAPERLESS_AI_*`): suggestions on a document, and chat. Both work (2026-10-29) and both are slow: a suggestion on a long document or a chat answer can take a minute or more, and the suggest button spins until it returns. Chat sources are listed by title, and imported documents are titled by their original filename.

- **Chat and suggestions:** `qwen3.6-35b-a3b`, resident on helarctos (D18, [models](../automation/models.md#sharing-the-gpu)). Only the first request after llama-swap starts waits 23–36 s while it loads. It has one slot, shared with the chat tools, so requests queue. The request timeout is 300 s.
- **Embeddings:** `embeddinggemma`, resident. They pick the documents chat answers from and the similar documents a suggestion uses as context. Paperless indexes every document daily (`PAPERLESS_LLM_INDEX_TASK_CRON`, default 02:10), so the first run on a full archive is long; add the variable to Compose to move it.
- **More like this** is not AI: it runs on the full-text (Tantivy) index. On 3.3.4 and 3.4.0 it returns nothing once the index holds deleted entries, which updates leave behind; Paperless logs `More Like This scoring panicked`. A reindex should clear it until documents change again ([maintenance](../../plans/maintenance.md)).
- **Key:** helarctos's `LLAMA_SWAP_API_KEY` in Mercurius's `.env`. Without it, AI requests fail with 401.
- **What leaves:** document text goes to helarctos over the LAN, as plain HTTP, for each request. It is held in memory there and not logged: after a real ID document went through, the container logs of llama-swap (helarctos), Paperless and paperless-gpt held no document text or image data. After the bulk second-pass OCR, paperless-gpt's log held large serialized text, probably document text; not yet checked ([plan](../automation/documents.md#llm-improvements)). Recheck after changing llama-swap's `logLevel`; its in-memory `/logs` buffer is not on disk and clears when the container is recreated.
- **Models:** fetch commands are under [Paperless models](sputnik.md#paperless-models).

## Printer

`mercurius-printer` (profile `printer`, [build](../../services/mercurius/printer/)) is a network printer, queue `Paperless`, that phones and laptops find over AirPrint, Mopria and IPP Everywhere. Each job reaches the backend as a PDF with its text layer (the PPD's final format), and the backend posts it to Paperless's `post_document` with the title the app gave the job. Manual URI: `ipp://192.168.86.28:631/printers/Paperless`.

- **Who can print:** CUPS listens on `192.168.86.28` and loopback and accepts jobs from `192.168.86.0/24` only. Tailnet clients (even through space-needle's advertised route), Docker containers and `Loft DMZ` guests are refused. No login: anyone on the main Wi-Fi can file a document. Web interface off; administer with `sudo docker exec mercurius-printer lpadmin …`.
- **Discovery:** host networking, because mDNS does not cross a Docker bridge. avahi and D-Bus run inside the container; the host's system bus is never mounted. avahi advertises on the interface holding `192.168.86.28` only, IPv4 only, since CUPS does not listen on the host's IPv6 addresses. It shares 5353/udp with Home Assistant, Music Assistant and Glances; avahi's warning about another mDNS stack is expected.
- **Into Paperless:** through Caddy at `https://paperless.loft.hsimah.com`, like any LAN client, resolved through Mushr (`dns: 192.168.86.28`, since `daemon.json` gives containers public DNS), with the token of a dedicated user. Every upload is tagged `printer-inbox` (`PRINTER_PAPERLESS_TAG_IDS`). Uploads are owned by that user; both household accounts are superusers and see them. Printed PDFs keep their text, so they need no second-pass OCR.
- **Spool:** `/mammoth/mercurius/printer`, so jobs waiting for Paperless survive a recreate. The queue is created in the image, because cupsd loads spooled jobs before the entrypoint runs, and the entrypoint resumes jobs held for retry, whose release time CUPS keeps only in an unpersisted cache. Uploaded files are deleted. cupsd resets the directory to `root:lp 0710` when it starts and `loft-ctl setup` sets it back to `littledog:pack-member 775`; both work.
- **Plain text:** `lp file.txt` is converted with a font that has no text mapping, so its extracted text is scrambled. Apps send PDF and are unaffected.

| Paperless answers | The job |
|---|---|
| 2xx | Done; the task ID is logged |
| unreachable, 408, 429, 5xx | Held and retried every 60 s for 24 h |
| 401, 403 | Kept; the queue is paused |
| other 4xx | Dropped; the error is logged |

Set up:

1. In Paperless, create a user `printer`, not a superuser, with the Documents → Add permission, and create its token (admin → Auth Tokens). Create the tag `printer-inbox` with "Inbox tag" off, since Paperless adds inbox tags to every new document. Add is enough for uploads on 3.3.4.
2. In Mercurius's `.env`, set `PRINTER_PAPERLESS_TOKEN` and `PRINTER_PAPERLESS_TAG_IDS` (the tag's ID, from `/api/tags/?name__iexact=printer-inbox`), and add `printer` to `COMPOSE_PROFILES`. Run `loft-ctl setup` to create the spool directory, then `loft-ctl start mercurius`, which builds the image.
3. `sudo docker exec mercurius-printer lp -d Paperless -t "Printer test" /usr/share/cups/data/testprint`; a document titled "Printer test" appears in Paperless, tagged `printer-inbox`.
4. Print from an iPhone and from an Android phone or laptop. Check that a queued job survives a recreate: stop `paperless`, print, `loft-ctl rebuild mercurius`, and the document arrives once Paperless is back.

The health check (`printer:local`) shows that cupsd answers, not that the queue is running. `sudo docker exec mercurius-printer lpstat -p -o` shows both.

## Bulk import

The consume folder is recursive, and each folder on a document's path becomes a tag (`consume/Tax/2019/w2.pdf` gets `Tax` and `2019`). Tags are flat: a folder name used in more than one branch becomes one shared tag. The filename becomes the title. After an import, move institution tags to correspondents with [paperless-tag-to-correspondent.sh](../../control-plane/scripts/paperless-tag-to-correspondent.sh) (`--dry-run` first; the correspondents must exist), then delete those tags and the ones that only carried the folder layout (years, `Documents`). Deleting a tag leaves its documents in place; wait until paperless-gpt has no documents queued, since it rewrites tag lists.

- Copy with `sudo rsync -rt --chown=1003:1003 <src>/ /mammoth/mercurius/paperless/consume/`. rsync writes each file under a temporary name and renames it into place, so Paperless never reads a half-copied file. Paperless deletes each file once it has been consumed, so it needs ownership.
- Only files with a supported extension are consumed; files without one are skipped, and Paperless does not unpack zips.
- Paperless rejects a duplicate (same checksum) as a failed task; failures are listed under Tasks.
- Documents from the consume folder have no owner, so both accounts can see them.
- With no [backup](#backups), the source tree is also the second copy. Delete it once the import is checked and the documents exist elsewhere (paper or OneDrive).

## Backups

None running. One job (Paperless's `document_exporter` output, a Postgres dump and the SilverBullet folder with its revisions, into a restic repository on Google Drive) is [built but shelved](../operations/backups.md), so the archive is one copy: keep paper originals.

## Upgrades

- **Paperless and Postgres** migrate one way. Run `document_exporter` and `pg_dump` first and read [upgrades](../operations/upgrades.md). The Postgres major (18) moves only with a dump and restore.
- **SilverBullet:** pin the `-slim` version tag. After an upgrade, reload the browser twice so the service worker picks up the new client.
- **Printer:** the Debian base is pinned in its [Dockerfile](../../services/mercurius/printer/Dockerfile), which `image-updates.sh` tracks. `pull_policy: build` makes every `up` (`loft-ctl start`, `setup`, `rebuild`) build it, from cache when nothing changed; it is never pulled.

## Troubleshooting

- **`bind source path does not exist`**: `/mammoth` or `/opt` is not mounted, or `loft-ctl setup` has not created the directories.
- **502 from Caddy**: the group is stopped, or Mushr was not recreated after `mercurius-proxy` was created (`sudo docker inspect mushr` should list both networks).
- **`mercurius-db` logs `cannot create directory '/var/lib/postgresql'`**: `/opt/mercurius/db` is not traversable; it must be `755` (Postgres 18 only chowns its `18/docker` subdirectory).
- **Database authentication fails at start**: `DB_PASSWORD` changed after the cluster was initialised. Fix it with `ALTER ROLE` inside `mercurius-db`.
- **Paperless two-factor activation returns `{"success":false}`**: the code didn't match the secret. Paperless makes a new secret each time the dialog opens; delete the authenticator entry, open the dialog once, scan, and enter the code at once.
- **Wiki space not found or redirects to the dashboard**: the space is bound to a different hostname than the one in the browser.
- **Every wiki request redirects to another hostname**, so the dashboard is unreachable: `primaryUrl` in `/mammoth/mercurius/silverbullet/server.json` names it. `sudo docker stop silverbullet`, fix the line with `sudo nano` (which keeps littledog as owner; `sed -i` would not), then start it.
- **Printer queue paused** (`lpstat -p` shows it disabled after HTTP 401 or 403): fix `PRINTER_PAPERLESS_TOKEN`, then `loft-ctl start mercurius` to recreate the container, which re-enables the queue and resumes the job.
- **`mercurius-printer` exits with `No interface holds 192.168.86.28`**: space-needle's address changed; update `PRINTER_LAN_ADDRESS` and `PRINTER_LAN_SUBNET` in Compose.
- **SilverBullet logs `boot mode: single-space`**: a legacy `SB_*` variable is set, or `/mammoth/mercurius/silverbullet` held files before the first boot. Multi-space setup only runs on an empty data folder with no legacy variables.
