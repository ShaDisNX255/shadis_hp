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
    -- Entry scripts can have isolated Lua globals. Initialize a local renderer
    -- before player_join rather than depending on the raids entry environment.
    local marquee_ok, Marquee = pcall(require, "scripts/raids/marquee")
    local display_ok, display
    if marquee_ok then
        display_ok, display = pcall(Marquee.init)
    else
        display_ok, display = false, Marquee
    end
    if not display_ok then
        print("[Server Admin] Marquee initialization failed: " .. tostring(display))
    else
        print("[Server Admin] Marquee renderer ready")
    end
    local uptime, elapsed, busy = 0, 0, false
    local players = {}
    local join_serial = 0
    -- Session marker is only for checking that the selected connection still exists.
    local boot_marker = tostring(os.time()) .. ":" .. tostring(players)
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
        join_serial = join_serial + 1
        players[pid] = {name = name(pid), joined = uptime,
            session_id = boot_marker .. ":" .. tostring(join_serial)}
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
                    player_id = tostring(pid),
                    session_id = player.session_id,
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
    local function valid_text(value, max_bytes)
        return type(value) == "string" and #value <= max_bytes and value:find("%S") ~= nil
    end

    local function execute_announcement(request)
        if type(request.expires_at) ~= "number" or os.time() >= request.expires_at then
            return {ok = false, error = "Announcement expired"}
        end
        local payload = request.payload
        if type(payload) ~= "table" then
            return {ok = false, error = "Invalid announcement payload"}
        end
        if request.kind == "marquee" then
            if not valid_text(payload.marquee, 960) then
                return {ok = false, error = "Invalid marquee message"}
            end
            if not display_ok then
                return {ok = false, error = "Marquee renderer unavailable; check server startup log"}
            end
            local targeted, sent = 0, 0
            for pid in pairs(players) do
                targeted = targeted + 1
                local ok, drawn = pcall(Marquee.draw, display, pid, payload.marquee, {
                    loops = 2, speed = "medium", id = "__admin_announce"
                })
                if ok and drawn == true then
                    sent = sent + 1
                else
                    print("[Server Admin] Marquee failed for " .. tostring(pid) .. ": " .. tostring(drawn))
                end
            end
            print(("[Server Admin] Marquee dispatched: %d/%d"):format(sent, targeted))
            return {ok = true, targeted = targeted, sent = sent, failed = targeted - sent}
        end

        if not valid_text(payload.title, 320) or not valid_text(payload.body, 6000)
            or (payload.notice ~= nil and not valid_text(payload.notice, 720)) then
            return {ok = false, error = "Invalid email fields"}
        end
        local targets = {}
        if payload.player_id ~= nil or payload.session_id ~= nil then
            if type(payload.player_id) ~= "string" or type(payload.session_id) ~= "string" then
                return {ok = false, error = "Invalid recipient"}
            end
            for pid, player in pairs(players) do
                if tostring(pid) == payload.player_id and player.session_id == payload.session_id then
                    targets[1] = pid
                    break
                end
            end
            if #targets == 0 then
                return {ok = false, error = "Selected player is no longer online in that session"}
            end
        else
            for pid in pairs(players) do targets[#targets + 1] = pid end
        end

        local ezemail = require("scripts/ezlibs-scripts/ezemail")
        local sent = 0
        for _, pid in ipairs(targets) do
            local mail = {
                id = "ADMIN_" .. request.id,
                icon = 1,
                title = payload.title,
                from = "Admin",
                body = payload.body,
                mug_texture_path = "/server/assets/ezlibs-assets/eznpcs/mug/luigi-idle.png",
                mug_animation_path = "/server/assets/ezlibs-assets/eznpcs/mug/mug.animation",
                read = false
            }
            local ok, delivered = pcall(ezemail.send_temp, pid, mail, {
                notify_message = payload.notice
            })
            if ok and delivered == true then sent = sent + 1 end
        end
        return {ok = true, targeted = #targets, sent = sent, failed = #targets - sent}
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
            local success, result
            if request.kind == "marquee" or request.kind == "temp_email" then
                success, result = pcall(execute_announcement, request)
            else
                success, result = pcall(snapshot, request.kind)
            end
            if not success then
                print("[Server Admin] Command failed: " .. tostring(result))
            elseif type(result) == "table" and result.ok == false then
                print("[Server Admin] Command rejected: " .. tostring(result.error or request.kind))
            end
            post("/admin/result", {
                request_id = request.id,
                result = success and result or {ok = false}
            }, function() busy = false end)
        end)
    end)
end
return M
