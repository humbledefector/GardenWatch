--[[
GardenWatch 0.2.1 Alpha
Standard Ashita v4 Lua addon; intended to run under VanaCore's Ashita compatibility layer.

Read-only features:
  * Scans Mog Safe and Mog Safe 2 for installed flowerpots.
  * Decodes plant, stage, timer, crystal fields, flags and strength.
  * Observes outgoing Mog House plant-check packet 0x0FD.
  * Displays an ImGui window inspired by VanaCore's dark / gold UI style.

It does NOT send, inject, block, modify, or automate any game packet or gardening action.

Commands:
  /gardenwatch              Toggle the GardenWatch window.
  /gardenwatch show         Show the window.
  /gardenwatch hide         Hide the window.
  /gardenwatch refresh      Refresh the window's data.
  /gardenwatch scan         Print a detailed diagnostic scan in chat.
  /gardenwatch help         Show command help.
]]

addon.name    = 'gardenwatch';
addon.author  = 'ChatGPT';
addon.version = '0.2.1-alpha';
addon.desc    = 'FFXI gardening companion and flowerpot tracker.';
addon.link    = '';

require 'common';

local bit      = require 'bit';
local chat     = require 'chat';
local imgui    = require 'imgui';
local settings = require 'settings';

local FLOWERPOT_ITEM_TYPE = 0x0C;
local VANA_EPOCH_OFFSET   = 1009810800;
local PLANT_CHECK_PACKET  = 0x00FD;
local MAX_HISTORY         = 60;

local plant_names = {
    [0] = 'None / empty',
    [1] = 'Fruit Seeds',
    [2] = 'Herb Seeds',
    [3] = 'Grain Seeds',
    [4] = 'Vegetable Seeds',
    [5] = 'Cactus Stems',
    [6] = 'Tree Cuttings',
    [7] = 'Tree Saplings',
    [8] = 'Wildgrass Seeds',
};

local stage_names = {
    [0]  = 'Empty',
    [1]  = 'Initial',
    [2]  = 'First Sprouts',
    [3]  = 'First Sprouts 2',
    [4]  = 'First Sprouts - Crystal',
    [5]  = 'Second Sprouts',
    [6]  = 'Second Sprouts 2',
    [7]  = 'Second Sprouts - Crystal',
    [8]  = 'Second Sprouts 3',
    [9]  = 'Third Sprouts',
    [10] = 'Mature Plant',
    [11] = 'Wilted',
};

-- FLOWERPOT_ELEMENT_TYPE from the server implementation.
local element_names = {
    [0] = 'None',
    [1] = 'Fire',
    [2] = 'Ice',
    [3] = 'Wind',
    [4] = 'Earth',
    [5] = 'Lightning',
    [6] = 'Water',
    [7] = 'Light',
    [8] = 'Dark',
};

local containers = {
    { id = 1, name = 'Mog Safe' },
    { id = 9, name = 'Mog Safe 2' },
};

local default_settings = T{
    auto_refresh = true,
    refresh_interval = 15,
    show_on_load = true,
    selected_container = 0, -- 0 = both, 1 = Safe, 9 = Safe 2
};

local gw = {
    settings = settings.load(default_settings),
    is_open = T{ true },
    pots = {},
    selected_key = nil,
    filter = T{ '' },
    observed_checks = {},
    check_history = {},
    last_scan_at = 0,
    last_scan_attempt = 0,
    scan_status = 'Waiting for first inventory scan',
    scan_error = nil,
    warned_packet_format = false,
    first_frame = true,
    active_tab = 'Garden',
};

local COLORS = {
    gold       = { 0.91, 0.71, 0.36, 1.00 },
    gold_light = { 1.00, 0.84, 0.53, 1.00 },
    text       = { 0.91, 0.92, 0.95, 1.00 },
    muted      = { 0.62, 0.65, 0.72, 1.00 },
    green      = { 0.63, 0.82, 0.42, 1.00 },
    blue       = { 0.48, 0.70, 0.94, 1.00 },
    amber      = { 0.94, 0.72, 0.30, 1.00 },
    red        = { 0.91, 0.39, 0.40, 1.00 },
    dark_text  = { 0.08, 0.09, 0.12, 1.00 },
};

local function say(message)
    print(chat.header(addon.name):append(chat.message(message)));
end

local function save_settings()
    settings.save();
end

local function container_name(container_id)
    if container_id == 1 then return 'Mog Safe'; end
    if container_id == 9 then return 'Mog Safe 2'; end
    return string.format('Container %d', container_id);
end

local function check_key(container_id, slot)
    return tostring(container_id) .. ':' .. tostring(slot);
end

local function read_u16_le(data, offset)
    if type(data) ~= 'string' or #data < (offset + 1) then return nil; end
    local b1, b2 = data:byte(offset, offset + 1);
    return b1 + (b2 * 256);
end

local function read_u32_le(data, offset)
    if type(data) ~= 'string' or #data < (offset + 3) then return nil; end
    local b1, b2, b3, b4 = data:byte(offset, offset + 3);
    return b1 + (b2 * 256) + (b3 * 65536) + (b4 * 16777216);
end

