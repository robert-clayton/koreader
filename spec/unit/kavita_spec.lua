describe("Kavita plugin", function()
    local KavitaApi, CoverCache, KavitaReader
    local orig_path

    setup(function()
        require("commonrequire")
        orig_path = package.path
        package.path = "plugins/kavita.koplugin/?.lua;" .. package.path
        KavitaApi = require("kavitaapi")
        CoverCache = require("covercache")
        KavitaReader = require("kavitareader")
    end)

    teardown(function()
        package.path = orig_path
    end)

    describe("itemsFromCatalog", function()
        local base = "http://h/api/opds/KEY/libraries"
        local function build(entries, feed_links)
            local api = KavitaApi.new{}
            return api:itemsFromCatalog(
                { feed = { title = "Lib", link = feed_links, entry = entries } }, base)
        end

        it("classifies a navigation entry", function()
            local r = build({
                { title = "Manga", link = {
                    { rel = "subsection", type = "application/atom+xml;profile=opds-catalog;kind=navigation", href = "/api/opds/KEY/libraries/1" },
                } },
            })
            assert.equals(1, #r.items)
            assert.is_true(r.items[1].is_nav)
            assert.is_truthy(r.items[1].nav_url)
        end)

        it("keeps a series cover and treats the series as navigation", function()
            local r = build({
                { title = "Berserk", author = { name = "Miura" }, link = {
                    { rel = "subsection", type = "application/atom+xml;profile=opds-catalog;kind=navigation", href = "/s/1" },
                    { rel = "http://opds-spec.org/image", type = "image/jpeg", href = "/cover?id=1" },
                    { rel = "http://opds-spec.org/image/thumbnail", type = "image/jpeg", href = "/thumb?id=1" },
                } },
            })
            local item = r.items[1]
            assert.is_true(item.is_nav)
            assert.is_truthy(item.image)
            assert.is_truthy(item.thumbnail)
            assert.equals("Berserk", item.title)
            assert.equals("Miura", item.author)
        end)

        it("parses an acquisition leaf", function()
            local r = build({
                { title = "Vol 1", link = {
                    { rel = "http://opds-spec.org/acquisition/open-access", type = "application/epub+zip", href = "/dl/1.epub" },
                } },
            })
            local item = r.items[1]
            assert.is_false(item.is_nav)
            assert.equals(1, #item.acquisitions)
            assert.equals("application/epub+zip", item.acquisitions[1].type)
        end)

        it("parses a PSE stream with count and lastRead", function()
            local r = build({
                { title = "Ch 1", link = {
                    { rel = "http://vaemendis.net/opds-pse/stream", type = "image/jpeg",
                      href = "/stream/1?page={pageNumber}", ["pse:count"] = "20", ["pse:lastRead"] = "3" },
                } },
            })
            local item = r.items[1]
            assert.is_false(item.is_nav)
            assert.is_truthy(item.pse)
            assert.equals(20, item.pse.count)
            assert.equals(3, item.pse.last_read)
        end)

        it("ignores a PSE stream with zero count", function()
            local r = build({
                { title = "Bad", link = {
                    { rel = "http://vaemendis.net/opds-pse/stream", type = "image/jpeg", href = "/s", ["pse:count"] = "0" },
                } },
            })
            assert.is_nil(r.items[1].pse)
        end)

        it("handles an xhtml title table", function()
            local r = build({
                { title = { type = "xhtml", div = "Fancy" }, link = {
                    { rel = "subsection", type = "application/atom+xml;profile=opds-catalog;kind=navigation", href = "/x" },
                } },
            })
            assert.equals("Fancy", r.items[1].title)
        end)

        it("does not produce a table title from nested xhtml", function()
            local r = build({
                { title = { type = "xhtml", div = { p = "nested" } }, author = { name = "A" }, link = {
                    { rel = "http://opds-spec.org/acquisition", type = "application/epub+zip", href = "/d" },
                } },
            })
            assert.is_string(r.items[1].title)
            assert.is_string(r.items[1].text) -- title .. author must not crash
        end)

        it("captures rel=next pagination", function()
            local r = build({}, { { rel = "next", href = "/libraries?pageNumber=2" } })
            assert.is_truthy(r.next_url)
        end)
    end)

    describe("CoverCache helpers", function()
        it("key_for is stable and distinct", function()
            assert.equals(CoverCache._key_for("abc"), CoverCache._key_for("abc"))
            assert.not_equals(CoverCache._key_for("abc"), CoverCache._key_for("abd"))
        end)

        it("image_ext detects formats and rejects non-images", function()
            assert.equals("jpg", CoverCache._image_ext("\255\216\255\224padpadpadpad"))
            assert.equals("png", CoverCache._image_ext("\137PNG\r\n\26\npadpadpad"))
            assert.equals("gif", CoverCache._image_ext("GIF89a" .. string.rep("x", 8)))
            assert.equals("webp", CoverCache._image_ext("RIFF\0\0\0\0WEBPVP8 "))
            assert.is_nil(CoverCache._image_ext("<html>nope</html>"))
            assert.is_nil(CoverCache._image_ext("RIFF\0\0\0\0WAVEfmt ")) -- RIFF, not WEBP
        end)
    end)

    describe("filetype_for", function()
        it("uses the href suffix for a known type", function()
            assert.equals("epub",
                KavitaReader.filetype_for({ href = "/dl/book.epub", type = "application/epub+zip" }))
        end)
    end)
end)
