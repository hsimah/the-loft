# media-inventory.sh

[media-inventory.sh](../../control-plane/scripts/media-inventory.sh) takes a read-only snapshot of space-needle's downloaded media. Use it to find duplicate or incomplete albums, movies over 20 GB, and download/library copies that could be hardlinks. Run it on the host as `adminhabl` from `/srv/the-loft`, then copy the tarball back for analysis.

```bash
control-plane/scripts/media-inventory.sh
scp space-needle:media-inventory-<date>.tar.gz .
```

| Output | Content |
| --- | --- |
| `files.tsv` | inode, nlink, size, mtime and path for every file under `downloads`, `library` and `EXTRA_ROOTS` |
| `summary.txt` | files and GB per area, inodes shared by downloads and library, movies over `OVERSIZE_GB` |
| `lidarr-*.json` | artists, albums with track statistics, mapped and unmapped track files, metadata and media-management config |
| `transmission.json` | `torrent-get`: name, download dir, status, ratio and files |

- A matching inode means a download and a library file are already hardlinked. Matching sizes with `nlink` 1 means a copy, which might be relinkable once `cmp` confirms it.
- Only video torrents seed long-term, so only video copies need hardlinks. Music isn't seeded over BitTorrent, and slskd shares the library, so imported music downloads are deletion candidates. Lidarr retagging is fine.
- Stray music from before slskd that isn't in `library/music` is invisible to Lidarr. For those files, the paths in `files.tsv` are the only source. Set `EXTRA_ROOTS` for strays outside `/mammoth/media`.
- The Lidarr API key comes from `LIDARR_API_KEY`, else `/opt/lidarr/config.xml`, read with `sudo` if needed. Set `TRANSMISSION_AUTH=user:pass` if RPC auth is on. To skip either API, set `LIDARR_URL=` or `TRANSMISSION_URL=` to empty. The script header lists the other overrides.
- Exit 2 means some output is incomplete: an API failed or some paths were unreadable (`find-errors.txt`; rerun with `sudo -E`). `files.tsv` is always written.
