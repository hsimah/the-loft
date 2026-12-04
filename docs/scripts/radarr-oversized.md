# radarr-oversized.sh

[radarr-oversized.sh](../../control-plane/radarr-oversized.sh) frees movies over 20 GB so Radarr can grab them again at a profile's smaller quality. For each one it removes the Transmission torrent with its data, then deletes the library file through Radarr. The movie record stays and nothing is searched. Run it on space-needle as `adminhabl` from `/srv/the-loft`.

```bash
control-plane/radarr-oversized.sh                     # plan only
control-plane/radarr-oversized.sh --apply --limit 1   # trial on the largest
control-plane/radarr-oversized.sh --apply
```

- Only the torrent holding the movie file (same size) is removed: found among the grabs in Radarr history, else among `radarr` torrents. Other grabs of the movie, usually a smaller release Radarr upgraded from, are kept and listed; import them manually in Radarr instead of grabbing again. Packs (more than one file over 1 GiB) are left alone and reported.
- Radarr deletes only the movie file; extras in the folder (samples, featurettes) stay.
- If a torrent can't be removed, the library file is kept and the run exits 1; rerunning retries it.
- It warns when a movie is unmonitored, or when Radarr's recycle bin is set: deleted files land there until the bin is emptied.
- Quality profiles don't limit size, and a Bluray-1080p can exceed 20 GB. Cap it with the maximum (MB per minute) under Settings → Quality.
- Env: `OVERSIZE_GB`, `RADARR_URL`, `RADARR_API_KEY` (else `/opt/radarr/config.xml` via `sudo`), `TRANSMISSION_URL`, `TRANSMISSION_AUTH`.