local function decode_flowerpot(extra)
    if type(extra) ~= 'string' or #extra < 20 then
        return nil, 'item extended data was missing or shorter than 20 bytes';
    end

    local step       = extra:byte(1);
    local flags      = extra:byte(2);
    local crystal1   = extra:byte(3);
    local crystal2   = extra:byte(4);
    local plant      = extra:byte(5);
    local state_byte = extra:byte(6);
    local planted    = read_u32_le(extra, 13);
    local next_step  = read_u32_le(extra, 17);

    if step == nil or flags == nil or plant == nil or state_byte == nil then
        return nil, 'could not read the flowerpot fields';
    end

    return {
        step = step,
        flags = flags,
        installed = math.floor(flags / 64) % 2 == 1,
        dried = math.floor(flags / 128) % 2 == 1,
        crystal1 = crystal1 or 0,
        crystal2 = crystal2 or 0,
        plant = plant,
        examined = state_byte % 2 == 1,
        strength = math.floor(state_byte / 2),
        time_planted = (planted and planted > 0) and (planted + VANA_EPOCH_OFFSET) or 0,
        time_next_step = (next_step and next_step > 0) and (next_step + VANA_EPOCH_OFFSET) or 0,
        raw_extra = extra,
    };
end

local function format_duration(seconds)
    if seconds == nil then return '--'; end
    if seconds <= 0 then return 'Due / awaiting update'; end
    local days = math.floor(seconds / 86400);
    seconds = seconds % 86400;
    local hours = math.floor(seconds / 3600);
    seconds = seconds % 3600;
    local minutes = math.floor(seconds / 60);
    if days > 0 then return string.format('%dd %02dh %02dm', days, hours, minutes); end
    if hours > 0 then return string.format('%dh %02dm', hours, minutes); end
    return string.format('%dm', minutes);
end

local function format_timestamp(timestamp, fmt)
    if timestamp == nil or timestamp <= 0 then return 'Not recorded'; end
    return os.date(fmt or '%b %d, %H:%M', timestamp);
end

