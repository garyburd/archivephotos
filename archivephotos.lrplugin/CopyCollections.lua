--[[----------------------------------------------------------------------------
CopyCollections.lua — Library > Plug-in Extras > Copy Collections into
Archive Photos…

Adopt another service's collection tree and existing JPEGs. Reuse sibling
collections and sets by name; skip smart collections whose rules may not
transfer. Leave existing target photos and the source service unchanged.

Use Original.path with .jpg as the remote ID. Mark existing files as
published and queue missing ones. Then call updateArchive to refresh the
manifest, README, missing thumbnails, and galleries without exporting.

Plan before writing: Lightroom cannot read a collection created in the
same write gate, and checking files on a slow destination should not hold
the catalog. Skip names the target already uses for the other kind
(collection or set) or for a smart collection.
------------------------------------------------------------------------------]]

---@type any
local LrApplication     = import 'LrApplication'
---@type any
local LrBinding         = import 'LrBinding'
---@type any
local LrDialogs         = import 'LrDialogs'
---@type any
local LrFileUtils       = import 'LrFileUtils'
---@type any
local LrFunctionContext = import 'LrFunctionContext'
---@type any
local LrProgressScope   = import 'LrProgressScope'
---@type any
local LrView            = import 'LrView'

local log = require 'Log'
local Original = require 'Original'
local provider = require 'PublishServiceProvider'

-- Default source service.
local VAULT_PHOTOS = 'com.garyburd.vaultphotos'

---@class CopyCounts
---@field collections integer
---@field published integer photos recorded as published
---@field toPublish integer photos marked to publish
---@field kept integer photos already in the target collection
---@field smart string[] names of skipped smart collections
---@field conflicts string[] names skipped because the target uses them otherwise

---@class CopyNode
---@field name string
---@field set boolean? true for a collection set
---@field adds { photo: any, rel: string, published: boolean }[]? a collection's new photos
---@field children CopyNode[]? a set's contents

---Index objects by lowercase name; Lightroom matches names case-insensitively.
---@param list any[] collections or sets
---@return table<string, any>
local function byLowerName(list)
	local map = {}
	for _, x in ipairs(list) do map[x:getName():lower()] = x end
	return map
end

