# media-hardlink.sh

[media-hardlink.sh](../../control-plane/scripts/media-hardlink.sh) replaces library copies of downloaded video and audiobooks with hardlinks to the download, so a seeding torrent and its library file use the space once. It pairs files by size, per app: `complete/radarr` with `library/movies`, `complete/sonarr` with `library/tv`, `complete/audiobooks` with `library/audiobooks`. Music isn't linked: music downloads are deleted after import. Run it on space-needle through `loft-ctl -s`, which elevates with sudo, in tmux.

```bash
loft-ctl -s media-hardlink                          # plan only
loft-ctl -s media-hardlink --apply --limit 1        # trial on the largest pair
ionice -c2 -n7 nice loft-ctl -s media-hardlink --apply
```

- A pair is a download and a library file of the same size, unique on both sides and over `MIN_MB` (50). Sizes shared by several files are reported as ambiguous and skipped.
- `--apply` runs `cmp` on each pair and links only identical files, by renaming a new link onto the library path. Pairs that differ are kept and reported. It reads every byte of both files, so a full run takes hours; each file is named before its `cmp` starts. Idle-class `ionice -c3` starves behind seeding, so use best-effort `-c2 -n7`.
- Reruns skip pairs that are already linked. A library file with another link elsewhere is linked, but frees nothing.
- Radarr and Sonarr hardlink on import since the [shared mount](../services/stellarr.md#configuration-and-storage). This is for older copies and for files imported outside them.
