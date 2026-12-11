-- Unit tests for Gallery.lua (run with lua). Pure Lua, no Lightroom.
-- usage: lua tests/gallery_test.lua [path/to/Gallery.lua]

local M = dofile(arg and arg[1] or 'archivephotos.lrplugin/Gallery.lua')

local T = dofile('tests/harness.lua')
local eq, has = T.eq, T.has

local function u16(n) return string.char(math.floor(n / 256), n % 256) end
local function segment(marker, body) return '\255' .. string.char(marker) .. u16(#body + 2) .. body end

--== jpegSize ==--
do
	local app0 = segment(0xE0, 'JFIF\0\1\1\0\0\1\0\1\0\0')
	local sof0 = segment(0xC0, '\8' .. u16(341) .. u16(512) .. '\3\1\34\0\2\17\1\3\17\1')
	local dht = segment(0xC4, '\0' .. string.rep('\0', 16))
	local w, h = M.jpegSize('\255\216' .. app0 .. dht .. sof0 .. '\255\218')
	eq(w, 512, 'width')
	eq(h, 341, 'height')
	w, h = M.jpegSize('\255\216\255\255' .. segment(0xC2, '\8' .. u16(2000) .. u16(1333) .. '\3'))
	eq(w, 1333, 'progressive, after fill byte')
	eq(h, 2000, 'progressive height')
	eq(M.jpegSize('\255\216' .. app0), nil, 'no frame')
	eq(M.jpegSize('\255\216' .. app0 .. '\255\218'), nil, 'scan before frame')
	eq(M.jpegSize('\255\216' .. sof0:sub(1, 6)), nil, 'truncated frame')
	eq(M.jpegSize('\137PNG'), nil, 'not JPEG')
	eq(M.jpegSize(nil), nil, 'nil')
end

--== escape, url ==--
do
	eq(M.escape([[a<b>&"c']]), 'a&lt;b&gt;&amp;&quot;c&#39;', 'escape')
	eq(M.url('galleries/Trips/2024 Tamalpais #1.html'), 'galleries/Trips/2024%20Tamalpais%20%231.html', 'url')
	eq(M.url('galleries/Café.html'), 'galleries/Caf%C3%A9.html', 'url UTF-8')
end

--== plan ==--
local tree = {
	{ name = 'Trips', collections = {
		{ id = 12, name = 'B', photos = { '0f/b.jpg' } },
		{ id = 13, name = 'A/1 <x>', photos = {} },
	} },
	{ id = 7, name = 'Photos', photos = { '3c/x.jpg', '61/y.jpg', '0f/z.jpg' } },
	{ name = 'Empty set', collections = {} },
}
local pages, pageOf = M.plan(tree)
do
	eq(#pages, 3, 'one page per collection')
	eq(pages[1].path, 'galleries/7.html', 'named by ID; top level first, sorted by name')
	eq(pages[2].path, 'galleries/13.html', 'in a set, still flat; sorted by name')
	eq(pages[3].path, 'galleries/12.html', 'sorted by name')
	eq(pages[2].name, 'A/1 <x>', 'name kept')
	eq(pages[2].trail[1], 'Trips', 'trail')
	eq(#pages[1].trail, 0, 'no trail at top')
	eq(pageOf[tree[2]], pages[1], 'pageOf')
end

--== renderGallery ==--
do
	local info = {
		['3c/x.jpg'] = { caption = 'Fog <over>\nthe ridge', captureTime = '2024-06-14T18:03:22-07:00',
			thumb = '3c/x.thumb.jpg' },
		['61/y.jpg'] = { captureTime = '2024-06-13T09:00:00-07:00', thumb = '61/y.thumb.jpg' },
		['0f/z.jpg'] = {},
	}
	local html = M.renderGallery(pages[1], info)
	has(html, '<title>Photos</title>', 'title')
	has(html, '<a href="../index.html">Index</a>', 'index link')
	has(html, '<a href="../3c/x.jpg"><img src="../3c/x.thumb.jpg" alt="Fog &lt;over&gt;\nthe ridge" loading="lazy"></a>', 'thumbnail linked to photo')
	has(html, '<figcaption>Fog &lt;over&gt;<br>the ridge</figcaption>', 'caption escaped, lines broken')
	has(html, '<img src="../61/y.thumb.jpg" alt="61/y.jpg"', 'path as alt')
	has(html, '<a class="missing" href="../0f/z.jpg">No thumbnail</a>', 'missing thumbnail')
	local y, x, z = html:find('61/y.jpg', 1, true), html:find('3c/x.jpg', 1, true), html:find('0f/z.jpg', 1, true)
	eq(y < x and x < z, true, 'ordered by capture time, unknown last')
	local nested = M.renderGallery(pages[2], {})
	has(nested, '<a href="../index.html">', 'page in a set goes up one')
	has(nested, ' › Trips</nav>', 'trail shown')
	has(nested, '<h1>A/1 &lt;x&gt;</h1>', 'name escaped')
end

--== folders ==--
local photos = {
	{ path = '3c/x.jpg', sourcePath = 'Photos/2024/Tam/DSC1.ARW' },
	{ path = '61/y.jpg', sourcePath = 'Photos/2024/Tam/DSC2.ARW' },
	{ path = '0f/z.jpg', sourcePath = 'Photos/2024/DSC3.ARW' },
	{ path = '0f/b.jpg', sourcePath = 'DSC4.ARW' },
	{ path = '0f/c.jpg' },
}
local folders = M.folders(photos)
do
	eq(#folders, 2, 'top level: Photos and no folder')
	local none, top = folders[2], folders[1]
	eq(top.name, 'Photos', 'root name')
	eq(top.id, nil, 'folder without photos has no page')
	eq(none.name, M.NO_FOLDER, 'no folder group')
	eq(#none.photos, 2, 'file name only, and no source path')
	local y2024 = top.collections[1]
	eq(#y2024.photos, 1, 'photos directly in the folder')
	eq(#y2024.collections[1].photos, 2, 'subfolder photos')
	eq(y2024.collections[1].collections, nil, 'leaf has no children')
	eq(y2024.id:match('^folder%-%x%x%x%x%x%x%x%x$') ~= nil, true, 'id is a hash')
	eq(y2024.id ~= y2024.collections[1].id, true, 'ids differ')
	eq(M.folders(photos)[1].collections[1].id, y2024.id, 'ids are stable')
	eq(#M.folders({}), 0, 'no photos')

	local n = #pages
	M.plan(folders, pages, pageOf)
	eq(#pages, n + 3, 'a page per folder with photos, added to the collection pages')
	eq(pageOf[y2024].path, 'galleries/' .. y2024.id .. '.html', 'folder page path')
	eq(table.concat(pageOf[y2024.collections[1]].trail, '/'), 'Photos/2024', 'folder trail')
	eq(pageOf[top], nil, 'no page without photos')
end

--== renderIndex ==--
do
	local html = M.renderIndex(tree, folders, pageOf)
	has(html, '<h2>Folders</h2>', 'folders section')
	has(html, '<li>Photos\n<ul>\n<li><a href="galleries/' .. folders[1].collections[1].id
		.. '.html">2024</a> <span class="count">1</span>\n<ul>\n<li><a href=', 'folder with photos and subfolders')
	eq(M.renderIndex(tree, {}, pageOf):find('Folders', 1, true), nil, 'no folders section when empty')
	has(html, '<li><a href="galleries/7.html">Photos</a> <span class="count">3</span></li>', 'collection')
	has(html, '<li>Trips\n<ul>\n<li><a href="galleries/13.html">A/1 &lt;x&gt;</a>', 'set nests, name escaped')
	has(html, '<li>Empty set\n<ul>\n</ul>', 'empty set')
end

T.finish()