---Plan a copy of the collections and sets under from (a publish service or
---set) into existing, the matching target container, or nil if it will be
---new. Read the catalog and check files without writing.
---@param from any
---@param existing any?
---@param dest string
---@param counts CopyCounts updated
---@return CopyNode[]
local function plan(from, existing, dest, counts)
	local cols = existing and byLowerName(existing:getChildCollections()) or {}
	local sets = existing and byLowerName(existing:getChildCollectionSets()) or {}
	local nodes = {}
	for _, c in ipairs(from:getChildCollections()) do
		local name = c:getName()
		local prior = cols[name:lower()]
		if c:isSmartCollection() then
			counts.smart[#counts.smart + 1] = name
		elseif sets[name:lower()] or (prior and prior:isSmartCollection()) then
			counts.conflicts[#counts.conflicts + 1] = name
		else
			local have, adds = {}, {}
			if prior then
				for _, photo in ipairs(prior:getPhotos()) do have[photo.localIdentifier] = true end
			end
			for _, photo in ipairs(c:getPhotos()) do
				local rel = Original.path(photo:getRawMetadata('uuid'), 'photo.jpg')
				if have[photo.localIdentifier] then
					counts.kept = counts.kept + 1
				elseif rel then
					local exists = LrFileUtils.exists(provider.under(dest, rel)) == 'file'
					adds[#adds + 1] = { photo = photo, rel = rel, published = exists }
					have[photo.localIdentifier] = true
					if exists then
						counts.published = counts.published + 1
					else
						counts.toPublish = counts.toPublish + 1
					end
				end
			end
			nodes[#nodes + 1] = { name = name, adds = adds }
			counts.collections = counts.collections + 1
		end
	end
	for _, set in ipairs(from:getChildCollectionSets()) do
		local name = set:getName()
		if cols[name:lower()] then
			counts.conflicts[#counts.conflicts + 1] = name
		else
			nodes[#nodes + 1] = {
				name = name,
				set = true,
				children = plan(set, sets[name:lower()], dest, counts),
			}
		end
	end
	return nodes
end

---Create or reuse plan's collections and sets under parent (nil for the
---top level) and add their photos. Call with write access. Lightroom
---forbids reading collections created in the same gate, so only write.
---@param target any LrPublishService
---@param nodes CopyNode[]
---@param parent any? LrPublishedCollectionSet
local function apply(target, nodes, parent)
	for _, node in ipairs(nodes) do
		if node.set then
			local to = target:createPublishedCollectionSet(node.name, parent, true)
			if not to then error('cannot create collection set ' .. node.name) end
			apply(target, node.children, to)
		else
			local to = target:createPublishedCollection(node.name, parent, true)
			if not to then error('cannot create collection ' .. node.name) end
			for _, a in ipairs(node.adds) do
				to:addPhotoByRemoteId(a.photo, a.rel, nil, a.published)
			end
		end
	end
end

---Ask which services to copy from and into. Returns nil when canceled.
---@param context any LrFunctionContext
---@param sources any[] LrPublishService
---@param targets any[] LrPublishService
---@return any? source
---@return any? target
local function choose(context, sources, targets)
	local f = LrView.osFactory()
	local props = LrBinding.makePropertyTable(context)
	local function items(services)
		local list = {}
		for i, s in ipairs(services) do list[#list + 1] = { title = s:getName(), value = i } end
		return list
	end
	props.source, props.target = 1, 1
	for i, s in ipairs(sources) do
		if s:getPluginId() == VAULT_PHOTOS then props.source = i end
	end
	local label = LrView.share 'label'
	local contents = f:column {
		bind_to_object = props,
		spacing = f:control_spacing(),
		f:row {
			f:static_text { title = 'Copy collections from:', alignment = 'right', width = label },
			f:popup_menu { value = LrView.bind 'source', items = items(sources) },
		},
		f:row {
			f:static_text { title = 'Into:', alignment = 'right', width = label },
			f:popup_menu { value = LrView.bind 'target', items = items(targets) },
		},
		f:static_text {
			title = 'Copy collections and sets; reuse matching names. Skip smart collections.\n'
			     .. 'Mark existing JPEG files as published; queue missing photos for export.\n'
			     .. 'Update the manifest and galleries. Leave the source unchanged.',
			height_in_lines = 3,
		},
	}
	local result = LrDialogs.presentModalDialog {
		title = 'Copy Collections into Archive Photos',
		contents = contents,
		actionVerb = 'Copy',
	}
	if result ~= 'ok' then return nil end
	return sources[props.source], targets[props.target]
end

LrFunctionContext.postAsyncTaskWithContext('Copy Collections into Archive Photos', function(context)
	LrDialogs.attachErrorDialogToFunctionContext(context)
	local catalog = LrApplication.activeCatalog()
	local sources, targets = {}, {}
	for _, s in ipairs(catalog:getPublishServices()) do
		if s:getPluginId() == _PLUGIN.id then
			targets[#targets + 1] = s
		else
			sources[#sources + 1] = s
		end
	end
	if #targets == 0 or #sources == 0 then
		LrDialogs.message('Copy Collections into Archive Photos',
			#targets == 0 and 'Create an Archive Photos service and set its destination, then try again.'
			or 'No other publish service to copy from.', 'info')
		return
	end

	local source, target = choose(context, sources, targets)
	if not source then return end
	local settings = target:getPublishSettings()
	local dest = provider.archiveDestination(settings)

	local progressScope = LrProgressScope {
		title = 'Copying collections into Archive Photos',
		functionContext = context,
	}
	progressScope:setCaption('Checking existing files')
	local counts = { collections = 0, published = 0, toPublish = 0, kept = 0, smart = {}, conflicts = {} }
	local nodes = plan(source, target, dest, counts)
	progressScope:setCaption('Copying collections')
	local status = catalog:withWriteAccessDo('Copy Collections into Archive Photos', function()
		apply(target, nodes, nil)
	end, { timeout = 30 })
	if status == 'aborted' then
		progressScope:done()
		LrDialogs.message('Copy Collections into Archive Photos',
			'The catalog was busy. Try again.', 'warning')
		return
	end
	log:trace(string.format('copied %d collections from %s: %d published, %d to publish, %d kept, '
		.. '%d smart skipped, %d name conflicts', counts.collections, source:getName(), counts.published,
		counts.toPublish, counts.kept, #counts.smart, #counts.conflicts))

	provider.updateArchive(catalog, target, dest, settings, {}, progressScope)
	progressScope:done()

	local lines = {
		string.format('%d collections copied from %s into %s.', counts.collections, source:getName(), target:getName()),
		string.format('%d photos adopted without export.', counts.published),
	}
	if counts.toPublish > 0 then
		lines[#lines + 1] = string.format('%d photos missing from the destination; queued for publish.', counts.toPublish)
	end
	if counts.kept > 0 then
		lines[#lines + 1] = string.format('%d photos already in target collections.', counts.kept)
	end
	if #counts.smart > 0 then
		lines[#lines + 1] = 'Smart collections skipped: ' .. table.concat(counts.smart, ', ')
	end
	if #counts.conflicts > 0 then
		lines[#lines + 1] = 'Skipped; the target uses these names for another kind of collection: '
			.. table.concat(counts.conflicts, ', ')
	end
	LrDialogs.message('Copy Collections into Archive Photos', table.concat(lines, '\n'), 'info')
end)
