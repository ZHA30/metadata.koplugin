local _ = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "i18n/po.lua")

return {
    fullname = _("Metadata"),
    description = _("Search and apply book metadata from online sources."),
}
