--[[----------------------------------------------------------------------------
PublishServiceProvider.lua — Lightroom integration. User guide: README.md.

Renditions use {destination}/{uuid[1:2]}/{uuid}.{ext} (Original.lua), with
the Lightroom UUID and rendered extension. Republishing replaces the file;
changing format leaves the old version. The relative path is the remote ID.
All collections share a destination; a photo in two may be written twice.
The publish service lets Lightroom track edits for republishing.

Unreferenced files include old formats and photos removed from all
collections, plus their thumbnails. Unrelated files and files belonging
to unpublished photos are protected. Removals take effect at the next
publish. archiveDeleteUnreferenced defaults to false; when enabled, it
deletes unreferenced files and empty shard directories after writing the
manifest. Cancellation, manifest failure, or a shared destination blocks
deletion so that incomplete state or another service cannot erase photos.

Lightroom calls processRenderedPhotos per collection. Rebuilding the full
manifest from catalog state avoids merging partial updates. Session paths
override remote IDs that may not yet be committed. If a remote ID's file
is missing after a format change, use the photo's path from another
collection. Collection edits appear at the next publish. README.txt
documents the archive for readers without Lightroom (Manifest.lua).

Thumbnails use requestJpegThumbnail for photos written now or lacking a
thumbnail. This uses Lightroom's previews without rendering. Callbacks
may deliver a cached image, then a better one; requestThumbnail waits for
a second only if the first is too small and keeps the larger. Log every
callback because the SDK leaves their timing and count unspecified.
Galleries follow collections and source folders (Gallery.lua); obsolete
pages are deleted unless another service shares the destination.

To limit network round trips, listFiles scans once after writing photos;
later operations use and update that listing. writeIfChanged reads the
manifest, README, index, and gallery pages and writes only changed content.
These costs repeat per collection; the log times each step.

Lightroom renders locally to avoid stalling on slow destinations. Copy
each file to a visible {name}.archivephotos-temp sibling, delete the old
destination, then move the copy into place. Readers may briefly see a
missing file, never a partial one. A failure leaves temp files for the user
to find and delete; cleanup ignores them because they match no archive name.

Lightroom 15.3 and newer report photos whose AI edits (masks, Remove,
Denoise) need updating; such renders may not match the intended edit.
Warn after publishing rather than update edits, which an archive must not
change. Updating them in Develop marks the photos for republishing.

Archive paths (remote IDs, the manifest, galleries) always use forward
slashes on macOS and Windows; under converts them to native paths, and
listFiles converts native paths back.
------------------------------------------------------------------------------]]

---@type any
local LrApplication = import 'LrApplication'
---@type any
local LrView      = import 'LrView'
---@type any
local LrDialogs   = import 'LrDialogs'
---@type any
local LrFileUtils = import 'LrFileUtils'
---@type any
local LrPathUtils = import 'LrPathUtils'
---@type any
local LrErrors    = import 'LrErrors'
---@type any
local LrShell     = import 'LrShell'
---@type any
local LrTasks     = import 'LrTasks'
---@type any
local LrDate      = import 'LrDate'

local log = require 'Log'

local Gallery = require 'Gallery'
local Manifest = require 'Manifest'
local Original = require 'Original'

--==============================================================================
-- File helpers
--==============================================================================

---Return the validated absolute destination. Reject missing directories
---so an unmounted volume cannot cause writes to a new tree.
---@param settings table
---@return string
local function destination(settings)
	local dir = settings.archiveDestination
	if type(dir) ~= 'string' or dir == '' then
		LrErrors.throwUserError('Archive Photos: set a destination directory in the publish service settings.')
	end
	dir = LrPathUtils.standardizePath(dir)
	if LrPathUtils.isRelative(dir) or LrFileUtils.exists(dir) ~= 'directory' then
		LrErrors.throwUserError('Archive Photos: the destination must be an existing directory:\n'
			.. dir)
	end
	return dir
end