local function to_hex(data)
    if type(data) ~= 'string' then return '(unavailable)'; end
    local bytes = {};
    for i = 1, math.min(#data, 28) do
        bytes[#bytes + 1] = string.format('%02X', data:byte(i));
    end
    return table.concat(bytes, ' ');
end

local function get_item_name(resource, item_id)
    if resource ~= nil and resource.Name ~= nil and resource.Name[1] ~= nil then
        return resource.Name[1];
    end
    return string.format('Unknown item #%d', item_id);
end

local function is_tree_plant(plant_id)
    return plant_id == 1 or plant_id == 5 or plant_id == 6 or plant_id == 7;
end

local function get_observed_check(container_id, slot, item_id, planted_timestamp)
    local observation = gw.observed_checks[check_key(container_id, slot)];
    if observation == nil or observation.item_id ~= item_id then return nil; end
    if observation.time_planted ~= nil and observation.time_planted ~= planted_timestamp then return nil; end
    return observation;
end

local function get_pot_status(pot)
    if pot.data == nil then return 'Decode error'; end
    local d = pot.data;
    if d.step == 0 or d.plant == 0 then return 'Empty'; end
    if d.step == 11 then return 'Wilted'; end
    if d.dried then return 'Dried'; end
    if d.step == 10 then return 'Ready to harvest'; end
    if d.step == 4 and is_tree_plant(d.plant) and d.crystal1 == 0 then return 'Crystal feed due'; end
    if d.step == 7 and d.crystal2 == 0 then return 'Crystal feed due'; end
    return 'Growing';
end

local function get_feed_description(pot, which)
    if pot.data == nil or pot.data.plant == 0 or pot.data.step == 0 or pot.data.step == 11 then
        return 'Not applicable';
    end

    local d = pot.data;
    if d.dried then return 'Unavailable (plant is dried)'; end
    if which == 1 then
        if not is_tree_plant(d.plant) then return 'Not used for this plant'; end
        if d.crystal1 > 0 then return (element_names[d.crystal1] or ('Element ' .. d.crystal1)) .. ' crystal fed'; end
        if d.step < 4 then return 'Upcoming at stage 4'; end
        if d.step == 4 then return 'AVAILABLE NOW'; end
        return 'Stage passed; no feed recorded';
    end

    if d.crystal2 > 0 then return (element_names[d.crystal2] or ('Element ' .. d.crystal2)) .. ' crystal fed'; end
    if d.step < 7 then return 'Upcoming at stage 7'; end
    if d.step == 7 then return 'AVAILABLE NOW'; end
    return 'Stage passed; no feed recorded';
end

local function make_pot(item, resource, container_id, slot)
    local data, decode_error = decode_flowerpot(item.Extra);
    local pot = {
        key = check_key(container_id, slot),
        container_id = container_id,
        container_name = container_name(container_id),
        slot = slot,
        item_id = item.Id,
        item_name = get_item_name(resource, item.Id),
        count = item.Count or 1,
        data = data,
        decode_error = decode_error,
    };
    if data ~= nil then
        pot.observation = get_observed_check(container_id, slot, item.Id, data.time_planted);
    end
    return pot;
end

local function sort_pots(pots)
    table.sort(pots, function(a, b)
        if a.container_id ~= b.container_id then return a.container_id < b.container_id; end
        return a.slot < b.slot;
    end);
end

local function scan_gardening_pots(log_details)
    gw.last_scan_attempt = os.time();
    local memory = AshitaCore:GetMemoryManager();
    if memory == nil then
        gw.scan_error = 'Ashita memory manager is not available yet.';
        gw.scan_status = gw.scan_error;
        return false;
    end
    local inventory = memory:GetInventory();
    if inventory == nil then
        gw.scan_error = 'Inventory interface is not available yet.';
        gw.scan_status = gw.scan_error;
        return false;
    end
    local resources = AshitaCore:GetResourceManager();
    if resources == nil then
        gw.scan_error = 'Resource manager is not available.';
        gw.scan_status = gw.scan_error;
        return false;
    end

    local found_pots = {};
    local scanned_slots = 0;
    local per_container = {};

    for _, container in ipairs(containers) do
        local max_slots = inventory:GetContainerCountMax(container.id) or 0;
        local count = 0;
        for slot = 0, max_slots - 1 do
            scanned_slots = scanned_slots + 1;
            local item = inventory:GetContainerItem(container.id, slot);
            if item ~= nil and item.Id ~= nil and item.Id > 0 and item.Count ~= nil and item.Count > 0 then
                local resource = resources:GetItemById(item.Id);
                if resource ~= nil and resource.Type == FLOWERPOT_ITEM_TYPE then
                    local pot = make_pot(item, resource, container.id, slot);
                    found_pots[#found_pots + 1] = pot;
                    count = count + 1;
                end
            end
        end
        per_container[container.id] = { max = max_slots, found = count };
    end

    sort_pots(found_pots);
    gw.pots = found_pots;
    gw.last_scan_at = os.time();
    gw.scan_error = nil;
    gw.scan_status = string.format('Found %d flowerpot(s) across %d scanned slots', #found_pots, scanned_slots);

    if gw.selected_key == nil then
        if #gw.pots > 0 then gw.selected_key = gw.pots[1].key; end
    else
        local still_exists = false;
        for _, pot in ipairs(gw.pots) do
            if pot.key == gw.selected_key then still_exists = true; break; end
        end
        if not still_exists and #gw.pots > 0 then gw.selected_key = gw.pots[1].key; end
    end

    if log_details then
        say('------------------------------------------------------------');
        say('Scanning Mog Safe and Mog Safe 2 for flowerpots...');
        for _, container in ipairs(containers) do
            say(string.format('%s: found %d flowerpot(s) in %d slots.', container.name,
                per_container[container.id].found, per_container[container.id].max));
        end
        for index, pot in ipairs(gw.pots) do
            say(string.format('#%d %s | item ID %d | %s slot %d', index, pot.item_name, pot.item_id, pot.container_name, pot.slot));
            if pot.data == nil then
                say('    Could not decode: ' .. tostring(pot.decode_error));
            else
                local d = pot.data;
                say(string.format('    Plant: %s | Stage: %s (%d)', plant_names[d.plant] or ('Unknown ' .. d.plant), stage_names[d.step] or ('Unknown ' .. d.step), d.step));
                say(string.format('    Installed: %s | Dried: %s | Examined bit: %s | Strength: %d', tostring(d.installed), tostring(d.dried), tostring(d.examined), d.strength));
                say('    First crystal field: ' .. (element_names[d.crystal1] or tostring(d.crystal1)) .. ' | Second crystal field: ' .. (element_names[d.crystal2] or tostring(d.crystal2)));
                local observation = get_observed_check(pot.container_id, pot.slot, pot.item_id, d.time_planted);
                say(observation and ('    GardenWatch check request seen: YES at ' .. os.date('%H:%M:%S', observation.checked_at)) or '    GardenWatch check request seen: not seen this session');
                if d.step == 11 then
                    say('    Next stage: no growth timer (wilted)');
                elseif d.step == 10 then
                    say('    Next stage: mature plant');
                elseif d.time_next_step > 0 then
                    say('    Next stage: ' .. format_duration(d.time_next_step - os.time()));
                    say('    Next-stage timestamp: ' .. format_timestamp(d.time_next_step, '%Y-%m-%d %H:%M:%S') .. ' local time');
                else
                    say('    Next-stage timestamp: not recorded');
                end
                say('    Planted timestamp: ' .. format_timestamp(d.time_planted, '%Y-%m-%d %H:%M:%S') .. ' local time');
                say('    Raw Extra: ' .. to_hex(d.raw_extra));
            end
        end
        say(gw.scan_status .. '.');
        say('GardenWatch is read-only; crystal feeding and Moogle checks remain manual.');
        say('------------------------------------------------------------');
    end

    return true;
end

-- Observe only: packet 0x0FD is the client's Moogle plant-check request.
-- The request is allowed through unchanged; GardenWatch records it for this session.
local function on_packet_out(e)
    if e.id ~= PLANT_CHECK_PACKET then return; end
    local packet = e.data;
    if type(packet) ~= 'string' or #packet < 8 then
        if not gw.warned_packet_format then
            gw.warned_packet_format = true;
            say('Plant-check packet seen, but its format was unexpected; check tracking is unavailable.');
        end
        return;
    end

    local item_id = read_u16_le(packet, 5);
    local slot = packet:byte(7);
    local container_id = packet:byte(8);
    if item_id == nil or slot == nil or (container_id ~= 1 and container_id ~= 9) then return; end

    local resource = AshitaCore:GetResourceManager():GetItemById(item_id);
    if resource == nil or resource.Type ~= FLOWERPOT_ITEM_TYPE then return; end

    local planted_timestamp = nil;
    local memory = AshitaCore:GetMemoryManager();
    local inventory = memory ~= nil and memory:GetInventory() or nil;
    if inventory ~= nil then
        local item = inventory:GetContainerItem(container_id, slot);
        if item ~= nil and item.Id == item_id then
            local data = decode_flowerpot(item.Extra);
            if data ~= nil then planted_timestamp = data.time_planted; end
        end
    end

    local now = os.time();
    local observation = {
        item_id = item_id,
        time_planted = planted_timestamp,
        checked_at = now,
        container_id = container_id,
        slot = slot,
        item_name = get_item_name(resource, item_id),
    };
    gw.observed_checks[check_key(container_id, slot)] = observation;
    table.insert(gw.check_history, 1, observation);
    while #gw.check_history > MAX_HISTORY do table.remove(gw.check_history); end

    say(string.format('Moogle plant-check request seen: %s | %s slot %d | item ID %d | %s',
        observation.item_name, container_name(container_id), slot, item_id, os.date('%H:%M:%S', now)));
end

local function get_selected_pot()
    if gw.selected_key == nil then return nil; end
    for _, pot in ipairs(gw.pots) do
        if pot.key == gw.selected_key then
            pot.observation = pot.data and get_observed_check(pot.container_id, pot.slot, pot.item_id, pot.data.time_planted) or nil;
            return pot;
        end
    end
    return nil;
end

local function visible_pots()
    local out = {};
    local query = (gw.filter[1] or ''):lower();
    local selected_container = gw.settings.selected_container or 0;
    for _, pot in ipairs(gw.pots) do
        local container_ok = selected_container == 0 or pot.container_id == selected_container;
        local haystack = (pot.item_name .. ' ' .. (pot.data and (plant_names[pot.data.plant] or '') or '') .. ' ' .. pot.container_name .. ' ' .. tostring(pot.slot)):lower();
        if container_ok and (query == '' or haystack:find(query, 1, true) ~= nil) then
            out[#out + 1] = pot;
        end
    end
    return out;
end

local function get_counts()
    local counts = { total = #gw.pots, growing = 0, due = 0, mature = 0, wilted = 0, empty = 0, dried = 0, checked = 0 };
    for _, pot in ipairs(gw.pots) do
        local status = get_pot_status(pot);
        if status == 'Growing' then counts.growing = counts.growing + 1;
        elseif status == 'Crystal feed due' then counts.due = counts.due + 1;
        elseif status == 'Ready to harvest' then counts.mature = counts.mature + 1;
        elseif status == 'Wilted' then counts.wilted = counts.wilted + 1;
        elseif status == 'Empty' then counts.empty = counts.empty + 1;
        elseif status == 'Dried' then counts.dried = counts.dried + 1; end
        if pot.data ~= nil and get_observed_check(pot.container_id, pot.slot, pot.item_id, pot.data.time_planted) ~= nil then
            counts.checked = counts.checked + 1;
        end
    end
    return counts;
end

local function status_color(status)
    if status == 'Wilted' or status == 'Decode error' then return COLORS.red; end
    if status == 'Crystal feed due' or status == 'Ready to harvest' then return COLORS.amber; end
    if status == 'Empty' then return COLORS.muted; end
    if status == 'Dried' then return COLORS.red; end
    return COLORS.green;
end

local function text_colored(color, text)
    imgui.TextColored(color, tostring(text));
end

local function push_theme()
    -- VanaCore-inspired charcoal / gold palette, built with the standard Ashita ImGui API.
    imgui.PushStyleColor(ImGuiCol_Text, COLORS.text);
    imgui.PushStyleColor(ImGuiCol_TextDisabled, COLORS.muted);
    imgui.PushStyleColor(ImGuiCol_WindowBg, { 0.055, 0.060, 0.078, 0.98 });
    imgui.PushStyleColor(ImGuiCol_ChildBg, { 0.075, 0.080, 0.100, 0.88 });
    imgui.PushStyleColor(ImGuiCol_Border, { 0.55, 0.40, 0.20, 0.80 });
    imgui.PushStyleColor(ImGuiCol_TitleBg, { 0.045, 0.048, 0.063, 1.00 });
    imgui.PushStyleColor(ImGuiCol_TitleBgActive, { 0.085, 0.075, 0.055, 1.00 });
    imgui.PushStyleColor(ImGuiCol_Header, { 0.22, 0.18, 0.11, 0.85 });
    imgui.PushStyleColor(ImGuiCol_HeaderHovered, { 0.40, 0.29, 0.12, 0.90 });
    imgui.PushStyleColor(ImGuiCol_HeaderActive, { 0.52, 0.36, 0.13, 1.00 });
    imgui.PushStyleColor(ImGuiCol_Button, { 0.15, 0.15, 0.17, 1.00 });
    imgui.PushStyleColor(ImGuiCol_ButtonHovered, { 0.32, 0.25, 0.13, 1.00 });
    imgui.PushStyleColor(ImGuiCol_ButtonActive, { 0.46, 0.33, 0.14, 1.00 });
    imgui.PushStyleColor(ImGuiCol_Separator, { 0.45, 0.34, 0.18, 0.70 });
    imgui.PushStyleColor(ImGuiCol_TableHeaderBg, { 0.13, 0.12, 0.11, 1.00 });
    imgui.PushStyleColor(ImGuiCol_TableRowBg, { 0.08, 0.085, 0.10, 0.55 });
    imgui.PushStyleColor(ImGuiCol_TableRowBgAlt, { 0.12, 0.125, 0.145, 0.55 });
    imgui.PushStyleColor(ImGuiCol_Tab, { 0.12, 0.12, 0.14, 1.00 });
    imgui.PushStyleColor(ImGuiCol_TabHovered, { 0.35, 0.26, 0.12, 1.00 });
    imgui.PushStyleColor(ImGuiCol_TabActive, { 0.29, 0.22, 0.12, 1.00 });
    imgui.PushStyleVar(ImGuiStyleVar_WindowRounding, 9.0);
    imgui.PushStyleVar(ImGuiStyleVar_ChildRounding, 7.0);
    imgui.PushStyleVar(ImGuiStyleVar_FrameRounding, 5.0);
    imgui.PushStyleVar(ImGuiStyleVar_WindowBorderSize, 1.0);
    imgui.PushStyleVar(ImGuiStyleVar_FrameBorderSize, 0.0);
end

local function pop_theme()
    imgui.PopStyleVar(5);
    imgui.PopStyleColor(20);
end

local function draw_pot_table()
    local pots = visible_pots();
    imgui.TextColored(COLORS.gold, 'FLOWERPOT INVENTORY');
    imgui.SameLine();
    imgui.TextDisabled(string.format('%d pot(s)', #pots));

    -- Let the pot list use the space left in its panel instead of a fixed-height box.
    local _, remaining_height = imgui.GetContentRegionAvail();
    local table_height = math.max(120, remaining_height - 30);
    if imgui.BeginTable('##gardenwatch_pot_table', 7,
        bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersOuter, ImGuiTableFlags_BordersInnerV,
            ImGuiTableFlags_BordersInnerH, ImGuiTableFlags_ScrollY, ImGuiTableFlags_SizingStretchProp), { 0, table_height }) then
        imgui.TableSetupColumn('Slot', ImGuiTableColumnFlags_WidthFixed, 42.0, 0);
        imgui.TableSetupColumn('Flowerpot', ImGuiTableColumnFlags_WidthStretch, 1.25, 0);
        imgui.TableSetupColumn('Plant', ImGuiTableColumnFlags_WidthStretch, 1.15, 0);
        imgui.TableSetupColumn('Stage', ImGuiTableColumnFlags_WidthStretch, 1.00, 0);
        imgui.TableSetupColumn('Next Stage', ImGuiTableColumnFlags_WidthFixed, 92.0, 0);
        imgui.TableSetupColumn('Status', ImGuiTableColumnFlags_WidthFixed, 112.0, 0);
        imgui.TableSetupColumn('Check', ImGuiTableColumnFlags_WidthFixed, 62.0, 0);
        imgui.TableSetupScrollFreeze(0, 1);
        imgui.TableHeadersRow();

        for index, pot in ipairs(pots) do
            local d = pot.data;
            local selected = pot.key == gw.selected_key;
            imgui.PushID(index);
            imgui.TableNextRow();
            imgui.TableSetColumnIndex(0);
            if imgui.Selectable(string.format('%02d##pot', pot.slot), selected,
                bit.bor(ImGuiSelectableFlags_SpanAllColumns, ImGuiSelectableFlags_AllowOverlap), { 0, 0 }) then
                gw.selected_key = pot.key;
            end
            imgui.TableSetColumnIndex(1);
            imgui.Text(pot.item_name);
            imgui.TableSetColumnIndex(2);
            imgui.Text(d and (plant_names[d.plant] or ('Unknown ' .. d.plant)) or 'Decode error');
            imgui.TableSetColumnIndex(3);
            imgui.Text(d and (stage_names[d.step] or ('Unknown ' .. d.step)) or '--');
            imgui.TableSetColumnIndex(4);
            if d ~= nil and d.step ~= 10 and d.step ~= 11 and d.step ~= 0 and d.time_next_step > 0 then
                imgui.Text(format_duration(d.time_next_step - os.time()));
            else
                imgui.TextDisabled('--');
            end
            imgui.TableSetColumnIndex(5);
            local status = get_pot_status(pot);
            text_colored(status_color(status), status);
            imgui.TableSetColumnIndex(6);
            if pot.observation ~= nil or (d ~= nil and get_observed_check(pot.container_id, pot.slot, pot.item_id, d.time_planted) ~= nil) then
                text_colored(COLORS.blue, 'Seen');
            else
                imgui.TextDisabled('--');
            end
            imgui.PopID();
        end
        imgui.EndTable();
    else
        imgui.TextDisabled('No pots to display. Check Mog Safe and Mog Safe 2.');
    end
end

local function draw_feed_line(label, description)
    imgui.TextColored(COLORS.gold, label);
    imgui.SameLine();
    if description == 'AVAILABLE NOW' then
        text_colored(COLORS.amber, description);
    elseif description:find('fed', 1, true) ~= nil then
        text_colored(COLORS.green, description);
    else
        imgui.Text(description);
    end
end

local function draw_detail_row(label, value, color)
    imgui.TableNextRow();
    imgui.TableSetColumnIndex(0);
    imgui.TextDisabled(label);
    imgui.TableSetColumnIndex(1);
    if color ~= nil then
        text_colored(color, value);
    else
        imgui.TextWrapped(tostring(value));
    end
end

local function draw_selected_detail()
    local pot = get_selected_pot();
    imgui.TextColored(COLORS.gold, 'SELECTED FLOWERPOT');
    imgui.Separator();
    if pot == nil then
        imgui.TextDisabled('Select a flowerpot from the list.');
        return;
    end

    local d = pot.data;
    imgui.Text(pot.item_name);
    imgui.TextWrapped(string.format('%s · Slot %d · Item ID %d', pot.container_name, pot.slot, pot.item_id));
    imgui.Separator();
    if d == nil then
        text_colored(COLORS.red, 'Flowerpot data could not be decoded.');
        imgui.TextWrapped(pot.decode_error or 'Unknown decoder error');
        return;
    end

    -- A real two-column table keeps labels and values aligned at every window width.
    if imgui.BeginTable('##gw_selected_detail_fields', 2,
        bit.bor(ImGuiTableFlags_SizingStretchProp, ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersInnerH), { 0, 0 }) then
        imgui.TableSetupColumn('Property', ImGuiTableColumnFlags_WidthStretch, 0.45, 0);
        imgui.TableSetupColumn('Value', ImGuiTableColumnFlags_WidthStretch, 0.55, 0);

        draw_detail_row('Plant', plant_names[d.plant] or ('Unknown plant ' .. d.plant));
        draw_detail_row('Growth stage', string.format('%s (%d)', stage_names[d.step] or ('Unknown ' .. d.step), d.step));
        draw_detail_row('Status', get_pot_status(pot), status_color(get_pot_status(pot)));

        local next_stage;
        if d.step == 11 then
            next_stage = 'No growth timer';
        elseif d.step == 10 then
            next_stage = 'Mature / harvestable';
        elseif d.step == 0 or d.time_next_step <= 0 then
            next_stage = 'Not recorded';
        else
            next_stage = format_duration(d.time_next_step - os.time());
        end
        draw_detail_row('Time to next stage', next_stage, d.step == 10 and COLORS.green or nil);
        draw_detail_row('Planted', format_timestamp(d.time_planted));
        draw_detail_row('Strength', tostring(d.strength));
        draw_detail_row('Installed / dried', string.format('%s / %s', tostring(d.installed), tostring(d.dried)));
        draw_detail_row('Extra examined', tostring(d.examined));

        local observation = get_observed_check(pot.container_id, pot.slot, pot.item_id, d.time_planted);
        local check_text = observation ~= nil and os.date('%H:%M:%S', observation.checked_at) or 'Not observed';
        draw_detail_row('Check this session', check_text, observation ~= nil and COLORS.blue or nil);
        imgui.EndTable();
    end

    imgui.Separator();
    imgui.TextColored(COLORS.gold, 'CRYSTAL FEEDING');
    draw_feed_line('First feed · Stage 4', get_feed_description(pot, 1));
    draw_feed_line('Second feed · Stage 7', get_feed_description(pot, 2));
    imgui.TextWrapped('GardenWatch observes crystal data only; feeding remains manual.');

    if imgui.TreeNode('Raw flowerpot data') then
        imgui.TextWrapped(to_hex(d.raw_extra));
        imgui.TreePop();
    end
end

local function draw_garden_tab()
    local counts = get_counts();
    -- The split view tracks the tab's live available size, so both panels grow/shrink with the main window.
    local available_width, available_height = imgui.GetContentRegionAvail();
    if imgui.BeginTable('##gardenwatch_split', 2, ImGuiTableFlags_SizingStretchProp,
        { available_width, available_height }) then
        imgui.TableSetupColumn('Pots', ImGuiTableColumnFlags_WidthStretch, 0.64, 0);
        imgui.TableSetupColumn('Details', ImGuiTableColumnFlags_WidthStretch, 0.36, 0);
        imgui.TableNextRow();
        imgui.TableSetColumnIndex(0);
        if imgui.BeginChild('##gw_left_panel', { 0, 0 }, ImGuiChildFlags_Borders) then
            if imgui.Button(gw.settings.selected_container == 0 and '[ All pots ]' or 'All pots') then
                gw.settings.selected_container = 0; save_settings();
            end
            imgui.SameLine();
            if imgui.Button(gw.settings.selected_container == 1 and '[ Mog Safe ]' or 'Mog Safe') then
                gw.settings.selected_container = 1; save_settings();
            end
            imgui.SameLine();
            if imgui.Button(gw.settings.selected_container == 9 and '[ Safe 2 ]' or 'Mog Safe 2') then
                gw.settings.selected_container = 9; save_settings();
            end
            imgui.SameLine();
            if imgui.Button('Refresh') then
                if scan_gardening_pots(false) then say(gw.scan_status .. '.'); end
            end
            imgui.SetNextItemWidth(-1);
            imgui.InputText('##gw_filter', gw.filter, 80);
            draw_pot_table();
            imgui.Separator();
            imgui.TextDisabled(gw.scan_status);
        end
        imgui.EndChild();

        imgui.TableSetColumnIndex(1);
        if imgui.BeginChild('##gw_right_panel', { 0, 0 }, ImGuiChildFlags_Borders) then
            imgui.TextColored(COLORS.gold, 'GARDEN OVERVIEW');
            imgui.Separator();
            imgui.Text('Total pots'); imgui.SameLine(); imgui.Text(tostring(counts.total));
            imgui.Text('Growing'); imgui.SameLine(); text_colored(COLORS.green, counts.growing);
            imgui.Text('Crystal feed due'); imgui.SameLine(); text_colored(COLORS.amber, counts.due);
            imgui.Text('Ready to harvest'); imgui.SameLine(); imgui.Text(tostring(counts.mature));
            imgui.Text('Wilted'); imgui.SameLine(); text_colored(COLORS.red, counts.wilted);
            imgui.Text('Dried'); imgui.SameLine(); imgui.Text(tostring(counts.dried));
            imgui.Text('Empty'); imgui.SameLine(); imgui.Text(tostring(counts.empty));
            imgui.Text('Checked this session'); imgui.SameLine(); text_colored(COLORS.blue, counts.checked);
            imgui.Separator();
            draw_selected_detail();
        end
        imgui.EndChild();
        imgui.EndTable();
    end
end

local function draw_overview_tab()
    local counts = get_counts();
    imgui.TextColored(COLORS.gold, 'GARDEN OVERVIEW');
    imgui.Separator();
    imgui.Text(string.format('Pots detected: %d', counts.total));
    imgui.Text(string.format('Growing: %d', counts.growing));
    imgui.Text(string.format('Crystal feed currently due: %d', counts.due));
    imgui.Text(string.format('Ready to harvest: %d', counts.mature));
    imgui.Text(string.format('Wilted: %d', counts.wilted));
    imgui.Text(string.format('Dried: %d', counts.dried));
    imgui.Text(string.format('Empty: %d', counts.empty));
    imgui.Text(string.format('Moogle checks observed this session: %d', counts.checked));
    imgui.Separator();
    imgui.TextDisabled(string.format('Last inventory scan: %s', gw.last_scan_at > 0 and os.date('%Y-%m-%d %H:%M:%S', gw.last_scan_at) or 'Not yet scanned'));
    imgui.TextDisabled('Countdowns use the local system clock and decoded flowerpot timestamps.');
end

local function draw_history_tab()
    imgui.TextColored(COLORS.gold, 'MOOGLE CHECK HISTORY');
    imgui.TextDisabled('Requests observed during this addon session only. History clears when GardenWatch unloads.');
    imgui.Separator();
    if #gw.check_history == 0 then
        imgui.TextDisabled('No plant-check requests observed this session yet.');
        return;
    end
    if imgui.BeginTable('##gw_history', 4,
        bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_BordersOuter, ImGuiTableFlags_BordersInnerV, ImGuiTableFlags_ScrollY), { 0, 430 }) then
        imgui.TableSetupColumn('Time', ImGuiTableColumnFlags_WidthFixed, 100, 0);
        imgui.TableSetupColumn('Flowerpot', ImGuiTableColumnFlags_WidthStretch, 1, 0);
        imgui.TableSetupColumn('Container', ImGuiTableColumnFlags_WidthStretch, 1, 0);
        imgui.TableSetupColumn('Slot', ImGuiTableColumnFlags_WidthFixed, 55, 0);
        imgui.TableHeadersRow();
        for i, entry in ipairs(gw.check_history) do
            imgui.PushID(i);
            imgui.TableNextRow();
            imgui.TableSetColumnIndex(0); imgui.Text(os.date('%H:%M:%S', entry.checked_at));
            imgui.TableSetColumnIndex(1); imgui.Text(entry.item_name);
            imgui.TableSetColumnIndex(2); imgui.Text(container_name(entry.container_id));
            imgui.TableSetColumnIndex(3); imgui.Text(tostring(entry.slot));
            imgui.PopID();
        end
        imgui.EndTable();
    end
end

local function draw_settings_tab()
    imgui.TextColored(COLORS.gold, 'GARDENWATCH SETTINGS');
    imgui.Separator();
    local auto_refresh = T{ gw.settings.auto_refresh };
    if imgui.Checkbox('Automatically refresh flowerpot data', auto_refresh) then
        gw.settings.auto_refresh = auto_refresh[1]; save_settings();
    end
    local refresh_interval = T{ gw.settings.refresh_interval };
    if imgui.SliderInt('Refresh interval (seconds)', refresh_interval, 5, 60) then
        gw.settings.refresh_interval = refresh_interval[1]; save_settings();
    end
    local show_on_load = T{ gw.settings.show_on_load };
    if imgui.Checkbox('Open GardenWatch when the addon loads', show_on_load) then
        gw.settings.show_on_load = show_on_load[1]; save_settings();
    end
    imgui.Separator();
    if imgui.Button('Refresh inventory now') then
        if scan_gardening_pots(false) then say(gw.scan_status .. '.'); end
    end
    imgui.SameLine();
    if imgui.Button('Print diagnostic scan to chat') then scan_gardening_pots(true); end
    imgui.Separator();
    imgui.TextWrapped('GardenWatch is read-only. It scans Mog Safe and Mog Safe 2, displays decoded gardening information, and observes your outgoing Moogle plant-check requests. It does not feed crystals, check pots, harvest plants, or send game actions.');
end

local function draw_about_tab()
    imgui.Spacing();
    imgui.TextColored(COLORS.gold_light, 'GARDENWATCH');
    imgui.Text('FFXI Gardening Companion');
    imgui.Separator();
    imgui.TextColored(COLORS.gold, 'Made by ChatGPT, Inspired by Elias and Nana');
    imgui.Spacing();
    imgui.Text('Version 0.2.1 Alpha');
    imgui.Text('Made for the CatsEyeXI community.');
    imgui.Spacing();
    imgui.TextDisabled('Standard Ashita v4 addon · VanaCore compatible');
    imgui.TextDisabled('This is an early test build. Please report display errors, missing pots, or incorrect readings.');
end

local function draw_window()
    if not gw.is_open[1] then return; end

    push_theme();
    imgui.SetNextWindowSize({ 1120, 720 }, ImGuiCond_FirstUseEver);
    imgui.SetNextWindowSizeConstraints({ 860, 520 }, { FLT_MAX, FLT_MAX });
    if imgui.Begin('GardenWatch  |  FFXI Gardening Companion', gw.is_open) then
        imgui.TextColored(COLORS.gold_light, 'GARDENWATCH');
        imgui.SameLine();
        imgui.TextDisabled(' · CatsEyeXI · Made by ChatGPT, Inspired by Elias and Nana');
        imgui.SameLine();
        if imgui.Button('Refresh##top') then
            if scan_gardening_pots(false) then say(gw.scan_status .. '.'); end
        end
        imgui.Separator();

        if imgui.BeginTabBar('##gardenwatch_tabs', ImGuiTabBarFlags_NoCloseWithMiddleMouseButton) then
            if imgui.BeginTabItem('Garden') then
                draw_garden_tab();
                imgui.EndTabItem();
            end
            if imgui.BeginTabItem('Overview') then
                draw_overview_tab();
                imgui.EndTabItem();
            end
            if imgui.BeginTabItem('History') then
                draw_history_tab();
                imgui.EndTabItem();
            end
            if imgui.BeginTabItem('Settings') then
                draw_settings_tab();
                imgui.EndTabItem();
            end
            if imgui.BeginTabItem('About') then
                draw_about_tab();
                imgui.EndTabItem();
            end
            imgui.EndTabBar();
        end
        imgui.Separator();
        if gw.scan_error ~= nil then
            text_colored(COLORS.red, 'Scan issue: ' .. gw.scan_error);
        else
            imgui.TextDisabled(gw.scan_status .. ' · Last scan: ' .. (gw.last_scan_at > 0 and os.date('%H:%M:%S', gw.last_scan_at) or 'pending'));
        end
    end
    imgui.End();
    pop_theme();
end

local function maybe_auto_scan()
    local now = os.time();
    if gw.first_frame then
        gw.first_frame = false;
        scan_gardening_pots(false);
        return;
    end
    if gw.last_scan_at == 0 then
        if (now - gw.last_scan_attempt) >= 2 then scan_gardening_pots(false); end
        return;
    end
    if gw.settings.auto_refresh and (now - gw.last_scan_at) >= math.max(5, tonumber(gw.settings.refresh_interval) or 15) then
        scan_gardening_pots(false);
    end
end

local function print_help()
    say('GardenWatch Alpha commands:');
    say('/gardenwatch - toggle the GardenWatch window.');
    say('/gardenwatch show | hide - show or hide the window.');
    say('/gardenwatch refresh - refresh data quietly.');
    say('/gardenwatch scan - print a detailed diagnostic scan.');
    say('/gardenwatch help - show this help.');
    say('Read-only: packet 0x0FD is observed, never changed or blocked.');
end

settings.register('settings', 'gardenwatch_settings_update', function (s)
    if s ~= nil then gw.settings = s; end
end);

ashita.events.register('load', 'gardenwatch_load_cb', function ()
    gw.is_open[1] = gw.settings.show_on_load ~= false;
    say('GardenWatch v' .. addon.version .. ' loaded. Type /gardenwatch to toggle the window.');
    say('Read-only inventory scanner and plant-check observer active.');
end);

ashita.events.register('unload', 'gardenwatch_unload_cb', function ()
    gw.observed_checks = {};
    gw.check_history = {};
    settings.save();
end);

ashita.events.register('packet_out', 'gardenwatch_packet_out_cb', on_packet_out);

ashita.events.register('command', 'gardenwatch_command_cb', function (e)
    local args = e.command:args();
    if #args == 0 or args[1]:lower() ~= '/gardenwatch' then return; end
    e.blocked = true;

    local action = args[2] ~= nil and args[2]:lower() or 'toggle';
    if action == 'help' then
        print_help();
    elseif action == 'show' or action == 'open' then
        gw.is_open[1] = true;
    elseif action == 'hide' or action == 'close' then
        gw.is_open[1] = false;
    elseif action == 'toggle' then
        gw.is_open[1] = not gw.is_open[1];
    elseif action == 'scan' then
        scan_gardening_pots(true);
    elseif action == 'refresh' then
        if scan_gardening_pots(false) then say(gw.scan_status .. '.'); end
    else
        print_help();
    end
end);

ashita.events.register('d3d_present', 'gardenwatch_present_cb', function ()
    maybe_auto_scan();
    draw_window();
end);
