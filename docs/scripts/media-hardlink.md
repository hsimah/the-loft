# media-hardlink.sh

[media-hardlink.sh](../../control-plane/media-hardlink.sh) replaces library copies of downloaded video and audiobooks with hardlinks to the download, so a seeding torrent and its library file use the space once. It pairs files by size, per app: `complete/radarr` with `library/movies`, `complete/sonarr` with `library/tv`, `complete/audiobooks` with `library/audiobooks`. Music isn't linked: music downloads are deleted after import. Run it on space-needle from `/srv/the-loft`, in tmux.

```bash
sudo control-plane/media-hardlink.sh                       # plan only
sudo control-plane/media-hardlink.sh --apply --limit 1     # trial on the largest pair
sudo ionice -c2 -n7 nice control-plane/media-hardlink.sh --apply
```

- A pair is a download and a library file of the same size, unique on both sides and over `MIN_MB` (50). Sizes shared by several files are reported as ambiguous and skipped.
- `--apply` runs `cmp` on each pair and links only identical files, by renaming a new link onto the library path. Pairs that differ are kept and reported. It reads every byte of both files, so a full run takes hours; each file is named before its `cmp` starts. Idle-class `ionice -c3` starves behind seeding, so use best-effort `-c2 -n7`.
- Reruns skip pairs that are already linked. A library file with another link elsewhere is linked, but frees nothing.
- New imports still copy until the shared-mount change in [open work](../../plans/maintenance.md) lands, so rerun this after imports until then.