---Return the native path of rel, a path with forward slashes, under dir.
---@param dir string
---@param rel string
---@return string
local function under(dir, rel)
	for name in rel:gmatch('[^/]+') do
		dir = LrPathUtils.child(dir, name)
	end
	return dir
end

-- Marks partial files; see replace. Leftovers mean an interrupted write.
local TEMP_SUFFIX = '.archivephotos-temp'

---Replace dest with a temporary sibling created by write(tmp), avoiding
---partial files. Create the parent directory if needed.
---@param dest string
---@param write fun(tmp: string): boolean, string?
---@return boolean ok
---@return string? err
local function replace(dest, write)
	local parent = LrPathUtils.parent(dest)
	LrFileUtils.createAllDirectories(parent)
	local tmp = dest .. TEMP_SUFFIX
	if LrFileUtils.exists(tmp) then
		LrFileUtils.delete(tmp)
	end
	local ok, err = write(tmp)
	if not ok then
		LrFileUtils.delete(tmp)
		return false, err
	end
	if LrFileUtils.exists(dest) and not LrFileUtils.delete(dest) then
		LrFileUtils.delete(tmp)
		return false, 'cannot replace ' .. dest
	end
	if not LrFileUtils.move(tmp, dest) then
		return false, 'cannot move ' .. tmp .. ' to ' .. dest
	end
	return true
end

---Copy src to dest; see replace.
---@param src string
---@param dest string
---@return boolean ok
---@return string? err
local function install(src, dest)
	return replace(dest, function(tmp)
		if not LrFileUtils.copy(src, tmp) then
			return false, 'cannot write ' .. tmp
		end
		return true
	end)
end

--==============================================================================
-- The manifest
--==============================================================================

---@class Gathered
---@field byPath table<string, any> LrPhoto by published path
---@field pathOf table<integer, string> a published path by photo localIdentifier
---@field missing { photo: any, paths: string[]? }[] photos without a file; see gatherCollections

