-- teamsolver v1 alpha by osk4rrv
-- build v1 alpha core 4 6 05122026

local ffi = require("ffi")
local bit = require("bit")
local accent = {163, 247, 160}
local accent_hex = string.format("\a%02X%02X%02XFF", accent[1], accent[2], accent[3])

local function color_text(before, green, after)
    return (before or "") .. accent_hex .. green .. "\r" .. (after or "")
end

local memory = {anim_offset = 0x9960}

local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

local function normalize_yaw(value)
    return (value + 180) % 360 - 180
end

do
    local anim_state_type = ffi.typeof([[
        struct {
            char pad0[0x6C];
            float last_time;
            int frame;
            float step;
            float eye_yaw;
            float pitch;
            float body_yaw;
            float last_body_yaw;
            float move_yaw;
            float move_goal;
            float move_delta;
            char pad1[4];
            float cycle;
            float move_weight;
            char pad2[4];
            float duck;
            float land_duck;
            char pad3[4];
            struct { float x, y, z; } pos;
            struct { float x, y, z; } last_pos;
            float vel_x;
            float vel_y;
            char pad4[0x1C];
            float speed;
            float up_speed;
            float run_frac;
            float walk_frac;
            float duck_frac;
            float move_time;
            float stop_time;
            bool on_ground;
            bool landing;
            char pad5[6];
            float air_time;
            float last_z;
            float land_scale;
            float run_blend;
            char pad6[0x214];
            float min_yaw;
            float max_yaw;
        }
    ]])
    local entity_list = client.create_interface("client.dll", "VClientEntityList003")
    local get_entity = ffi.cast("void*(__thiscall*)(void*, int)", ffi.cast("void***", entity_list)[0][3])
    local anim_pointer = ffi.typeof("$**", anim_state_type)

    function memory.get_anim(index)
        local base = ffi.cast("char*", get_entity(entity_list, index))
        local anim = ffi.cast(anim_pointer, base + memory.anim_offset)[0][0]
        return {
            last_time = anim.last_time, eye_yaw = anim.eye_yaw, body_yaw = anim.body_yaw,
            duck = anim.duck, walk_frac = anim.walk_frac, duck_frac = anim.duck_frac,
            run_blend = anim.run_blend, min_yaw = anim.min_yaw, max_yaw = anim.max_yaw,
            on_ground = anim.on_ground,
            pos = {x = anim.pos.x, y = anim.pos.y, z = anim.pos.z}
        }
    end
end

local get_prop = entity.get_prop

local function get_vector(index, prop)
    local x, y, z = get_prop(index, prop)
    return {x = x, y = y, z = z}
end

function memory.get_player(index)
    local pos = get_vector(index, "m_vecOrigin")
    local vel = get_vector(index, "m_vecVelocity")
    local _, yaw = get_prop(index, "m_angEyeAngles")
    local flags = get_prop(index, "m_fFlags")
    local sim_time = get_prop(index, "m_flSimulationTime")
    return {
        pos = pos, vel = vel, eye_yaw = yaw,
        lby = get_prop(index, "m_flLowerBodyYawTarget"), sim_time = sim_time,
        on_ground = bit.band(flags, 1) ~= 0,
        duck = get_prop(index, "m_flDuckAmount")
    }
end

-- movement yaw limits
function memory.get_bounds(anim)
    local low, high = anim.min_yaw, anim.max_yaw
    local duck, walk = anim.duck, anim.walk_frac
    local crouch, blend = anim.duck_frac, anim.run_blend
    local scale = 1 + (-0.3 * blend - 0.2) * clamp(walk, 0, 1)
    scale = scale + duck * clamp(crouch, 0, 1) * (0.5 - scale)
    return math.max(-58, low * scale), math.min(58, high * scale)
end

-- alpha ui
ui.new_label("LUA", "A", color_text("Alpha ", "settings"))
local off_water = ui.new_checkbox("LUA", "A", color_text("Turn off ", "watermark"))
local off_clan = ui.new_checkbox("LUA", "A", color_text("Turn off ", "clantag"))
local off_trash = ui.new_checkbox("LUA", "A", color_text("Turn off ", "trashtalk"))
local keep_yaw = ui.new_checkbox("LUA", "A", "Keep resolver angle applied")
ui.set(keep_yaw, true)

-- rage ui
ui.new_label("RAGE", "Other", color_text("Team", "Solver"))
local general = ui.new_checkbox("RAGE", "Other", color_text("Enable ", "Team", "Solver"))
local resolver_type = ui.new_combobox("RAGE", "Other", color_text("Resolver ", "type"),
    "Automatic", "Animstate", "LBY")
local resolve_defensive = ui.new_checkbox("RAGE", "Other", "Resolve defensive (alpha)")
local consolelog = ui.new_checkbox("RAGE", "Other", color_text("Console ", "aimbot", " logs"))
local console_filter = ui.new_checkbox("RAGE", "Other", color_text("Console ", "filter"))
ui.set(consolelog, true)

-- console filter
local saved_filter
local function set_console_filter(enabled)
    if enabled then
        if saved_filter then return end
        -- save original once
        saved_filter = {
            developer = cvar.developer:get_int(),
            text = cvar.con_filter_text:get_string(),
            text_out = cvar.con_filter_text_out:get_string(),
            enabled = cvar.con_filter_enable:get_int()
        }
        cvar.developer:set_int(0)
        cvar.con_filter_text:set_string("__teamsolver_engine_spew_muted__")
        cvar.con_filter_text_out:set_string("")
        cvar.con_filter_enable:set_int(1)
    elseif saved_filter then
        cvar.developer:set_int(saved_filter.developer)
        cvar.con_filter_text:set_string(saved_filter.text)
        cvar.con_filter_text_out:set_string(saved_filter.text_out)
        cvar.con_filter_enable:set_int(saved_filter.enabled)
        saved_filter = nil
    end
end

local shots, shot_queue, impact_shot = {}, {}, nil
local last_hurt
-- new table cancels pending logs
local function clear_shots()
    shots, shot_queue, impact_shot = {}, {}, nil
    last_hurt = nil
end

local function logs_on()
    return ui.get(general) and ui.get(consolelog)
end

local runtime = {players = {}, saved = {}, applied = {}}
local force_field, yaw_field = "Force body yaw", "Force body yaw value"

local function release_player(index)
    local saved = runtime.saved[index]
    if saved then
        plist.set(index, force_field, saved.force)
        plist.set(index, yaw_field, saved.yaw)
        runtime.saved[index], runtime.applied[index] = nil, nil
    end
end

local function restore_all()
    for index in pairs(runtime.saved) do release_player(index) end
end

