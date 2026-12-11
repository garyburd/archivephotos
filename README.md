# archivephotos

**Archive Photos** is a Lightroom Classic publish service. It saves
edited photos as standard image files with embedded metadata, records
collections in JSON, and builds browser galleries. You can read the archive
without Lightroom.

## Setup

Requires Lightroom Classic 10 or newer on macOS or Windows; JPEG XL
requires version 13. Archives and catalogs can move between the two.

1. Download or clone this repository.
2. In Lightroom, choose **File → Plug-in Manager → Add** and select
   `archivephotos.lrplugin`.
3. In **Publish Services**, click **Set Up…** beside Archive Photos.
4. Set **Directory** to an existing folder on your archive drive or network
   share. Give each service its own directory.
5. Choose a format below.

## Choosing a format

Use full size, **Metadata: All Metadata**, and **Sharpen For** off. This
preserves metadata and avoids sharpening for a specific screen or print.

| Format | Benefits | Trade-offs |
|---|---|---|
| **TIFF**, 16-bit, ZIP | Lossless, wide-gamut color, established support | Large: roughly 70–100 MB for a 24-megapixel photo |
| **JPEG XL**, lossless | Roughly half TIFF's size; HDR and wide-gamut color | Newer format with less software support |
| **JPEG XL**, lossy, 16-bit, quality 90–95 | Smaller files with high visual quality, HDR, and wide-gamut color | Lossy; same support limits as lossless JPEG XL |
| **JPEG**, quality 95–100 | Small and widely readable | Lossy, 8-bit, no HDR |

Choose **TIFF** if storage allows, **lossless JPEG XL** for smaller files,
or **lossy JPEG XL** for further savings. Lossless JPEG XL can be converted
to TIFF without loss. Recompressing lossy formats loses quality. Avoid
Lightroom's lossy AVIF for archiving; its decoder is more complex than
JPEG's or TIFF's.

Back up the whole archive, including `manifest.json` and `README.txt`.

## Everyday use

1. Add photos to an Archive Photos collection. Each service starts with
   *Photos*, which you can rename or delete. Add collections and nested
   collection sets as needed; all share the service's directory.
2. Click **Publish**.
3. After edits, Lightroom lists photos under *Modified Photos to
   Re-Publish*. Click **Publish** again.

In Lightroom 15.3 and newer, a publish warns about photos whose AI edits,
such as masks, need updating. Update them in Develop and publish again.

## Archive layout

Photos use stable UUID names, such as
`3c/3cf3e45a531d4e4e961e1ddb2f039cd2.tif`. Publishing again replaces the
file; changing formats leaves the old file unreferenced.

| Path | Contents |
|---|---|
| `{uuid-prefix}/{photo-uuid}.{ext}` | Edited photo with embedded metadata |
| `{uuid-prefix}/{photo-uuid}.thumb.jpg` | JPEG preview |
| `manifest.json` | Photo index, source paths, and collection tree |
| `README.txt` | Archive instructions for readers without Lightroom |
| `index.html`, `galleries/` | Browser galleries |

Archive Photos manages these files and the `galleries/` directory. It leaves
unrelated files alone and keeps unreferenced photos unless deletion is
[enabled](#deleting-unreferenced-files).

Files are written as `{name}.archivephotos-temp`, then renamed. A temp file
left after a crash or disconnected drive is incomplete; delete it when no
publish is running. Publishing the photo again also replaces it.

## The manifest

Each publish rebuilds `manifest.json` from the catalog and writes it only
if changed. It lists published photos and collections, plus source paths,
capture times, and captions. Full metadata stays in the image files.
Collection changes that publish no photos appear at the next publish.

```json
{
  "version": 1,
  "photos": [
    {
      "path": "3c/3cf3e45a531d4e4e961e1ddb2f039cd2.tif",
      "sourcePath": "Photos/2024/2024-06-14 Tamalpais/DSC04211.ARW",
      "captureTime": "2024-06-14T18:03:22-07:00",
      "caption": "Fog over the ridge."
    }
  ],
  "collections": [
    {
      "name": "Trips",
      "collections": [
        {"name": "2024 Tamalpais", "photos": ["3c/3cf3e45a531d4e4e961e1ddb2f039cd2.tif"]}
      ]
    }
  ]
}
```

- `path` identifies a photo relative to the manifest's directory.
  Collections refer to photos by this path.
- `sourcePath` records the original file's location, starting at its
  Lightroom top-level folder, without disk or user names.
- `captureTime` uses ISO 8601, with a UTC offset when known.
- Optional photo fields and collection lists are omitted when empty.
  A photo may belong to several collections or none.
- `unreferenced`, when present, lists files no longer in the archive index
  but still on disk. Readers must not treat them as indexed photos.
- Order has no meaning. Readers ignore unknown fields.

The format is independent of Lightroom. See
[Manifest.lua](archivephotos.lrplugin/Manifest.lua) for the specification.

## Thumbnails and galleries

Each publish refreshes thumbnails for the photos it writes and creates
missing thumbnails. They come from Lightroom's previews; build standard
previews if they look stale. A removed photo's thumbnail becomes
unreferenced with it.

Open `index.html` to browse collections and source folders. Gallery pages
show captioned thumbnails linked to full photos, ordered by capture time.
Links are relative, so the archive works from disk and can be moved.
Browsers display JPEG; JPEG XL support varies, and TIFF usually downloads.

Galleries update on every publish. Collection pages use Lightroom IDs
(`galleries/1234.html`), so renaming or moving a collection preserves its
page. Folder pages use a path hash (`galleries/folder-1a2b3c4d.html`) and
show only photos directly in that folder. Renaming or moving a folder
creates a new page. Obsolete pages are removed at the next publish.

## Adopting another service's collections

Use **Library → Plug-in Extras → Copy Collections into Archive Photos…**
to copy another publish service's collection tree, such as Vault Photos'.
To adopt existing JPEG files, place them in the destination using
`{uuid-prefix}/{photo-uuid}.jpg` names.

The command marks photos with existing files as published and queues the
rest for export. It reuses collections by name, skips smart collections,
and updates the manifest, README, missing thumbnails, and galleries.
The source service is unchanged.

## Deleting unreferenced files

**Delete unreferenced files** is off by default. When enabled, it deletes
removed photos, their thumbnails, and old format versions after writing
the manifest. Collection removals take effect at the next publish.

Files belonging to photos awaiting their first publish are protected.
Deletion is skipped if publishing is canceled, the manifest cannot be
written, or another Archive Photos service shares the directory.

Before enabling deletion for an existing archive, add all its photos to
the service and publish. Check that `unreferenced` lists only files you
intend to delete.

## For developers

See [DEVELOPING.md](DEVELOPING.md).