---Build the collection tree under a service or set. Index existing files
---in found.byPath and found.pathOf. Queue missing photos in found.missing;
---include their collection's path list when a remote ID exists so gather
---can resolve it from another collection.
---@param container any
---@param files table<string, boolean> see listFiles
---@param sessionPaths table<integer, string> path by photo localIdentifier
---@param found Gathered filled in
---@return ManifestCollection[]
local function gatherCollections(container, files, sessionPaths, found)
	local nodes = {}
	for _, collection in ipairs(container:getChildCollections()) do
		local paths = {}
		for _, published in ipairs(collection:getPublishedPhotos()) do
			local photo = published:getPhoto()
			local path = sessionPaths[photo.localIdentifier] or published:getRemoteId()
			if path and files[path] then
				paths[#paths + 1] = path
				found.byPath[path] = photo
				found.pathOf[photo.localIdentifier] = path
			else
				found.missing[#found.missing + 1] = { photo = photo, paths = path and paths or nil }
			end
		end
		nodes[#nodes + 1] = { name = collection:getName(), photos = paths, id = collection.localIdentifier }
	end
	for _, set in ipairs(container:getChildCollectionSets()) do
		nodes[#nodes + 1] = {
			name = set:getName(),
			collections = gatherCollections(set, files, sessionPaths, found),
		}
	end
	return nodes
end

---Scan dest once per publish. Return relative paths with forward slashes;
---callers keep the set current after writes and deletions.
---@param dest string
---@return table<string, boolean> files
---@return integer count
local function listFiles(dest)
	local files, count = {}, 0
	for file in LrFileUtils.recursiveFiles(dest) do
		local rel = LrPathUtils.makeRelative(file, dest)
		if type(rel) == 'string' then
			rel = rel:gsub('\\', '/')
			files[rel] = true
			count = count + 1
		end
	end
	return files, count
end

---Write data to dest; see replace.
---@param dest string
---@param data string
---@return boolean ok
---@return string? err
local function writeFile(dest, data)
	return replace(dest, function(tmp)
		local file, oerr = io.open(tmp, 'wb')
		if not file then return false, 'cannot write ' .. tmp .. ': ' .. tostring(oerr) end
		local okWrite, werr = file:write(data)
		local okClose, cerr = file:close()
		if not okWrite or not okClose then
			return false, 'cannot write ' .. tmp .. ': ' .. tostring(werr or cerr)
		end
		return true
	end)
end

---Write data to dest/rel if missing or changed. Third result: whether written.
---@param dest string
---@param rel string
---@param data string
---@param files table<string, boolean> see listFiles; updated
---@return boolean ok
---@return string? err
---@return boolean written
local function writeIfChanged(dest, rel, data, files)
	local path = under(dest, rel)
	if files[rel] then
		local file = io.open(path, 'rb')
		if file then
			local old = file:read('*a')
			file:close()
			if old == data then return true, nil, false end
		end
	end
	local ok, err = writeFile(path, data)
	if ok then files[rel] = true end
	return ok, err, ok
end

---@class PublishState
---@field files table<string, boolean> see listFiles
---@field collections ManifestCollection[]
---@field byPath table<string, any> LrPhoto by published path
---@field photos ManifestPhoto[]
---@field unreferenced string[] see Original.unreferenced

---Gather catalog data for the manifest and galleries.
---@param catalog any LrCatalog
---@param service any LrPublishService
---@param files table<string, boolean> see listFiles
---@param sessionPaths table<integer, string> path by photo localIdentifier
---@return PublishState
local function gather(catalog, service, files, sessionPaths)
	local found = { byPath = {}, pathOf = {}, missing = {} }
	local collections = gatherCollections(service, files, sessionPaths, found)
	local byPath = found.byPath

	-- Resolve missing files from other collections. Otherwise mark the photo
	-- unpublished to protect any existing files with its UUID.
	local unpublished = {}
	for _, m in ipairs(found.missing) do
		local path = m.paths and found.pathOf[m.photo.localIdentifier]
		if path then
			m.paths[#m.paths + 1] = path
		else
			local stem = Original.normalizeUuid(m.photo:getRawMetadata('uuid'))
			if stem then unpublished[stem] = true end
		end
	end

	local list = {}
	for _, photo in pairs(byPath) do list[#list + 1] = photo end
	local raw, formatted = {}, {}
	local roots = {}
	for _, folder in ipairs(catalog:getFolders()) do
		roots[#roots + 1] = folder:getPath()
	end
	if #list > 0 then
		raw = catalog:batchGetRawMetadata(list, { 'path', 'dateTimeOriginalISO8601' })
		formatted = catalog:batchGetFormattedMetadata(list, { 'caption' })
	end

	local photos = {}
	for path, photo in pairs(byPath) do
		local r, f = raw[photo] or {}, formatted[photo] or {}
		photos[#photos + 1] = {
			path = path,
			sourcePath = type(r.path) == 'string' and Manifest.sourcePath(r.path, roots) or nil,
			captureTime = r.dateTimeOriginalISO8601,
			caption = f.caption,
		}
	end

	return {
		files = files,
		collections = collections,
		byPath = byPath,
		photos = photos,
		unreferenced = Original.unreferenced(files, byPath, unpublished),
	}
end

---Update dest's manifest and README.
---@param dest string
---@param state PublishState
---@return boolean ok
---@return string? err
local function writeManifest(dest, state)
	local text = Manifest.encode(state.photos, state.collections, state.unreferenced)
	local ok, err, wrote = writeIfChanged(dest, Manifest.FILE_NAME, text, state.files)
	log:trace(Manifest.FILE_NAME .. (wrote and ' written' or ok and ' unchanged' or ' failed'))
	if ok then
		ok, err = writeIfChanged(dest, Manifest.README_NAME, Manifest.README, state.files)
	end
	return ok, err
end

--==============================================================================
-- Thumbnails and galleries
--==============================================================================

local THUMB_SIZE = 512      -- requested long side, in pixels
local THUMB_FIRST_WAIT = 10 -- seconds to wait for the first callback
local THUMB_BETTER_WAIT = 1 -- seconds to await a larger preview

---Await a thumbnail. Return the largest JPEG received (or nil) and callback
---details for the log.
---@param photo any LrPhoto
---@return string? data
---@return string description
local function requestThumbnail(photo)
	local got = {}
	local start = LrDate.currentTime()
	-- Keep the handle alive; garbage collection cancels the request.
	local request = photo:requestJpegThumbnail(THUMB_SIZE, THUMB_SIZE, function(data, err)
		got[#got + 1] = { data = data, err = err, at = LrDate.currentTime() - start }
	end)
	-- A stored preview may arrive immediately (720x480 for a 512 request in
	-- tests). Stop if it meets the requested size.
	while #got < 2 do
		local waited = LrDate.currentTime() - start
		if #got == 0 and waited >= THUMB_FIRST_WAIT then break end
		if #got == 1 then
			local w, h = Gallery.jpegSize(got[1].data)
			if w and math.max(w, h) >= THUMB_SIZE then break end
			if waited - got[1].at >= THUMB_BETTER_WAIT then break end
		end
		LrTasks.sleep(0.05)
	end

	local best, bestArea, notes = nil, -1, {}
	for _, r in ipairs(got) do
		local w, h = Gallery.jpegSize(r.data)
		if w then
			notes[#notes + 1] = string.format('%dx%d %dB at %.2fs', w, h, #r.data, r.at)
			if w * h > bestArea then best, bestArea = r.data, w * h end
		else
			notes[#notes + 1] = string.format('no image (%s) at %.2fs', tostring(r.err), r.at)
		end
	end
	if #got == 0 then notes[1] = 'no callback in ' .. THUMB_FIRST_WAIT .. 's' end
	return best, string.format('%d callback(s): %s', #got, table.concat(notes, '; '))
end

---Refresh this session's thumbnails and create missing ones. Stop on cancel.
---@param dest string
---@param state PublishState
---@param sessionPaths table<integer, string>
---@param progressScope any
---@return string[] failed descriptions
local function writeThumbnails(dest, state, sessionPaths, progressScope)
	local fresh = {}
	for _, path in pairs(sessionPaths) do fresh[path] = true end
	local todo = {}
	for path in pairs(state.byPath) do
		if fresh[path] or not state.files[Original.thumbPath(path)] then
			todo[#todo + 1] = path
		end
	end
	table.sort(todo)

	local failed, started = {}, LrDate.currentTime()
	for i, path in ipairs(todo) do
		if progressScope:isCanceled() then break end
		progressScope:setCaption(string.format('Thumbnail %d of %d', i, #todo))
		local data, description = requestThumbnail(state.byPath[path])
		log:trace('thumbnail ' .. path .. ': ' .. description)
		local thumb = Original.thumbPath(path)
		local ok, err = data ~= nil, description
		if ok then
			ok, err = writeFile(under(dest, thumb), data)
		end
		if ok then
			state.files[thumb] = true
		else
			failed[#failed + 1] = path .. ': ' .. tostring(err)
		end
	end
	log:trace(string.format('%d thumbnails needed, %d failed, %.1fs',
		#todo, #failed, LrDate.currentTime() - started))
	return failed
end

---Delete gallery .html files absent from written.
---@param dest string
---@param files table<string, boolean> see listFiles; updated
---@param written table<string, boolean> paths relative to dest
local function deleteStaleGalleries(dest, files, written)
	local stale = {}
	for rel in pairs(files) do
		if rel:sub(1, #Gallery.DIR + 1) == Gallery.DIR .. '/' and rel:match('%.html$')
			and not written[rel] then
			stale[#stale + 1] = rel
		end
	end
	for _, rel in ipairs(stale) do
		log:trace('deleting stale gallery ' .. rel)
		if LrFileUtils.delete(under(dest, rel)) then files[rel] = nil end
	end
end

---Update the index and galleries. Remove obsolete pages if deleteStale.
---@param dest string
---@param state PublishState
---@param deleteStale boolean
---@return boolean ok
---@return string? err
local function writeGalleries(dest, state, deleteStale)
	local info = {}
	for _, p in ipairs(state.photos) do
		local thumb = Original.thumbPath(p.path)
		info[p.path] = {
			caption = p.caption,
			captureTime = p.captureTime,
			thumb = state.files[thumb] and thumb or nil,
		}
	end
	local folders = Gallery.folders(state.photos)
	local pages, pageOf = Gallery.plan(state.collections)
	Gallery.plan(folders, pages, pageOf)
	local current, changed = {}, 0
	for _, page in ipairs(pages) do
		local ok, err, wrote = writeIfChanged(dest, page.path, Gallery.renderGallery(page, info), state.files)
		if not ok then return false, err end
		if wrote then changed = changed + 1 end
		current[page.path] = true
	end
	local ok, err = writeIfChanged(dest, Gallery.INDEX,
		Gallery.renderIndex(state.collections, folders, pageOf), state.files)
	if not ok then return false, err end
	log:trace(string.format('%d gallery pages, %d written', #pages, changed))
	if deleteStale then deleteStaleGalleries(dest, state.files, current) end
	return true
end

---Return another service sharing dest, or nil. Compare case-insensitively;
---on case-sensitive volumes, a false match only blocks deletion.
---@param catalog any LrCatalog
---@param service any LrPublishService
---@param dest string standardized
---@return string?
local function sharingService(catalog, service, dest)
	for _, other in ipairs(catalog:getPublishServices(_PLUGIN.id)) do
		if other.localIdentifier ~= service.localIdentifier then
			local dir = other:getPublishSettings().archiveDestination
			if type(dir) == 'string' and dir ~= ''
				and LrPathUtils.standardizePath(dir):lower() == dest:lower() then
				return other:getName()
			end
		end
	end
	return nil
end

local MAX_DIALOG_LINES = 10

---Show at most MAX_DIALOG_LINES; full details are in the log.
---@param lines string[]
---@return string
local function summarize(lines)
	if #lines <= MAX_DIALOG_LINES then return table.concat(lines, '\n') end
	return table.concat(lines, '\n', 1, MAX_DIALOG_LINES)
		.. string.format('\n…and %d more; see the log.', #lines - MAX_DIALOG_LINES)
end

---Delete paths relative to dest, then empty shard directories.
---@param dest string
---@param paths string[]
---@return integer deleted
---@return string[] failed
local function deleteFiles(dest, paths)
	local deleted, failed, parents = 0, {}, {}
	for _, rel in ipairs(paths) do
		local file = under(dest, rel)
		if LrFileUtils.delete(file) then
			deleted = deleted + 1
			parents[LrPathUtils.parent(file)] = true
		else
			failed[#failed + 1] = file
		end
	end
	for parent in pairs(parents) do
		if LrFileUtils.isEmptyDirectory(parent) then
			LrFileUtils.delete(parent)
		end
	end
	return deleted, failed
end

---Update the manifest, README, thumbnails, and galleries, then delete
---unreferenced files if enabled. Log and display failures without throwing.
---CopyCollections.lua also calls this with no session paths after adoption.
---@param catalog any LrCatalog
---@param service any LrPublishService
---@param dest string the validated destination
---@param settings table the service's publish settings
---@param sessionPaths table<integer, string> path by photo localIdentifier, for photos written now
---@param progressScope any
local function updateArchive(catalog, service, dest, settings, sessionPaths, progressScope)
	local clock = LrDate.currentTime()
	local function lap(what)
		local now = LrDate.currentTime()
		log:trace(string.format('%s: %.1fs', what, now - clock))
		clock = now
	end
	progressScope:setCaption('Reading the archive directory')
	local files, nFiles = listFiles(dest)
	lap(string.format('listed %d files', nFiles))
	local state = gather(catalog, service, files, sessionPaths)
	lap('read the catalog')
	local unreferenced = state.unreferenced
	local other = sharingService(catalog, service, dest)
	progressScope:setCaption('Updating the manifest')
	local ok, err = writeManifest(dest, state)
	lap('manifest')

	local thumbFailed = writeThumbnails(dest, state, sessionPaths, progressScope)
	if #thumbFailed > 0 then
		log:warn('thumbnails failed: ' .. table.concat(thumbFailed, ', '))
		LrDialogs.message('Archive Photos: some thumbnails failed',
			'Republish to retry.\n\n' .. summarize(thumbFailed), 'warning')
	end
	progressScope:setCaption('Updating the galleries')
	local gok, gerr = writeGalleries(dest, state, other == nil)
	lap('thumbnails and galleries')
	if not gok then
		log:warn('galleries failed: ' .. tostring(gerr))
		LrDialogs.message('Archive Photos: gallery update failed', tostring(gerr), 'warning')
	end

	if not ok then
		log:warn('manifest failed: ' .. tostring(err))
		LrDialogs.message('Archive Photos: photos published; ' .. Manifest.FILE_NAME
			.. ' update failed. No files deleted.', tostring(err), 'warning')
		return
	end

	if not settings.archiveDeleteUnreferenced then
		log:trace(string.format('%d unreferenced files listed in %s, not deleted',
			#unreferenced, Manifest.FILE_NAME))
		return
	end
	-- Skipped photos may have older files; protect them until a complete publish.
	if progressScope:isCanceled() then
		log:trace('publish canceled; no files deleted')
		return
	end
	if other then
		LrDialogs.message('Archive Photos: no files deleted',
			'Service "' .. tostring(other) .. '" also publishes to\n' .. dest
			.. '\n\nGive each service its own directory.', 'warning')
		return
	end
	local deleted, failed = deleteFiles(dest, unreferenced)
	lap(string.format('deleted %d unlisted files from %s', deleted, dest))
	if #failed > 0 then
		log:warn('cannot delete: ' .. table.concat(failed, ', '))
		LrDialogs.message('Archive Photos: some unreferenced files could not be deleted',
			summarize(failed), 'warning')
	end
end

--==============================================================================
-- The publish service
--==============================================================================

local provider = {}

provider.supportsIncrementalPublish = 'only'
provider.canExportToTemporaryLocation = true
provider.hideSections = { 'exportLocation', 'fileNaming' }
provider.canExportVideo = false
provider.supportsCustomSortOrder = false

provider.exportPresetFields = {
	{ key = 'archiveDestination', default = '' },
	{ key = 'archiveDeleteUnreferenced', default = false },
}

provider.titleForGoToPublishedCollection = MAC_ENV and 'Show in Finder' or 'Show in Explorer'
provider.titleForGoToPublishedPhoto = provider.titleForGoToPublishedCollection

function provider.sectionsForTopOfDialog(f, propertyTable)
	return {
		{
			title = 'Destination',
			synopsis = LrView.bind 'archiveDestination',

			f:row {
				f:static_text {
					title = 'Directory:',
					alignment = 'right',
				},
				f:edit_field {
					value = LrView.bind 'archiveDestination',
					immediate = true,
					width_in_chars = 40,
					tooltip = 'Absolute path to an existing archive directory.',
				},
				f:push_button {
					title = 'Choose…',
					action = function()
						local paths = LrDialogs.runOpenPanel {
							title = 'Choose archive directory',
							canChooseFiles = false,
							canChooseDirectories = true,
							canCreateDirectories = true,
							allowsMultipleSelection = false,
						}
						if paths and paths[1] then
							propertyTable.archiveDestination = paths[1]
						end
					end,
				},
			},

			f:checkbox {
				title = 'Delete unreferenced files',
				value = LrView.bind 'archiveDeleteUnreferenced',
				tooltip = 'After publishing, delete photos removed from all collections, their thumbnails, '
					.. 'and old format versions. When off, keep these files under "unreferenced" in manifest.json.',
			},

			f:static_text {
				title = 'Publish edited photos and JPEG thumbnails to this directory.\n'
				     .. 'Republishing replaces photos and updates the archive index and galleries.\n'
				     .. 'Unrelated files are left alone.',
				height_in_lines = 3,
				text_color = import('LrColor')(0.4, 0.4, 0.4),
			},
		},
	}
end

function provider.getCollectionBehaviorInfo(publishSettings)
	return {
		defaultCollectionName = 'Photos',
		defaultCollectionCanBeDeleted = true,
		canAddCollection = true,
	}
end

local AI_STATUS = (function()
	local v = LrApplication.versionTable()
	return v.major > 15 or (v.major == 15 and v.minor >= 3)
end)()

---Report whether photo's AI edits need updating; false before Lightroom 15.3.
---@param photo any LrPhoto
---@return boolean
local function aiEditsStale(photo)
	if not AI_STATUS then return false end
	local ok, stale = pcall(photo.needsUpdateAISettings, photo)
	if not ok then
		log:warn('needsUpdateAISettings failed: ' .. tostring(stale))
		return false
	end
	return stale == true
end

-- Helpers for CopyCollections.lua; ignored by the Lightroom SDK.
provider.updateArchive = updateArchive
provider.archiveDestination = destination
provider.under = under

function provider.processRenderedPhotos(functionContext, exportContext)
	local dest = destination(exportContext.propertyTable)

	local nPhotos = exportContext.exportSession:countRenditions()
	local progressScope = exportContext:configureProgress {
		title = nPhotos > 1
			and ('Publishing ' .. nPhotos .. ' photos')
			or 'Publishing 1 photo',
	}

	local written = 0
	local sessionPaths = {}
	local staleAI = {}
	for _, rendition in exportContext:renditions { stopIfCanceled = true } do
		local success, pathOrMessage = rendition:waitForRender()
		if success then
			local rel, err = Original.path(rendition.photo:getRawMetadata('uuid'), pathOrMessage)
			local ok = rel ~= nil
			if ok then
				ok, err = install(pathOrMessage, under(dest, rel))
			end
			LrFileUtils.delete(pathOrMessage)
			if ok then
				rendition:recordPublishedPhotoId(rel)
				sessionPaths[rendition.photo.localIdentifier] = rel
				written = written + 1
				if aiEditsStale(rendition.photo) then
					staleAI[#staleAI + 1] = rendition.photo:getFormattedMetadata('fileName') .. ' (' .. rel .. ')'
				end
			else
				log:warn('publish failed: ' .. tostring(err))
				rendition:uploadFailed(err)
			end
		else
			rendition:uploadFailed(pathOrMessage)
		end
	end
	log:trace(string.format('published %d of %d photos to %s', written, nPhotos, dest))

	-- Photos are already recorded. Report later failures without throwing.
	updateArchive(exportContext.exportSession.catalog, exportContext.publishService, dest,
		exportContext.propertyTable, sessionPaths, progressScope)

	if #staleAI > 0 then
		log:warn('published with AI edits needing update: ' .. table.concat(staleAI, ', '))
		LrDialogs.message('Archive Photos: AI edits need updating',
			'These photos were published with out-of-date AI edits, such as masks, and may not '
			.. 'look as intended. Update them in Develop, then publish again.\n\n'
			.. summarize(staleAI), 'warning')
	end
end

-- Removal affects the catalog now and file references at the next publish.
function provider.deletePhotosFromPublishedCollection(publishSettings, arrayOfPhotoIds, deletedCallback)
	for _, id in ipairs(arrayOfPhotoIds) do
		deletedCallback(id)
	end
end

function provider.goToPublishedCollection(publishSettings, info)
	LrShell.revealInShell(destination(publishSettings))
end

function provider.goToPublishedPhoto(publishSettings, info)
	LrShell.revealInShell(under(destination(publishSettings), info.publishedPhoto:getRemoteId()))
end

return provider