local function reset_resolver()
    restore_all()
    runtime.players = {}
end

function runtime.clear_overrides()
    reset_resolver()
    for _, index in ipairs(entity.get_players(true)) do
        plist.set(index, force_field, false)
    end
end
ui.new_button("LUA", "A", "Reset forced yaw", runtime.clear_overrides)

local clear_history, match_anim, remember_sample, pick_yaw, sample_fresh
do
    local choke_cost = 0.008
    local switch_margin = 0.035
    local disagreement_margin = 0.1
    local score_epsilon = 0.000001

    local function diff(a, b) return normalize_yaw(a - b) end
    local function speed(player) return math.sqrt(player.vel.x ^ 2 + player.vel.y ^ 2) end
    local function distance(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end
    local function median(values)
        table.sort(values)
        local n = #values
        return n % 2 == 1 and values[(n + 1) / 2] or (values[n / 2] + values[n / 2 + 1]) * 0.5
    end
    local function approach(goal, value, step)
        return normalize_yaw(value + clamp(diff(goal, value), -step, step))
    end

    function clear_history(state)
        state.history = {}
        state.move, state.body, state.next_body, state.pick = nil, nil, nil, nil
        state.recovery = nil
    end

    -- anim packet match
    function match_anim(record, anim)
        record.raw, record.bad, record.model, record.anim_time = nil, nil, nil, nil
        record.low, record.high = -58, 58
        if math.abs(diff(anim.eye_yaw, record.player.eye_yaw)) > 5 then record.bad = "eye mismatch"; return end
        if anim.on_ground ~= record.player.on_ground then record.bad = "ground mismatch"; return end
        if math.abs(anim.duck - record.player.duck) > 0.2 then
            record.bad = "duck mismatch"; return
        end
        local stamp = anim.last_time
        if record.previous_anim_time and stamp <= record.previous_anim_time then
            record.bad = "anim stale"; return
        end
        if math.abs(stamp - record.sim) > record.interval * 0.5 then
            record.bad = "anim time mismatch"; return
        end
        local pos = anim.pos
        local drift = distance(pos, record.player.pos) ^ 2 + (pos.z - record.player.pos.z) ^ 2
        if drift > math.max(16, record.speed * record.interval * 2) ^ 2 then
            record.bad = "position mismatch"; return
        end
        local low, high = memory.get_bounds(anim)
        record.low, record.high = low, high
        local raw = diff(anim.eye_yaw, anim.body_yaw)
        if raw < low - 1 or raw > high + 1 then record.bad = "range"; return end
        record.raw, record.anim_time = clamp(raw, low, high), stamp
        local foot = record.seed or normalize_yaw(anim.body_yaw)
        local offset = clamp(diff(record.player.eye_yaw, foot), low, high)
        foot = normalize_yaw(record.player.eye_yaw - offset)
        if record.player.on_ground and record.dt > 0 then
            local target, rate = record.player.lby, 100
            if record.speed > 0.1 then
                target, rate = record.player.eye_yaw, 30 + 20 * clamp(anim.run_blend, 0, 1)
            end
            if target then foot = approach(target, foot, math.min(record.dt, 0.25) * rate) end
        end
        record.model = normalize_yaw(record.player.eye_yaw - clamp(diff(record.player.eye_yaw, foot), low, high))
    end

    function remember_sample(state, player, anim, now, interval)
        local history = state.history or {}
        local previous = history[#history]
        if previous and player.sim_time == previous.sim then return previous end
        local dt = previous and player.sim_time - previous.sim or 0
        local position_delta, position_limit
        if previous and dt > 0 then
            position_delta = math.sqrt(distance(player.pos, previous.player.pos) ^ 2 + (player.pos.z - previous.player.pos.z) ^ 2)
            local current_speed = math.sqrt(speed(player) ^ 2 + player.vel.z ^ 2)
            local previous_speed = math.sqrt(speed(previous.player) ^ 2 + previous.player.vel.z ^ 2)
            position_limit = math.max(64, math.max(current_speed, previous_speed) * dt * 1.5 + 24)
        end
        local reset = previous and (dt < 0 or dt > 0.5 or now < previous.time
            or now - previous.time > 0.5 or (position_delta and position_delta > position_limit)) or false
        if reset then
            history, previous, dt = {}, nil, 0
            clear_history(state)
        end
        state.history = history
        local velocity = speed(player)
        local motion = not player.on_ground and "air" or
            ((velocity >= 20 or (previous and previous.motion == "moving" and velocity > 5)) and "moving" or
            (velocity > 2 and "slow" or "idle"))
        local landed = previous and player.on_ground and not previous.player.on_ground or false
        local duck_changed = previous and math.abs((player.duck or 0) - (previous.player.duck or 0)) > 0.2
        local ground_changed = previous and player.on_ground ~= previous.player.on_ground
        local boundary = reset or ground_changed or duck_changed or (previous and motion ~= previous.motion)
        if not state.segment or boundary then state.segment = (state.segment or 0) + 1 end
        if landed or not player.on_ground or duck_changed then state.move, state.body, state.next_body = nil, nil, nil end
        local gap_ticks = previous and math.max(0, math.floor(dt / interval + 0.5) - 1) or 0
        local record = {
            player = player, sim = player.sim_time, time = now, dt = dt, interval = interval,
            speed = velocity, motion = motion, landed = landed, reset = reset,
            segment = state.segment,
            choke = gap_ticks,
            seed = previous and not boundary and previous.model or nil,
            previous_anim_time = previous and (previous.anim_time or previous.previous_anim_time)
        }
        if previous and dt > 0 then
            -- velocity vs travel
            local travel_speed = distance(player.pos, previous.player.pos) / dt
            record.speed_bad = velocity > 20 and travel_speed < 2
                or (velocity < 2 and travel_speed > 40)
                or travel_speed > math.max(velocity, previous.speed) + 80
        end
        local changed = previous and player.lby and previous.player.lby
            and math.abs(diff(player.lby, previous.player.lby)) > 1
        if record.speed_bad then
            state.move, state.body, state.next_body = nil, nil, nil
        elseif player.on_ground and not landed and not duck_changed then
            if motion == "moving" then
                state.body = nil
                if player.lby and previous and previous.motion == "moving"
                    and not previous.speed_bad then
                    state.move = {yaw = player.lby, time = player.sim_time, pos = player.pos}
                    state.next_body = player.sim_time + 0.22
                else
                    state.move, state.next_body = nil, nil
                end
            elseif changed and previous and previous.player.on_ground and not previous.speed_bad then
                local due = state.next_body
                local timed = due and previous.sim <= due + interval and player.sim_time >= due - interval or false
                local rapid = state.body and player.sim_time - state.body.time < 0.2 or false
                state.body = {yaw = player.lby, time = player.sim_time, timed = timed, rapid = rapid,
                    observed = dt > 0 and dt <= math.max(interval * 2.5, 0.02), segment = record.segment}
                state.next_body = player.sim_time + 1.1
            end
        end
        record.move, record.body = state.move, state.body
        match_anim(record, anim)
        history[#history + 1] = record
        while #history > 48 or (#history > 1 and record.sim - history[1].sim > 1.5) do table.remove(history, 1) end
        return record
    end

    -- eye phases
    local function eye_pattern(state)
        local history = state.history or {}
        local record = history[#history]
        if not record then return {kind = "warming"} end
        if record.behavior then return record.behavior end
        local samples = {}
        for i = #history, math.max(1, #history - 31), -1 do
            local old = history[i]
            if old.segment ~= record.segment or record.sim - old.sim > 1.2 or old.dt > 0.25 then break end
            table.insert(samples, 1, old)
        end
        local out = {kind = "complex"}
        local tolerance, size = 12, 0
        local function finish(kind)
            out.kind = kind
            record.behavior = out
            return out
        end
        if #samples < 4 then return finish("warming") end
        local travel, small, positive, negative, turns, last_sign = 0, 0, 0, 0, 0, nil
        for i = 2, #samples do
            local step = diff(samples[i].player.eye_yaw, samples[i - 1].player.eye_yaw)
            travel = travel + math.abs(step)
            if math.abs(step) >= 2 then
                if math.abs(step) <= 55 then small = small + 1 end
                local sign = step > 0
                if sign then positive = positive + 1 else negative = negative + 1 end
                if last_sign ~= nil and last_sign ~= sign then turns = turns + 1 end
                last_sign = sign
            end
        end
        if #samples >= 6 and travel >= 40 and turns <= 2 then
            local changes = positive + negative
            if changes >= 4 and small >= changes * 0.85 then
                return finish(math.max(positive, negative) >= changes * 0.85 and "spin" or "sway")
            end
        end
        local clusters, assigned = {}, {}
        for i = 1, #samples do
            local yaw = samples[i].player.eye_yaw
            local nearest, error
            for j = 1, #clusters do
                local delta = math.abs(diff(yaw, clusters[j].center))
                if not error or delta < error then nearest, error = j, delta end
            end
            if not nearest or error > tolerance then
                if #clusters < 4 then
                    clusters[#clusters + 1] = {anchor = yaw, center = yaw, values = {}}
                    nearest = #clusters
                else
                    nearest = nil
                end
            end
            assigned[i] = nearest or 0
            if nearest then
                local cluster = clusters[nearest]
                -- wrap at 180
                cluster.values[#cluster.values + 1] = diff(yaw, cluster.anchor)
                cluster.center = normalize_yaw(cluster.anchor + median(cluster.values))
            end
        end
        local supported, rejected, worst = 0, 0, 0
        for i = 1, #clusters do
            local cluster = clusters[i]
            if #cluster.values >= 2 then
                supported = supported + 1
                for j = 1, #cluster.values do
                    worst = math.max(worst, math.abs(diff(cluster.anchor + cluster.values[j], cluster.center)))
                end
            end
        end
        local switches, held, last, transitions = 0, false, nil, {}
        for i = 1, #samples do
            local phase = assigned[i]
            if phase == 0 or #clusters[phase].values < 2 then
                rejected, last = rejected + 1, nil
            else
                if last then
                    if phase == last then
                        held = true
                    else
                        switches = switches + 1
                        transitions[last] = transitions[last] or {}
                        transitions[last][phase] = (transitions[last][phase] or 0) + 1
                    end
                end
                last = phase
            end
        end
        local phase = assigned[#samples]
        if phase == 0 or #clusters[phase].values < 2 or rejected > math.max(1, math.floor(#samples * 0.1)) then
            return finish("complex")
        end
        if supported == 1 and rejected == 0 then return finish("stable") end
        if supported < 2 or #samples - rejected < math.max(6, supported * 2)
            or switches < math.max(2, supported) or worst > 12 then return finish("complex") end
        local coherent, total = 0, 0
        for _, next_phases in pairs(transitions) do
            local best = 0
            for _, count in pairs(next_phases) do best, total = math.max(best, count), total + count end
            coherent = coherent + best
        end
        -- phase transitions need to repeat
        if total == 0 or coherent / total < 0.65 then return finish("complex") end
        for i = 1, #clusters do
            for j = i + 1, #clusters do
                if #clusters[i].values >= 2 and #clusters[j].values >= 2 then
                    size = math.max(size, math.abs(diff(clusters[i].center, clusters[j].center)))
                end
            end
        end
        if size < 25 then return finish("complex") end
        out.center, out.grouped = clusters[phase].center, true
        return finish(supported == 2 and (held and "held jitter" or "jitter") or supported .. "-phase")
    end

    -- 3 new updates after reset
    local function sample_recovery(state, record)
        if record.recovery_from == nil then
            record.recovery_from = state.recovery or 0
        end
        local left = record.recovery_from
        if record.reset then
            left = 3
        elseif left > 0 then
            if record.dt > 0 and record.dt <= 0.5 + record.interval * 0.5 then
                left = left - 1
            else
                left = 3
            end
        end
        record.recovery, state.recovery = left, left
        return left
    end

    -- lby flick check
    local function watch_lby(state, record)
        if record.lby_watch then return record.lby_watch end
        local history, player = state.history or {}, record.player
        local out = {allow_update = false}
        record.lby_watch = out
        if not player.on_ground or player.lby == nil then return out end
        local previous = history[#history - 1]
        if record.speed_bad or (previous and previous.segment == record.segment and previous.speed_bad) then
            out.block_all = true
            return out
        end
        if record.motion == "moving" then return out end
        local samples = {}
        for i = #history, math.max(1, #history - 47), -1 do
            local old = history[i]
            if old.segment ~= record.segment or record.sim - old.sim > 1.2
                or not old.player.on_ground or old.player.lby == nil or old.speed_bad or old.dt > 0.25 then break end
            table.insert(samples, 1, old)
        end
        local steady = 0
        for i = #samples, 1, -1 do
            if math.abs(diff(samples[i].player.lby, player.lby)) > 2 then break end
            steady = steady + 1
        end
        local last_change, last_irregular
        for i = 2, #samples do
            local old, before = samples[i], samples[i - 1]
            local magnitude = math.abs(diff(old.player.lby, before.player.lby))
            if magnitude > 2 then
                local observed = old.dt > 0 and old.dt <= math.max(old.interval * 2.5, 0.02)
                if last_change and observed and last_change.observed then
                    local age = old.sim - last_change.sim
                    if magnitude >= 15 and last_change.magnitude >= 15 then
                        if age <= 0.25 and math.abs(diff(old.player.lby, last_change.from)) <= 3 then
                            last_irregular = old.sim
                        elseif age < 0.2 then
                            last_irregular = old.sim
                        end
                    end
                end
                last_change = {sim = old.sim, from = before.player.lby, magnitude = magnitude, observed = observed}
            end
        end
        if last_irregular and (record.sim - last_irregular <= 0.2 or steady < 3) then return out end
        if steady < 2 then return out end
        out.allow_update = true
        return out
    end

    local function add(candidates, record, family, name, raw, score, strong)
        if raw < record.low - 1 or raw > record.high + 1 then return end
        local rounded = raw >= 0 and math.floor(raw + 0.5) or math.ceil(raw - 0.5)
        candidates[#candidates + 1] = {
            family = family, name = name, raw = raw,
            yaw = clamp(rounded, math.ceil(record.low), math.floor(record.high)),
            score = clamp(score, 0, 0.97), strong = strong or false
        }
    end

    local function lby(state, record, candidates, profile)
        local player, history = record.player, state.history
        if not player.on_ground then return end
        if record.landed then return end
        if not player.lby then return end
        if #history < 2 then return end
        if profile.block_all then return end
        local penalty = math.min(record.choke, 12) * choke_cost + (record.speed_bad and 0.1 or 0)
        if record.motion == "moving" and record.move and not record.speed_bad then
            add(candidates, record, "LBY", "lby moving", diff(player.eye_yaw, player.lby), 0.88 - penalty, record.choke <= 4)
        end
        if profile.allow_update and record.body and record.body.segment == record.segment then
            local age = record.sim - record.body.time
            if age <= 0.2 then
                local score = record.body.timed and record.body.observed and 0.78 or 0.74
                if record.body.rapid then score = score - 0.18 end
                add(candidates, record, "LBY", "lby update", diff(player.eye_yaw, record.body.yaw),
                    score - age * 0.3 - penalty)
            end
        end
        if record.motion ~= "moving" and record.move then
            local age = record.sim - record.move.time
            if age <= 0.22 + record.interval and distance(player.pos, record.move.pos) <= 24 and not record.speed_bad then
                add(candidates, record, "LBY", "lby stop", diff(player.eye_yaw, record.move.yaw),
                    0.83 - age * 0.25 - penalty)
            end
        end
        if profile.allow_update and (record.motion == "idle" or record.motion == "slow") then
            local stable = 0
            for i = #history, math.max(1, #history - 5), -1 do
                local old = history[i]
                if old.segment ~= record.segment or old.speed_bad or not old.player.on_ground or not old.player.lby or record.sim - old.sim > 0.25
                    or math.abs(diff(player.lby, old.player.lby)) > 2 then break end
                stable = stable + 1
            end
            if stable >= 3 then
                local score = 0.6 + math.min(stable - 3, 3) * 0.01 - penalty
                if record.motion == "slow" then score = score - 0.08 end
                add(candidates, record, "LBY", "lby stable", diff(player.eye_yaw, player.lby), score)
            end
        end
    end

    -- same phase only
    local function anim(state, record, candidates, behavior, guarded)
        if record.bad then return end
        local values = {}
        local window = math.min(1.2, math.max(behavior.grouped and 0.75 or 0.3, record.dt * 4 + record.interval))
        for i = #state.history, math.max(1, #state.history - 31), -1 do
            local old = state.history[i]
            if old.segment ~= record.segment or record.sim - old.sim > window then break end
            local phase = not behavior.grouped or math.abs(diff(old.player.eye_yaw, behavior.center)) <= 12
            local usable = old.raw and not old.bad
                and (not guarded or (old.recovery or 0) < 2)
            if phase and usable then values[#values + 1] = old.raw end
        end
        local needed = record.motion == "air" and 4 or 3
        if #values < needed then return end
        local center = median(values)
        local errors, worst = {}, 0
        for i = 1, #values do
            errors[i] = math.abs(values[i] - center)
            worst = math.max(worst, errors[i])
        end
        local spread = median(errors)
        if worst > 18 or math.abs(record.raw - center) > 12 then return end
        local score = 0.55 + math.min(#values - 1, 4) * 0.045 - spread * 0.008
        score = score - math.min(record.choke, 12) * choke_cost - (record.speed_bad and 0.08 or 0)
        if record.motion == "air" then score = score - 0.08 end
        if record.landed then score = score - 0.12 end
        if behavior.grouped then score = score - 0.03 end
        local model = record.model and diff(record.player.eye_yaw, record.model)
        local fit = model and math.abs(model - record.raw)

        if fit and fit > 15 and not behavior.grouped then
            score = score - math.min(0.08, (fit - 15) * 0.003)
        end
        add(candidates, record, "Animstate", behavior.grouped and "anim phase" or "anim stable", center, score)
    end

    function pick_yaw(state, mode, guarded)
        local history = state.history or {}
        local record = history[#history]
        if not record then return nil end
        local previous = state.pick
        state.pick = nil
        local behavior = eye_pattern(state)
        local recovery = sample_recovery(state, record)
        local lby_profile = watch_lby(state, record)
        if guarded and recovery > 0 then return nil end
        if #history < 2 then return nil end
        local candidates = {}
        if mode ~= "Animstate" then lby(state, record, candidates, lby_profile) end
        if mode ~= "LBY" then anim(state, record, candidates, behavior, guarded) end
        if #candidates == 0 then return nil end

        table.sort(candidates, function(a, b)
            if a.score == b.score then return a.name < b.name end
            return a.score > b.score
        end)
        local best, eligible = nil, {}
        for i = 1, #candidates do
            local candidate = candidates[i]
            local threshold = candidate.family == "Animstate" and 0.62 or (mode == "LBY" and 0.6 or 0.68)
            if candidate.score + score_epsilon >= threshold then
                eligible[#eligible + 1] = candidate
                best = best or candidate
            end
        end
        if not best then return nil end
        if mode == "Automatic" then
            for i = 1, #eligible do
                local other = eligible[i]
                if other.family ~= best.family and not best.strong and not other.strong
                    and math.abs(best.raw - other.raw) >= 20 and best.score - other.score <= disagreement_margin + score_epsilon then
                    return nil
                end
            end
        end
        if previous and previous.segment == record.segment and record.sim - previous.sim <= 0.25 then
            for i = 1, #eligible do
                local current = eligible[i]
                if current.family == previous.family and current.name == previous.name
                    and best.score - current.score <= switch_margin and (not best.strong or current.strong) then
                    best = current
                    break
                end
            end
        end
        -- zero leave default
        if best.yaw == 0 then return nil end
        state.pick = {name = best.name, family = best.family, sim = record.sim, segment = record.segment}
        return best.yaw
    end

    -- sample age
    function sample_fresh(state, now)
        local record = state.history and state.history[#state.history]
        if not record then return false end
        local limit = clamp(record.dt * 1.5 + record.interval, 0.1, 0.25)
        return now >= record.time and now - record.time <= limit
    end

end

local function collect_players()
    if not ui.get(general) then return end
    local mode = ui.get(resolver_type)
    local now, interval = globals.realtime(), globals.tickinterval()
    local seen = {}
    local players = entity.get_players(true)
    for i = 1, #players do
        local index = players[i]
        if entity.is_alive(index) and not entity.is_dormant(index) then
            seen[index] = true
            local state = runtime.players[index]
            if not state then state = {}; runtime.players[index] = state end
            state.last_seen, state.suspended = now, nil
            local sim = get_prop(index, "m_flSimulationTime")
            if state.sim ~= sim then
                state.sim = sim
                local player = memory.get_player(index)
                local record = remember_sample(state, player, memory.get_anim(index), now, interval)
                if record.reset then release_player(index) end
                state.yaw = pick_yaw(state, mode, ui.get(resolve_defensive))
                if state.yaw == nil then release_player(index) end
            end
        end
    end
    for index, state in pairs(runtime.players) do
        if not seen[index] then
            release_player(index)
            state.suspended, state.yaw = true, nil
            if not entity.is_alive(index) or now - state.last_seen > 1 then
                runtime.players[index] = nil
            end
        end
    end
end

local function refresh_animation(index, state, phase)
    if state.suspended or ui.get(resolver_type) == "LBY" then return end
    if not sample_fresh(state, globals.realtime()) then return end
    local history = state.history
    local record = history and history[#history]
    if not record or not record.bad then return end
    if not entity.is_alive(index) or entity.is_dormant(index) then return end
    local token = phase == "pre_render" and globals.realtime() or globals.tickcount()
    record.retry_phases = record.retry_phases or {}
    if record.retry_phases[phase] == token then return end
    record.retry_phases[phase] = token
    if get_prop(index, "m_flSimulationTime") ~= record.sim then
        return
    end
    local anim = memory.get_anim(index)
    match_anim(record, anim)
    state.yaw = pick_yaw(state, ui.get(resolver_type), ui.get(resolve_defensive))
end

local function refresh_pending_animations()
    if not ui.get(general) then return end
    for index, state in pairs(runtime.players) do refresh_animation(index, state, "pre_render") end
end

local function apply_player(index, state, phase)
    if state.suspended then return end
    refresh_animation(index, state, phase)
    if not sample_fresh(state, globals.realtime()) then
        state.yaw, state.pick = nil, nil
    end
    local local_player = entity.get_local_player()
    if not local_player or not entity.is_alive(local_player) or not entity.is_alive(index) or state.yaw == nil then
        release_player(index)
        return
    end
    if not runtime.saved[index] then
        runtime.saved[index] = {
            force = plist.get(index, force_field),
            yaw = plist.get(index, yaw_field)
        }
    end
    if ui.get(keep_yaw) or runtime.applied[index] ~= state.yaw then
        plist.set(index, yaw_field, state.yaw)
        plist.set(index, force_field, true)
        runtime.applied[index] = state.yaw
    end
end

local function run_resolver(phase)
    if not ui.get(general) then return end
    for index, state in pairs(runtime.players) do apply_player(index, state, phase) end
end

client.set_event_callback("net_update_end", collect_players)
client.set_event_callback("run_command", function() run_resolver("run_command") end)
client.set_event_callback("pre_render", refresh_pending_animations)
local function reset_player(e)
    local index = client.userid_to_entindex(e.userid)
    if index > 0 then
        release_player(index)
        runtime.players[index] = nil
    end
end
client.set_event_callback("player_connect_full", reset_player)
client.set_event_callback("player_spawn", reset_player)
client.set_event_callback("player_disconnect", reset_player)

-- clantag
local applied_clantag
local function update_clantag()
    local local_player = entity.get_local_player()
    if ui.get(general) and not ui.get(off_clan) and local_player ~= nil and local_player > 0 then
        if applied_clantag ~= "TeamAlpha" then
            client.set_clan_tag("TeamAlpha")
            applied_clantag = "TeamAlpha"
        end
    elseif applied_clantag ~= nil then
        client.set_clan_tag("")
        applied_clantag = nil
    end
end

-- menu
local function update_ui()
    local enabled = ui.get(general)
    ui.set_visible(resolver_type, enabled)
    ui.set_visible(resolve_defensive, enabled)
    ui.set_visible(consolelog, enabled)
    ui.set_visible(console_filter, enabled)
    update_clantag()
end

local function settings_changed()
    reset_resolver()
    clear_shots()
    update_ui()
end

ui.set_callback(general, settings_changed)
ui.set_callback(resolver_type, settings_changed)
ui.set_callback(resolve_defensive, settings_changed)
ui.set_callback(off_clan, update_ui)
ui.set_callback(keep_yaw, settings_changed)
ui.set_callback(consolelog, clear_shots)
ui.set_callback(console_filter, function() set_console_filter(ui.get(console_filter)) end)
client.set_event_callback("post_config_load", function()
    settings_changed()
    set_console_filter(ui.get(console_filter))
end)
update_ui()
set_console_filter(ui.get(console_filter))

-- watermark
local water_time = globals.realtime()
local water_cache = {}
local frame_time, fps_time, fps_value = nil, 0, 0
local water_drag = {active = false, over = false, left = false, right = false, dirty = false}
local water_pos
local water_key = "teamsolver.watermark.pos"

do
    local pos = database.read(water_key)
    if pos then water_pos = pos end
end

local function save_water()
    if not water_drag.dirty then return end
    database.write(water_key, water_pos or false)
    water_drag.dirty = false
end

-- saved pos is screen relative
local function water_move(sw, sh, w, h)
    local home_x, home_y = math.floor((sw - w) * 0.5), sh - h - 20
    local x = water_pos and math.floor(water_pos.x * sw - w * 0.5 + 0.5) or home_x
    local y = water_pos and math.floor(water_pos.y * sh - h * 0.5 + 0.5) or home_y
    local max_x, max_y = sw - w - 8, sh - h - 8
    x, y = clamp(x, 8, max_x), clamp(y, 8, max_y)
    local left, right = client.key_state(0x01), client.key_state(0x02)
    local mx, my = ui.mouse_position()
    local menu_open = ui.is_menu_open()
    local over = false

    if menu_open then
        over = mx >= x and mx <= x + w and my >= y and my <= y + h
        local menu_x, menu_y = ui.menu_position()
        local menu_w, menu_h = ui.menu_size()
        if mx >= menu_x and mx <= menu_x + menu_w and my >= menu_y and my <= menu_y + menu_h then
            over = false
        end

        if over and right and not water_drag.right then
            water_pos, water_drag.active = nil, false
            water_drag.dirty = true
            x, y = home_x, home_y
            save_water()
        elseif over and left and not water_drag.left then
            water_drag.active = true
            water_drag.dx, water_drag.dy = mx - x, my - y
        end

        if water_drag.active and left then
            local old_x, old_y = x, y
            x, y = mx - water_drag.dx, my - water_drag.dy
            if math.abs(x - home_x) <= 10 then x = home_x end
            if math.abs(y - home_y) <= 8 then y = home_y end
            x = math.floor(clamp(x, 8, max_x) + 0.5)
            y = math.floor(clamp(y, 8, max_y) + 0.5)
            if x ~= old_x or y ~= old_y then
                water_pos = {x = (x + w * 0.5) / sw, y = (y + h * 0.5) / sh}
                water_drag.dirty = true
            end
        end
    end

    if water_drag.active and (not left or not menu_open) then
        water_drag.active = false
        save_water()
    end
    water_drag.over = menu_open and (over or water_drag.active)
    water_drag.left, water_drag.right = left, right

    if water_drag.active and x == home_x then
        renderer.line(math.floor(sw * 0.5), 8, math.floor(sw * 0.5), sh - 8,
            accent[1], accent[2], accent[3], 42)
    end
    return x, y
end

client.set_event_callback("setup_command", function(cmd)
    if not ui.get(off_water) and ui.is_menu_open() and water_drag.over then
        -- dragging no attack
        cmd.in_attack, cmd.in_attack2 = 0, 0
    end
    run_resolver("setup_command")
end)

-- smooth fps
local function water_fps(now)
    local dt = globals.absoluteframetime()
    if dt > 0 then
        local speed = 1 - math.exp(-dt * 5)
        frame_time = frame_time and frame_time + (dt - frame_time) * speed or dt
        if now >= fps_time then
            fps_value = math.min(9999, math.floor(1 / frame_time + 0.5))
            fps_time = now + 0.25
        end
    end
    return fps_value
end

-- bootstrap icons
local water_icons = {
    fps = [[<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" fill="#fff" viewBox="0 0 16 16"><path d="M8 4a.5.5 0 0 1 .5.5V6a.5.5 0 0 1-1 0V4.5A.5.5 0 0 1 8 4M3.732 5.732a.5.5 0 0 1 .707 0l.915.914a.5.5 0 1 1-.708.708l-.914-.915a.5.5 0 0 1 0-.707M2 10a.5.5 0 0 1 .5-.5h1.586a.5.5 0 0 1 0 1H2.5A.5.5 0 0 1 2 10m9.5 0a.5.5 0 0 1 .5-.5h1.5a.5.5 0 0 1 0 1H12a.5.5 0 0 1-.5-.5m.754-4.246a.39.39 0 0 0-.527-.02L7.547 9.31a.91.91 0 1 0 1.302 1.258l3.434-4.297a.39.39 0 0 0-.029-.518z"/><path fill-rule="evenodd" d="M0 10a8 8 0 1 1 15.547 2.661c-.442 1.253-1.845 1.602-2.932 1.25C11.309 13.488 9.475 13 8 13c-1.474 0-3.31.488-4.615.911-1.087.352-2.49.003-2.932-1.25A8 8 0 0 1 0 10m8-7a7 7 0 0 0-6.603 9.329c.203.575.923.876 1.68.63C4.397 12.533 6.358 12 8 12s3.604.532 4.923.96c.757.245 1.477-.056 1.68-.631A7 7 0 0 0 8 3"/></svg>]],
    ping = [[<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" fill="#fff" viewBox="0 0 16 16"><path d="M0 11.5a.5.5 0 0 1 .5-.5h2a.5.5 0 0 1 .5.5v2a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1-.5-.5zm4-3a.5.5 0 0 1 .5-.5h2a.5.5 0 0 1 .5.5v5a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1-.5-.5zm4-3a.5.5 0 0 1 .5-.5h2a.5.5 0 0 1 .5.5v8a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1-.5-.5zm4-3a.5.5 0 0 1 .5-.5h2a.5.5 0 0 1 .5.5v11a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1-.5-.5z"/></svg>]],
    clock = [[<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" fill="#fff" viewBox="0 0 16 16"><path d="M8 3.5a.5.5 0 0 0-1 0V9a.5.5 0 0 0 .252.434l3.5 2a.5.5 0 0 0 .496-.868L8 8.71z"/><path d="M8 16A8 8 0 1 0 8 0a8 8 0 0 0 0 16m7-8A7 7 0 1 1 1 8a7 7 0 0 1 14 0"/></svg>]]
}

local function water_icon(kind, x, y, fade)
    local id = water_cache[kind]
    if id == nil then
        id = renderer.load_svg(water_icons[kind], 24, 24) or false
        water_cache[kind] = id
    end
    if id then
        renderer.texture(id, x, y, 10, 10, accent[1], accent[2], accent[3], 220 * fade, "f")
    end
end

local function water_bg(x, y, w, h, brand_w, marks, fade)
    local key = string.format("bg:%d:%d:%d:", w, h, brand_w) .. table.concat(marks, ",")
    local id = water_cache[key]
    if id == nil then
        local svg = {
            string.format('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">', w + 2, h + 2, w + 2, h + 2),
            string.format('<rect y="2" width="%d" height="%d" rx="6" fill="#000" fill-opacity=".125"/>', w + 2, h),
            string.format('<rect x="1.5" y=".5" width="%d" height="%d" rx="4.5" fill="#0d0e11" fill-opacity=".94" stroke="#8cf582" stroke-opacity=".18"/>', w - 1, h - 1),
            string.format('<path d="M7 1H%dV%dH7Q2 %d 2 %dV6Q2 1 7 1Z" fill="#152216" fill-opacity=".58"/>', brand_w + 1, h - 1, h - 1, h - 6),
            string.format('<rect x="%.1f" y="5" width="1" height="%d" fill="#a3f7a0" fill-opacity=".55"/>', brand_w + 0.5, h - 10)
        }
        for i = 1, #marks do
            svg[#svg + 1] = string.format('<rect x="%.1f" y="9" width="1" height="%d" fill="#8cb489" fill-opacity=".16"/>', marks[i] + 0.5, h - 18)
        end
        svg[#svg + 1] = '</svg>'
        id = renderer.load_svg(table.concat(svg), w + 2, h + 2) or false
        water_cache[key] = id
    end
    if id then renderer.texture(id, x - 1, y, w + 2, h + 2, 255, 255, 255, 255 * fade, "f") end
end

local function water_text(x, y, h, text, flags, r, g, b, fade, width)
    local _, th = renderer.measure_text(flags, text)
    renderer.text(x, y + math.floor((h - th) * 0.5), r, g, b, 255 * fade, flags, width or 0, text)
end

local function water_stat(x, y, w, h, kind, value, unit, fade)
    local vw = renderer.measure_text("", value)
    local uw = unit ~= "" and renderer.measure_text("", unit) or 0
    local space = unit ~= "" and 4 or 0
    local start = x + math.floor((w - 10 - 6 - vw - space - uw) * 0.5)
    water_icon(kind, start, y + (h - 10) * 0.5, fade)
    water_text(start + 16, y, h, value, "", 234, 234, 234, fade)
    if unit ~= "" then
        water_text(start + 16 + vw + space, y, h, unit, "", 154, 164, 153, fade)
    end
end

local function draw_watermark()
    if ui.get(off_water) then
        water_drag.active, water_drag.over = false, false
        water_drag.left, water_drag.right = client.key_state(0x01), client.key_state(0x02)
        save_water()
        return
    end
    local sw, sh = client.screen_size()
    if sw < 100 or sh < 80 then return end
    local now = globals.realtime()
    local fps = tostring(water_fps(now))
    local fade = math.min(1, math.max(0, (now - water_time) * 4))
    if fade <= 0 then return end
    local hours, minutes = client.system_time()
    local clock = string.format("%02d:%02d", hours, minutes)
    local ping = tostring(math.floor(math.max(0, client.latency()) * 1000 + 0.5))
    local team_w = renderer.measure_text("b", "Team")
    local solver_w = renderer.measure_text("b", "Solver")
    local build_w = renderer.measure_text("-", "alpha")
    local brand_w = team_w + solver_w + build_w + 28
    local fps_w = renderer.measure_text("", "9999 fps") + 32
    local ping_w = math.max(renderer.measure_text("", "999 ms"), renderer.measure_text("", ping .. " ms")) + 32
    local clock_w = renderer.measure_text("", "00:00") + 32
    local height = 24
    local show_build, show_fps, show_ping, show_clock = true, true, true, true
    local total = brand_w + fps_w + ping_w + clock_w

    -- small screen hide extras
    if total > sw - 32 then total, show_clock = total - clock_w, false end
    if total > sw - 32 then
        total, brand_w, show_build = total - build_w - 8, brand_w - build_w - 8, false
    end
    if total > sw - 32 then total, show_ping = total - ping_w, false end
    if total > sw - 32 then total, show_fps = total - fps_w, false end
    if total > sw - 32 then total, brand_w = sw - 32, sw - 32 end

    local x, y = water_move(sw, sh, total, height)
    local left = x
    local marks = {}
    local edge = brand_w
    if show_fps then
        edge = edge + fps_w
        if show_ping or show_clock then marks[#marks + 1] = edge end
    end
    if show_ping then
        edge = edge + ping_w
        if show_clock then marks[#marks + 1] = edge end
    end
    water_bg(x, y, total, height, brand_w, marks, fade)

    local text_room = brand_w - 20
    water_text(x + 10, y, height, "Team", "b", accent[1], accent[2], accent[3], fade, math.min(team_w + 2, text_room))
    if text_room > team_w then
        water_text(x + 10 + team_w, y, height, "Solver", "b", 234, 234, 234, fade, text_room - team_w)
    end
    if show_build then
        water_text(x + 18 + team_w + solver_w, y, height, "alpha", "-", 135, 167, 132, fade)
    end
    x = x + brand_w
    if show_fps then
        water_stat(x, y, fps_w, height, "fps", fps, "fps", fade)
        x = x + fps_w
    end
    if show_ping then
        water_stat(x, y, ping_w, height, "ping", ping, "ms", fade)
        x = x + ping_w
    end
    if show_clock then water_stat(x, y, clock_w, height, "clock", clock, "", fade) end
    if water_drag.over then
        local hint = water_drag.active and "dragging" or "drag to move / RMB to reset"
        local hw, hh = renderer.measure_text("-", hint)
        local hint_y = y > hh + 10 and y - hh - 5 or y + height + 5
        local hint_x = clamp(left + math.floor((total - hw) * 0.5), 8, math.max(8, sw - hw - 8))
        water_text(hint_x, hint_y, hh, hint, "-", 153, 179, 150, fade, math.min(hw + 3, sw - hint_x - 8))
    end
end

client.set_event_callback("paint_ui", draw_watermark)
client.set_event_callback("paint", update_clantag)

-- console logs
local hitgroups = {
    [0] = "generic", "head", "chest", "stomach", "left arm", "right arm",
    "left leg", "right leg", "neck", "unknown", "gear"
}
local reason_text = {
    ["?"] = "Resolver(?)", resolver = "Resolver", spread = "Spread",
    ["prediction error"] = "Prediction error", death = "Death", unknown = "Unknown"
}
local log_colors = {
    hit = {112, 178, 245}, killed = {126, 229, 151},
    missed = {243, 104, 112}, died = {247, 223, 122}
}

-- strip name formatting
local function clean_text(value)
    return tostring(value or "unknown"):gsub("\a%x%x%x%x%x%x%x%x", ""):gsub("[%z\1-\31\127]", " ")
end

local function player_name(index)
    return clean_text(index and entity.get_player_name(index))
end

local function console_line(color, text, info)
    client.color_log(accent[1], accent[2], accent[3], "[TeamAlpha] \0")
    client.color_log(color[1], color[2], color[3], text .. (info and "\0" or ""))
    if info then client.color_log(152, 156, 168, info) end
end

local function shot_info(shot, chance)
    local bt, spread = "n/a", "n/a"
    if shot then
        if shot.bt then
            bt = string.format("%dt / %dms", shot.bt, math.floor(shot.bt * globals.tickinterval() * 1000 + 0.5))
        end
        if shot.spread then spread = string.format("%.3f", shot.spread) end
    end
    return string.format(" [ bt: %s // hc: %s // spread: %s ]", bt,
        chance and string.format("%.0f%%", chance) or "n/a", spread)
end

local function print_shot(e, hit, shot)
    local target = e.target or (shot and shot.target)
    local name = shot and target == shot.target and shot.name or player_name(target)
    local group = hitgroups[e.hitgroup or (shot and shot.hitgroup) or 0] or "body"
    local chance = e.hit_chance or (shot and shot.chance)
    if hit then
        local killed = e.health == 0
        local damage = math.floor(e.damage + 0.5)
        console_line(killed and log_colors.killed or log_colors.hit,
            string.format("%s %s in %s for %dhp", killed and "Killed" or "Hit", name, group, damage),
            shot_info(shot, chance))
    else
        local reason = reason_text[e.reason] or clean_text(e.reason or "Unknown")
        console_line(log_colors.missed,
            string.format("Missed %s in %s due to %s", name, group, reason), shot_info(shot, chance))
    end
end

client.set_event_callback("aim_fire", function(e)
    if not logs_on() then return end
    local now = globals.realtime()
    for id, shot in pairs(shots) do
        if now - shot.time > 8 then shots[id] = nil end
    end
    local queue = {}
    for i = 1, #shot_queue do
        if shots[shot_queue[i]] then queue[#queue + 1] = shot_queue[i] end
    end
    shot_queue = queue
    local ex, ey, ez = client.eye_position()
    local ax, ay, az = e.x, e.y, e.z
    local tick = e.tick
    -- bt at fire time
    shots[e.id] = {
        time = now, target = e.target, name = player_name(e.target), hitgroup = e.hitgroup,
        chance = e.hit_chance, bt = tick and math.max(0, globals.tickcount() - tick),
        eye = {x = ex, y = ey, z = ez},
        aim = {x = ax, y = ay, z = az}
    }
    shot_queue[#shot_queue + 1] = e.id
end)

client.set_event_callback("weapon_fire", function(e)
    if not logs_on() or client.userid_to_entindex(e.userid) ~= entity.get_local_player() then return end
    impact_shot = nil
    local now = globals.realtime()
    local window = math.min(3, math.max(0.5, client.latency() * 2 + 0.5))
    while #shot_queue > 0 do
        local id = table.remove(shot_queue, 1)
        local shot = shots[id]
        if shot and not shot.done and not shot.fired and now - shot.time <= window then
            shot.fired, shot.fire_time = true, now
            impact_shot = shot
            break
        end
    end
end)

client.set_event_callback("bullet_impact", function(e)
    if not logs_on() or client.userid_to_entindex(e.userid) ~= entity.get_local_player() then return end
    local shot = impact_shot
    if not shot or shot.spread or globals.realtime() - shot.fire_time > 0.25 then return end
    local ax, ay, az = shot.aim.x - shot.eye.x, shot.aim.y - shot.eye.y, shot.aim.z - shot.eye.z
    local bx, by, bz = e.x - shot.eye.x, e.y - shot.eye.y, e.z - shot.eye.z
    if ax * ax + ay * ay + az * az < 0.001 or bx * bx + by * by + bz * bz < 0.001 then return end
    local cx, cy, cz = ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
    shot.spread = math.deg(math.atan2(math.sqrt(cx * cx + cy * cy + cz * cz), ax * bx + ay * by + az * bz))
end)

local function log_shot(e, hit)
    if not logs_on() then return end
    local shot = shots[e.id]
    if shot and shot.done then return end
    if shot then shot.done = true end
    local pending = shots
    local result = {
        target = e.target, hitgroup = e.hitgroup, damage = e.damage,
        health = e.health, hit_chance = e.hit_chance, reason = e.reason
    }
    local function finish()
        if pending ~= shots or not logs_on() then return end
        print_shot(result, hit, shot)
        if shot then shots[e.id] = nil end
    end
    -- wait for impact
    if shot and shot.spread == nil then client.delay_call(0.1, finish) else finish() end
end

client.set_event_callback("aim_hit", function(e) log_shot(e, true) end)
client.set_event_callback("aim_miss", function(e) log_shot(e, false) end)

client.set_event_callback("player_hurt", function(e)
    if not logs_on() or client.userid_to_entindex(e.userid) ~= entity.get_local_player() then return end
    last_hurt = {attacker = e.attacker, damage = e.dmg_health, hitgroup = e.hitgroup, time = globals.realtime()}
end)

-- damage from last hurt
local function log_death(e)
    if not logs_on() or client.userid_to_entindex(e.userid) ~= entity.get_local_player() then return end
    local hurt = last_hurt
    last_hurt = nil
    if hurt and (hurt.attacker ~= e.attacker or globals.realtime() - hurt.time > 1) then hurt = nil end
    local group = e.headshot and "head" or hurt and hitgroups[hurt.hitgroup]
    local text = "Died to " .. player_name(client.userid_to_entindex(e.attacker))
    if group then text = text .. " in " .. group end
    if hurt and hurt.damage then text = text .. string.format(" for %dhp", hurt.damage) end
    console_line(log_colors.died, text)
end

-- trashtalk
local trashtalk_msg = {
    "web > teamsolver.lol",
    "tg > t.me/teamsolver",
    "1",
    "ez",
    "bot",
    "quit",
    "teamsolver best",
    "P1 AIM EZZZ",
    "XDDDDDDDDDD BRO QUIT NGA",
    "u dogshit",
    "bro delete this game",
    "even defensive cant save you",
    "walkbot",
    "fix iq",
    "fix cfg",
    "fix antiaim",
    "fix your life",
    "im raping your mother",
    "start bodyaiming me bot",
    "exploits cant save you",
    "uninstall and rethink",
    "got resolvered",
    "warmup is over right?",
    "i connected to community server, not a bot match"
}

client.set_event_callback("player_death", function(e)
    reset_player(e)
    if client.userid_to_entindex(e.userid) == entity.get_local_player() then restore_all() end
    log_death(e)
    if not ui.get(general) or ui.get(off_trash) then return end
    local local_player = entity.get_local_player()
    if local_player == nil or local_player == 0 then return end
    local victim = client.userid_to_entindex(e.userid)
    local attacker = client.userid_to_entindex(e.attacker)
    if victim > 0 and attacker == local_player and victim ~= local_player and entity.is_enemy(victim) then
        client.exec('say "' .. trashtalk_msg[client.random_int(1, #trashtalk_msg)] .. '"')
    end
end)

client.set_event_callback("round_start", function()
    reset_resolver()
    clear_shots()
end)
client.set_event_callback("level_init", function()
    reset_resolver()
    clear_shots()
    applied_clantag = nil
end)
client.set_event_callback("cs_game_disconnected", function()
    reset_resolver()
    clear_shots()
    if applied_clantag ~= nil then client.set_clan_tag("") end
    applied_clantag = nil
end)

client.set_event_callback("shutdown", function()
    restore_all()
    clear_shots()
    save_water()
    if applied_clantag ~= nil then client.set_clan_tag("") end
    applied_clantag = nil
    set_console_filter(false)
end)
