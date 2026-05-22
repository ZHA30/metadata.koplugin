local http = require("socket.http")
local socket = require("socket")
local socket_url = require("socket.url")
local socketutil = require("socketutil")

local Cover = {}

local function closeFile(file)
    if file then
        pcall(function()
            file:close()
        end)
    end
end

function Cover.fileSuffix(url)
    local ok, parsed = pcall(socket_url.parse, url or "")
    local path = ok and parsed and parsed.path or ""
    local suffix = path:match("%.([%w]+)$")
    suffix = suffix and suffix:lower()
    if suffix == "jpeg" then
        return "jpg"
    end
    if suffix == "jpg" or suffix == "png" or suffix == "webp" or suffix == "gif" then
        return suffix
    end
    return "jpg"
end

function Cover.candidates(meta)
    local candidates = {}
    local seen = {}
    local function add(candidate)
        local url = type(candidate) == "table" and candidate.url or candidate
        if type(url) ~= "string" or not url:match("^https?://") or seen[url] then
            return
        end
        seen[url] = true
        if type(candidate) == "table" then
            table.insert(candidates, candidate)
        else
            table.insert(candidates, { url = url })
        end
    end

    if meta.cover_urls then
        for _, candidate in ipairs(meta.cover_urls) do
            add(candidate)
        end
    end
    add(meta.cover_url)
    return candidates
end

function Cover.tempPath(url, index)
    return string.format("%s.metadata-cover-%d.%s", os.tmpname(), index, Cover.fileSuffix(url))
end

function Cover.download(url, tmp_path, referer)
    local current_url = url

    for _ = 1, 5 do
        local tmp_file = io.open(tmp_path, "wb")
        if not tmp_file then
            return nil, "cannot create temporary file"
        end

        socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
        local ok, code, headers, status = pcall(function()
            return socket.skip(1, http.request{
                url     = current_url,
                method  = "GET",
                headers = {
                    ["User-Agent"] = "Mozilla/5.0",
                    ["Accept"] = "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8",
                    ["Accept-Encoding"] = "identity",
                    ["Referer"] = referer,
                },
                sink    = socketutil.file_sink(tmp_file),
            })
        end)
        socketutil:reset_timeout()

        if not ok then
            closeFile(tmp_file)
            return nil, tostring(code)
        end

        closeFile(tmp_file)
        code = tonumber(code)
        if code == 200 then
            return code
        end

        os.remove(tmp_path)
        local is_redirect = code == 301 or code == 302 or code == 303 or code == 307 or code == 308
        if headers and headers.location and is_redirect then
            local next_url = socket_url.absolute(current_url, headers.location)
            if current_url:match("^https://") and next_url:match("^http://") then
                return code, "insecure HTTPS to HTTP redirect"
            end
            current_url = next_url
        else
            return code, status
        end
    end

    return nil, "too many redirects"
end

return Cover
