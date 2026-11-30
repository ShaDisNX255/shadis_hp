-- On-demand administration requests, independent of the BBS command queue.
local json = require("scripts/libs/json")
local M = {}
function M.start(config)
    if type(config) ~= "table" or type(config.notify_url) ~= "string"
        or type(config.shared_secret) ~= "string" then return end
    local base = config.admin_base_url or config.notify_url:match("^(https?://.+)/notify$")
    if not base then
        print("[Server Admin] Could not derive bridge base URL")
        return
    end
    base = base:gsub("/+$", "")
    local uptime, elapsed, busy = 0, 0, false
    local players = {}
    local function count()
        local n = 0
        for _ in pairs(players) do n = n + 1 end
        return n
    end
    local function post(path, payload, callback)
        Async.request(base .. path, {
            method = "POST",
            headers = {
                ["X-BBS-Secret"] = config.shared_secret,
                ["Content-Type"] = "application/json"
            },
            body = json.encode(payload)
        }).and_then(function(response)
            if callback then callback() end
            if not response or response.status < 200 or response.status >= 300 then
                print("[Server Admin] Request failed: " .. path)
            end
        end)
    end
    local function name(pid)
        local ok, value = pcall(Net.get_player_name, pid)
        return ok and value and value ~= "" and tostring(value) or "Unknown"
    end
    Net:on("player_join", function(ev)
        local pid = ev.player_id
        if players[pid] then return end
        players[pid] = {name = name(pid), joined = uptime}
        post("/admin/event", {
            event = "login", player_name = players[pid].name,
            online_count = count()
        })
    end)
    Net:on("player_disconnect", function(ev)
        local pid = ev.player_id
        local player = players[pid]
        if not player then return end
        players[pid] = nil
        post("/admin/event", {
            event = "logout", player_name = player.name,
            online_count = count(),
            session_seconds = math.floor(uptime - player.joined)
        })
    end)
    local function snapshot(kind)
        local result = {ok = true, uptime = math.floor(uptime), online_count = count()}
        if kind == "players" then
            local list = {}
            for pid, player in pairs(players) do
                local ok, area = pcall(Net.get_player_area, pid)
                list[#list + 1] = {
                    name = name(pid),
                    area = ok and area and tostring(area) or "Unknown",
                    session_seconds = math.floor(uptime - player.joined)
                }
            end
            table.sort(list, function(a,b) return a.name < b.name end)
            -- rxi json encodes an empty table as an array.
            result.players = list
        elseif kind ~= "status" then
            return {ok = false}
        end
        return result
    end
    Net:on("tick", function(ev)
        uptime = uptime + ev.delta_time
        elapsed = elapsed + ev.delta_time
        if busy or elapsed < 3 then return end
        elapsed = 0
        busy = true
        Async.request(base .. "/admin/next", {
            method = "GET",
            headers = {["X-BBS-Secret"] = config.shared_secret}
        }).and_then(function(response)
            if not response or response.status ~= 200 then
                busy = false
                return
            end
            local ok, data = pcall(json.decode, response.body)
            local request = ok and type(data) == "table" and data.request
            if type(request) ~= "table" or type(request.id) ~= "string" then
                busy = false
                return
            end
            local success, result = pcall(snapshot, request.kind)
            post("/admin/result", {
                request_id = request.id,
                result = success and result or {ok = false}
            }, function() busy = false end)
        end)
    end)
end
return M
