# Developing archivephotos

The core modules run outside Lightroom; the SDK integration requires
Lightroom. Design notes are in the code, starting with
[PublishServiceProvider.lua](archivephotos.lrplugin/PublishServiceProvider.lua).

## Project layout

| File | Purpose |
|---|---|
| `Info.lua` | Plugin and menu registration |
| `PublishServiceProvider.lua` | Settings, publishing, and file management |
| `CopyCollections.lua` | Adopt another service's collections and existing files |
| `Original.lua` | UUID paths and unreferenced files |
| `Manifest.lua` | JSON specification and deterministic encoder |
| `Gallery.lua` | HTML galleries and JPEG dimensions |
| `Log.lua` | Shared logger |

Plugin files are in `archivephotos.lrplugin/`. Tests for `Original`,
`Manifest`, and `Gallery` are in `tests/`, with shared assertions in
`harness.lua`.

## Tests and syntax checks

Install Lua 5.1 or newer (`brew install lua` on macOS, `winget install
DEVCOM.Lua` or `scoop install lua` on Windows), then run from the repository
root:

```sh
lua tests/original_test.lua
lua tests/manifest_test.lua
lua tests/gallery_test.lua
luac -p archivephotos.lrplugin/*.lua
```

Each test should print `N passed, 0 failed`. `luac -p` checks syntax,
including files that require Lightroom's `import` global.

## Load in Lightroom

1. **File → Plug-in Manager → Add → `archivephotos.lrplugin`.** Load errors
   appear in the plugin's entry.
2. Edit files in place, then choose **Reload Plug-in**.
3. Restart Lightroom after changing `Info.lua`.

## Log

```sh
tail -F ~/Library/Logs/Adobe/Lightroom/LrClassicLogs/archivephotos.log
```

On Windows, the log is
`%LOCALAPPDATA%\Adobe\Lightroom\Logs\LrClassicLogs\archivephotos.log`.

The log records each publish step's duration, manifest changes, and gallery
write counts. Use it to diagnose slow network destinations.

## Manual checks

Use a scratch destination with a few photos. Check these in Lightroom:

1. **Publish.** Files use `{uuid-prefix}/{uuid}.{ext}`. Verify formats with
   `file` and check for `*.archivephotos-temp` leftovers. **Show in Finder** (or
   **Show in Explorer** on Windows) reveals the photo file or collection
   directory.
2. **Edit.** Edited photos appear under *Modified Photos to Re-Publish*.
   Publishing replaces their files. Changing format and republishing all
   creates new files and lists old versions in `unreferenced`.
3. **Remove.** Remove a photo, then publish another. Its file becomes
   unreferenced only if no collection still uses it. Unrelated files in
   the destination or shard directories and files of unpublished photos
   stay unlisted.
4. **Delete.** With **Delete unreferenced files** off, files stay. With it
   on, unreferenced files and empty shard directories disappear. Canceled
   publishes delete nothing; a second service sharing the directory warns
   and blocks deletion.
5. **Fail or cancel.** A missing destination or unmounted volume produces
   an error without writing. Cancel midway through a large publish:
   completed photos are recorded, the rest stay queued, and no partial
   files remain.
6. **Manifest.** Check source paths from the top-level folder, capture times
   with UTC offsets, captions, and nested collection sets. Publishing one
   collection includes published photos from others but excludes pending
   first publishes. After a format change, paths use the new extension.
   Validate with `python3 -m json.tool manifest.json`.
7. **Unchanged output.** Publish after changing only develop settings. The
   log reports `manifest.json unchanged` and `0 written` gallery pages;
   their modification times stay unchanged.
8. **Metadata.** `README.txt` matches `Manifest.README`. Test TIFF and
   lossless JPEG XL in a second service: extensions are `.tif` and `.jxl`.
   With **All Metadata**, `exiftool` shows captions, keywords, and GPS.
9. **Thumbnails.** Each photo has a `{uuid}.thumb.jpg` sibling. The log
   records callback dimensions, bytes, and timing. Edits refresh thumbnails;
   existing archives gain missing ones. Removing a photo from all
   collections makes its thumbnail unreferenced.
10. **Collections.** Open `index.html`: check the collection tree and counts.
    Pages show thumbnails by capture time, links to photos, captions, and
    enclosing set names. Renaming a collection keeps `galleries/{id}.html`;
    deleting it removes the page on publish. Non-HTML files in `galleries/`
    survive.
11. **Folders.** The index shows source folders below collections, matching
    Lightroom's Folders panel. Counts include only photos directly in each
    folder. Links open `galleries/folder-{hash}.html`. Rename a folder and
    publish: the new name appears and the old page disappears.
12. **AI edits.** In Lightroom 15.3 or newer, publish a photo whose AI mask
    needs updating (Develop shows an update badge). A warning names it, and
    the log lists it. Updating the mask marks it for republishing; the next
    publish shows no warning.
13. **Copy Collections.** Copy a service with nested sets, a smart
    collection, and photos with and without files in the destination into a
    new Archive Photos service. Existing files appear published; the rest
    wait under *New Photos to Publish*. Copy again: nothing is added, and
    counts report photos already in target collections. A target set named
    like a source collection is reported and skipped.
14. **Windows.** Repeat checks 1, 3, 6, 10, and 11 on Windows, including a
    network share destination. Shard directories hold the files,
    `manifest.json` uses forward slashes, and source paths start at the
    top-level folder without a drive letter. After moving the archive and
    catalog between macOS and Windows and resetting the destination, a
    publish without edits writes nothing.
