local addon = ...
local db, panel, alert
local events = CreateFrame("Frame")
local mode, lastHK, lastContext, deathSerial
local lastHonor
local HONOR_CURRENCY = 1792
local refresh, startMatch, addBgLive
local PvP = C_PvP or {}
local COMPLETE = Enum and Enum.PvPMatchState and Enum.PvPMatchState.Complete or 5
local statKeys = { "kills", "deaths", "hk", "honor", "seconds", "streak", "best", "wins", "losses", "matches", "damage", "healing", "partial" }

local function readable(value)
    return not (issecretvalue and issecretvalue(value))
end

local function safe(fn, ...)
    if type(fn) ~= "function" then return end
    local ok, value = pcall(fn, ...)
    if ok and readable(value) then return value end
end

local function number(value)
    if readable(value) and type(value) == "number" and value >= 0 then return value end
end

local function honorBalance()
    local info = C_CurrencyInfo and safe(C_CurrencyInfo.GetCurrencyInfo, HONOR_CURRENCY)
    if type(info) == "table" then return number(info.quantity) end
end

local function playerGUID(value)
    return readable(value) and type(value) == "string" and value:match("^Player%-") ~= nil
end

local function context()
    local ok, _, instanceType = pcall(IsInInstance)
    if not ok or not readable(instanceType) then return end
    if instanceType == "pvp" then return "bg" end
    if safe(PvP.IsBattleground) == true then return "bg" end
    if instanceType == "none" then return "world" end
end

local function newStats()
    local stats = {}
    for _, key in ipairs(statKeys) do stats[key] = 0 end
    return stats
end

local function ensureStats(scope)
    scope = scope or {}
    for _, name in ipairs({ "world", "bg" }) do
        scope[name] = scope[name] or newStats()
        for _, key in ipairs(statKeys) do scope[name][key] = number(scope[name][key]) or 0 end
    end
    return scope
end

local function eachStats(name, action)
    action(db.session[name])
    action(db.lifetime[name])
end

local function add(name, key, amount)
    if amount and amount > 0 then eachStats(name, function(stats) stats[key] = stats[key] + amount end) end
end

local function displayAlert(streak, battleground)
    if not db.alerts or streak < 2 or not alert then return end
    local titles = { [2] = "DOUBLE KILL", [3] = "TRIPLE KILL", [4] = "QUAD KILL", [5] = "RAMPAGE" }
    alert.title:SetText(titles[streak] or (streak >= 10 and "UNSTOPPABLE" or "KILLING SPREE"))
    alert.detail:SetText(streak .. " killing blows without dying" .. (battleground and "  •  BG" or ""))
    if streak >= 5 then alert.title:SetTextColor(1, .78, .25)
    else alert.title:SetTextColor(1, .52, .42) end
    alert.elapsed = 0
    alert:SetAlpha(1)
    alert:Show()
end

local function worldKill(attacker, victim)
    if context() ~= "world" or not playerGUID(victim) or not readable(attacker) or type(attacker) ~= "string" then return end
    if attacker ~= safe(UnitGUID, "player") and attacker ~= safe(UnitGUID, "pet") then return end
    if victim == safe(UnitGUID, "player") then return end
    eachStats("world", function(stats)
        stats.kills = stats.kills + 1
        stats.streak = stats.streak + 1
        stats.best = math.max(stats.best, stats.streak)
    end)
    displayAlert(db.session.world.streak)
    refresh()
end

-- The game reports honorable kill credit separately from confirmed killing blows.
local function updateHK()
    local hk = number(safe(GetPVPSessionStats))
    local current = context()
    if hk and lastHK and current == lastContext and hk > lastHK then
        if current == "world" then add("world", "hk", hk - lastHK)
        elseif current == "bg" then addBgLive("hk", hk - lastHK) end
    end
    if hk then lastHK = hk end
    lastContext = current
end

-- Parse the localized honor message using the client's own printf format.
local function honorPattern(format)
    if type(format) ~= "string" then return end
    local parts, position, fields = { "^" }, 1, {}
    while position <= #format do
        local first, last, conversion = format:find("%%%d*%$?([sd])", position)
        local literal = first and format:sub(position, first - 1) or format:sub(position)
        parts[#parts + 1] = literal:gsub("([^%w%s])", "%%%1")
        if not first then break end
        parts[#parts + 1] = conversion == "d" and "(%d+)" or "(.-)"
        fields[#fields + 1] = conversion
        position = last + 1
    end
    parts[#parts + 1] = "$"
    return table.concat(parts), fields
end

local function recordHonor(message)
    local current=context()
    if not current or not readable(message) or type(message) ~= "string" then return end
    for _, key in ipairs({ "COMBATLOG_HONORGAIN", "COMBATLOG_HONORGAIN_NO_RANK" }) do
        local pattern, fields = honorPattern(_G[key])
        if pattern then
            local captures = { message:match(pattern) }
            if #captures > 0 then
                -- Honor shown in this message is an estimate supplied by the game.
                for index, conversion in ipairs(fields) do
                    if conversion == "d" then
                        if lastHonor == nil then
                            if current=="bg" then addBgLive("honor",tonumber(captures[index]))
                            else add("world", "honor", tonumber(captures[index])) end
                        end
                        break
                    end
                end
                if type(GetPVPSessionStats) ~= "function" then
                    if current=="bg" then addBgLive("hk",1) else add("world","hk",1) end
                end
                return
            end
        end
    end
end

local function deathRecap(deathTime)
    local fn = C_DeathRecap and C_DeathRecap.GetRecapEvents or DeathRecap_GetEvents
    local recap = safe(fn)
    if type(recap) ~= "table" then return end
    -- Recaps are newest first. Prefer the event marked as the killing blow.
    local fatal, first
    for _, hit in ipairs(recap) do
        if readable(hit) and type(hit) == "table" then
            first = first or hit
            if number(hit.overkill) then fatal = hit break end
        end
    end
    local hit = fatal or first
    if not hit then return end
    local hitTime = number(hit.timestamp)
    if hitTime and deathTime and hitTime > 1000000000 and math.abs(hitTime - deathTime) > 10 then return end
    local guid = hit.sourceGUID
    if not readable(guid) or type(guid) ~= "string" then return end
    if playerGUID(guid) then return true end
    local flags = number(hit.sourceFlags)
    if flags and bit and COMBATLOG_OBJECT_CONTROL_PLAYER and COMBATLOG_OBJECT_REACTION_HOSTILE
        and bit.band(flags, COMBATLOG_OBJECT_CONTROL_PLAYER) ~= 0
        and bit.band(flags, COMBATLOG_OBJECT_REACTION_HOSTILE) ~= 0 then return true end
    return false
end

local function worldDeath()
    if context() ~= "world" then return end
    deathSerial = (deathSerial or 0) + 1
    local serial = deathSerial
    local deathTime = number(safe(GetServerTime))
    eachStats("world", function(stats) stats.streak = 0 end)
    -- Give the death recap time to arrive. A single death is credited once.
    local function check(attempts)
        if deathSerial ~= serial then return end
        local result = deathRecap(deathTime)
        if result == true then
            add("world", "deaths", 1)
            refresh()
        elseif result == nil and attempts > 0 and C_Timer then
            C_Timer.After(.5, function() check(attempts - 1) end)
        end
    end
    if C_Timer then C_Timer.After(.25, function() check(3) end) else check(0) end
    refresh()
end

local function matchState()
    return number(safe(PvP.GetActiveMatchState))
end

local function mapID()
    local ok, _, _, _, _, _, _, _, id = pcall(GetInstanceInfo)
    if ok then return number(id) end
end

startMatch = function()
    local id = mapID()
    local state = matchState()
    local old = db.match
    if not old or old.map ~= id or (old.saved and (state==1 or state==2)) then
        db.match = { map = id, live = {}, score = {}, started=GetTime() }
    end
    db.match.live=db.match.live or {}
    db.match.score=db.match.score or {}
    db.match.started=db.match.started or GetTime()
end

local function matchHonor(match)
    return math.max(match.currencyHonor or 0, (match.score or {}).honor or 0, (match.live or {}).honor or 0)
end

local function updateHonor(eventQuantity, previousContext)
    local quantity = honorBalance() or number(eventQuantity)
    if not quantity then return end
    local gained = lastHonor and math.max(0, quantity - lastHonor) or 0
    lastHonor = quantity
    if gained == 0 then return end

    local current = context()
    local match = db.match
    if current == "bg" then
        startMatch()
        match = db.match
    elseif not (match and (previousContext == "bg" or (match.complete and match.leftAt and GetTime() - match.leftAt <= 5))) then
        match = nil
    end

    if match then
        local previousHonor = match.honorRecorded or matchHonor(match)
        match.currencyHonor = (match.currencyHonor or 0) + gained
        if match.saved then
            local earned = matchHonor(match)
            add("bg", "honor", math.max(0, earned - previousHonor))
            match.honorRecorded = earned
        end
    elseif current == "world" then
        add("world", "honor", gained)
    end
end

addBgLive = function(key, amount)
    if not amount or amount<=0 or context()~="bg" then return end
    startMatch()
    if db.match.saved or db.match.complete then return end
    db.match.live[key]=(db.match.live[key] or 0)+amount
    return true
end

local function bgKill(attacker,victim)
    if not playerGUID(victim) or not readable(attacker) or type(attacker)~="string" then return end
    if attacker~=safe(UnitGUID,"player") and attacker~=safe(UnitGUID,"pet") then return end
    if victim~=safe(UnitGUID,"player") and addBgLive("kills",1) then
        local match = db.match
        match.streak = (match.streak or 0) + 1
        eachStats("bg", function(stats)
            stats.best = math.max(stats.best, match.streak)
        end)
        displayAlert(match.streak, true)
    end
end

local function checkBgDeath(eventDeath)
    if context() ~= "bg" then return end
    startMatch()
    local dead = eventDeath or safe(UnitIsDeadOrGhost, "player")
    if dead == true and not db.match.dead then
        db.match.dead = true
        addBgLive("deaths", 1)
        db.match.streak = 0
    elseif dead == false then
        db.match.dead = false
    end
end

local function ownScore()
    local guid = safe(UnitGUID, "player")
    local info = type(guid) == "string" and safe(PvP.GetScoreInfoByPlayerGuid, guid)
    if type(info) == "table" and number(info.killingBlows) and number(info.deaths) and number(info.honorableKills) then return info end
    local name = safe(UnitName, "player")
    local fullName = safe(GetUnitName, "player", true)
    local function isOwnName(value)
        if not readable(value) or type(value) ~= "string" then return false end
        return value == fullName or value == name
            or (name and value:match("^([^%-]+)") == name)
    end
    local count = number(safe(GetNumBattlefieldScores)) or 0
    local fallback
    for index = 1, count do
        local row = safe(PvP.GetScoreInfo, index)
        if type(row) == "table" then
            if (type(guid) == "string" and readable(row.guid) and row.guid == guid)
                or isOwnName(row.name) then
                if number(row.killingBlows) and number(row.deaths) and number(row.honorableKills) then return row end
                fallback=row
            end
        end
        if GetBattlefieldScore then
            local ok,player,kills,hk,deaths,honor,faction,_,_,_,damage,healing=pcall(GetBattlefieldScore,index)
            if ok and isOwnName(player) then
                local score={killingBlows=number(kills),honorableKills=number(hk),deaths=number(deaths),honorGained=number(honor),faction=number(faction),damageDone=number(damage),healingDone=number(healing)}
                if score.killingBlows and score.deaths and score.honorableKills then return score end
                fallback=fallback or score
            end
        end
    end
    return fallback or (type(info)=="table" and info or nil)
end

local scoreFields={kills="killingBlows",deaths="deaths",hk="honorableKills",honor="honorGained",damage="damageDone",healing="healingDone",faction="faction"}
local function captureScore(match)
    local score=ownScore()
    if not score then return end
    for key,field in pairs(scoreFields) do
        local value=number(score[field])
        if value then
            match.score[key]=key=="faction" and value or math.max(match.score[key] or 0,value)
        end
    end
    return number(score.killingBlows)~=nil and number(score.deaths)~=nil and number(score.honorableKills)~=nil
end

local function saveMatch(force)
    local match=db.match
    if not match or match.saved or not match.complete then return end
    local inBG=context()=="bg"
    if captureScore(match) then match.finalScore=true end
    local score,live=match.score,match.live
    local complete=match.finalScore==true
    local winner=match.winner
    if inBG and winner~=0 and winner~=1 then winner=number(safe(PvP.GetActiveMatchWinner)) or number(safe(GetBattlefieldWinner)) end
    local faction=score.faction or (inBG and number(safe(GetBattlefieldArenaFaction))) or match.faction
    if faction~=0 and faction~=1 then
        local group=safe(UnitFactionGroup,"player")
        if group=="Alliance" then faction=1 elseif group=="Horde" then faction=0 end
    end
    if not force then return end
    local win = (winner == 0 or winner == 1) and (faction == 0 or faction == 1) and winner == faction
    local loss = (winner == 0 or winner == 1) and (faction == 0 or faction == 1) and winner ~= faction
    local duration = match.duration or (inBG and number(safe(PvP.GetActiveMatchDuration))) or math.max(0,GetTime()-match.started)
    eachStats("bg", function(stats)
        for _,key in ipairs({"kills","deaths","hk","honor","damage","healing"}) do
            local value=score[key] or live[key] or 0
            value=math.max(value,live[key] or 0)
            if key=="honor" then value=matchHonor(match) end
            stats[key]=stats[key]+value
        end
        stats.seconds = stats.seconds + duration
        stats.matches = stats.matches + 1
        if not complete then stats.partial=stats.partial+1 end
        if win then stats.wins = stats.wins + 1 end
        if loss then stats.losses = stats.losses + 1 end
    end)
    db.lastBG = { score=match.score, live=match.live, finalScore=complete, winner=winner, faction=faction }
    match.honorRecorded = matchHonor(match)
    match.saved = true
    refresh()
end

local function checkMatch(winner, duration, completed)
    if context() ~= "bg" then return end
    startMatch()
    local match=db.match
    if match.saved then return end
    match.faction=number(safe(GetBattlefieldArenaFaction)) or match.faction
    local legacyWinner=number(safe(GetBattlefieldWinner))
    local state=matchState()
    if state == COMPLETE or completed or ((not state or state==0) and (legacyWinner==0 or legacyWinner==1)) then
        if not match.complete or not match.finishedAt then
            match.complete=true; match.finishedAt=GetTime()
            if RequestBattlefieldScoreData then pcall(RequestBattlefieldScoreData) end
        end
        match.winner = number(winner) or match.winner or legacyWinner
        match.duration = number(duration) or match.duration
    end
    if not match.complete then checkBgDeath(false) end
    if match.complete then
        if captureScore(match) then match.finalScore=true end
        if RequestBattlefieldScoreData and not match.finalScore then pcall(RequestBattlefieldScoreData) end
        if GetTime()-(match.finishedAt or GetTime())>=15 then saveMatch(true) end
    end
end

local function font(parent, size, color)
    local label = parent:CreateFontString(nil, "OVERLAY")
    label:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", size, "OUTLINE")
    label:SetTextColor(unpack(color or { .88, .92, .97 }))
    label:SetJustifyH("LEFT")
    return label
end

local function solid(parent, layer, r, g, b, a)
    local texture = parent:CreateTexture(nil, layer)
    texture:SetColorTexture(r, g, b, a)
    return texture
end

local function style(frame)
    frame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 15 })
    frame:SetBackdropColor(.027, .042, .055, .98)
    frame:SetBackdropBorderColor(.65, .48, .22, 1)
end

local function button(parent, text, width, x, y, handler)
    local control = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    control:SetSize(width, 24)
    control:SetPoint("TOPLEFT", x, y)
    control:SetText(text)
    control:SetScript("OnClick", handler)
    return control
end

local function headerControl(tooltip, handler)
    local control = CreateFrame("Button", nil, panel, "BackdropTemplate")
    control:SetSize(23, 23)
    control:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    control:SetBackdropColor(.12, .065, .035, .96)
    control:SetBackdropBorderColor(.58, .44, .24, .95)
    control:SetScript("OnClick", handler)
    control:SetScript("OnEnter", function(self)
        self:SetBackdropColor(.27, .15, .055, 1)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(type(tooltip) == "function" and tooltip() or tooltip)
        GameTooltip:Show()
    end)
    control:SetScript("OnLeave", function(self)
        self:SetBackdropColor(.12, .065, .035, .96)
        GameTooltip:Hide()
    end)
    return control
end

local function formatValue(value)
    if value >= 1000000 then return string.format("%.1fm", value / 1000000) end
    if value >= 10000 then return string.format("%.1fk", value / 1000) end
    return tostring(math.floor(value + .5))
end

local function ratio(kills, deaths)
    if deaths == 0 then return kills > 0 and "∞" or "—" end
    return string.format("%.2f", kills / deaths)
end

local function applyLayout()
    local bg = db.view == "bg"
    panel:SetSize(340, db.compact and 184 or (bg and 394 or 344))
    panel.compactButton.vertical:SetShown(db.compact == true)
    panel.details:SetShown(not db.compact)
    panel.details:SetHeight(bg and 200 or 150)
    panel.details.sixthRow:SetShown(bg)
    panel.details.seventhRow:SetShown(bg)
    panel.details.alerts:ClearAllPoints()
    panel.details.alerts:SetPoint("TOPLEFT", 198, bg and -150 or -100)
    panel.details.note:ClearAllPoints()
    panel.details.note:SetPoint("TOPLEFT", 2, bg and -183 or -133)
end

refresh = function()
    if not panel or not db then return end
    local stats = db[db.scope][db.view]
    local bg = db.view == "bg"
    local liveMatch=bg and context()=="bg" and db.match and not db.match.saved and db.match
    if liveMatch then
        local combined={}
        for key,value in pairs(stats) do combined[key]=value end
        for _,key in ipairs({"kills","deaths","hk","honor","damage","healing"}) do
            local value=liveMatch.score[key] or liveMatch.live[key] or 0
            if key=="kills" or key=="deaths" or key=="hk" then value=math.max(value,liveMatch.live[key] or 0) end
            if key=="honor" then value=matchHonor(liveMatch) end
            combined[key]=combined[key]+value
        end
        combined.seconds=combined.seconds+math.max(0,GetTime()-liveMatch.started)
        stats=combined
    end
    panel.bg:SetEnabled(not bg)
    panel.world:SetEnabled(bg)
    panel.session:SetEnabled(db.scope ~= "session")
    panel.lifetime:SetEnabled(db.scope ~= "lifetime")
    panel.reset:SetEnabled(db.scope == "session")
    panel.kills:SetText(formatValue(stats.kills))
    panel.deaths:SetText(formatValue(stats.deaths))
    panel.kd:SetText(ratio(stats.kills, stats.deaths))
    panel.hk:SetText(formatValue(stats.hk))
    panel.assists:SetText(formatValue(math.max(0, stats.hk - stats.kills)))
    panel.honorLabel:SetText(bg and "BG honor" or "Honor earned")
    panel.honor:SetText(formatValue(stats.honor))
    local detail = panel.details
    local decided = stats.wins + stats.losses
    detail.firstLabel:SetText(bg and "Matches completed" or "Current streak")
    detail.first:SetText(formatValue(bg and stats.matches or stats.streak))
    detail.secondLabel:SetText(bg and "Wins / losses" or "Best streak")
    detail.second:SetText(bg and (stats.wins .. " / " .. stats.losses) or formatValue(stats.best))
    detail.thirdLabel:SetText(bg and "Win rate" or "Honor per hour")
    detail.third:SetText(bg and (decided > 0 and string.format("%.1f%%", 100 * stats.wins / decided) or "—")
        or (stats.seconds > 0 and formatValue(stats.honor * 3600 / stats.seconds) or "—"))
    detail.fourthLabel:SetText(bg and "Honor per hour" or "World PvP time")
    detail.fourth:SetText(bg and (stats.seconds > 0 and formatValue(stats.honor * 3600 / stats.seconds) or "—")
        or string.format("%02d:%02d:%02d", math.floor(stats.seconds / 3600), math.floor(stats.seconds / 60) % 60, math.floor(stats.seconds) % 60))
    detail.fifthLabel:SetText(bg and "Damage / healing" or "Killstreak popups")
    detail.fifth:SetText(bg and (formatValue(stats.damage) .. " / " .. formatValue(stats.healing)) or (db.alerts and "On" or "Off"))
    local currentStreak = liveMatch and not liveMatch.complete and liveMatch.streak or 0
    detail.sixthLabel:SetText("Current / best streak")
    detail.sixth:SetText(formatValue(currentStreak) .. " / " .. formatValue(stats.best))
    detail.seventhLabel:SetText("Killstreak popups")
    detail.seventh:SetText(db.alerts and "On" or "Off")
    detail.alerts:SetText(db.alerts and "Disable" or "Enable")
    detail.note:SetText(bg and (liveMatch and "Live estimates; final scores at match end." or (stats.partial>0 and (stats.partial.." partial BG records.") or "Completed BG scoreboard totals.")) or "World deaths require a readable PvP death recap.")
    panel.status:SetText(mode == "bg" and "In battleground" or mode == "world" and "In world" or "Outside tracked PvP")
end

local function buildPanel()
    panel = CreateFrame("Frame", "SimplePvPPanel", UIParent, "BackdropTemplate")
    panel:SetSize(340, 344)
    panel:SetPoint("CENTER", UIParent, "CENTER", db.x or 390, db.y or 0)
    panel:SetFrameStrata("DIALOG")
    panel:SetClampedToScreen(true)
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local x, y = self:GetCenter()
        local cx, cy = UIParent:GetCenter()
        if x and y and cx and cy then db.x, db.y = x - cx, y - cy end
    end)
    style(panel)
    local title = font(panel, 21, { 1, .52, .42 })
    title:SetPoint("TOPLEFT", 15, -11)
    title:SetText("SimplePvP")
    local close = headerControl("Close", function() panel:Hide() end)
    close:SetPoint("TOPRIGHT", -7, -8)
    local closeIcon = font(close, 17, { 1, .77, .32 })
    closeIcon:SetPoint("CENTER")
    closeIcon:SetText("X")
    panel.compactButton = headerControl(function() return db.compact and "Expand" or "Minimize" end, function()
        db.compact = not db.compact
        applyLayout()
    end)
    panel.compactButton:SetPoint("RIGHT", close, "LEFT", -4, 0)
    local horizontal = solid(panel.compactButton, "OVERLAY", 1, .77, .32, 1)
    horizontal:SetSize(11, 2)
    horizontal:SetPoint("CENTER")
    panel.compactButton.vertical = solid(panel.compactButton, "OVERLAY", 1, .77, .32, 1)
    panel.compactButton.vertical:SetSize(2, 11)
    panel.compactButton.vertical:SetPoint("CENTER")
    panel.world = button(panel, "World PvP", 152, 15, -42, function() db.view = "world" applyLayout() refresh() end)
    panel.bg = button(panel, "Battlegrounds", 152, 173, -42, function() db.view = "bg" applyLayout() refresh() end)
    panel.session = button(panel, "Session", 98, 15, -72, function() db.scope = "session" refresh() end)
    panel.lifetime = button(panel, "Lifetime", 98, 119, -72, function() db.scope = "lifetime" refresh() end)
    panel.reset = button(panel, "Reset session", 102, 223, -72, function()
        db.session[db.view] = newStats()
        refresh()
    end)
    local metrics = { { "kills", "Killing blows" }, { "deaths", "PvP deaths" }, { "kd", "K/D ratio" },
        { "hk", "Honorable kills" }, { "assists", "Assists" }, { "honor", "Honor" } }
    for index, metric in ipairs(metrics) do
        local x, y = 15 + ((index - 1) % 3) * 104, -102 - math.floor((index - 1) / 3) * 36
        local card = CreateFrame("Frame", nil, panel)
        card:SetPoint("TOPLEFT", x, y)
        card:SetSize(102, 34)
        local background = solid(card, "BACKGROUND", .075, .095, .13, .95)
        background:SetAllPoints()
        local label = font(card, 10, { .68, .74, .81 })
        label:SetPoint("TOPLEFT", 6, -3)
        label:SetText(metric[2])
        local value = font(card, 15, metric[1] == "deaths" and { 1, .50, .45 } or { .67, .94, .60 })
        value:SetPoint("TOPLEFT", 6, -15)
        panel[metric[1]] = value
        if metric[1] == "honor" then panel.honorLabel = label end
        if metric[1] == "assists" then
            card:EnableMouse(true)
            card:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_TOP")
                GameTooltip:SetText("Assists")
                GameTooltip:AddLine("Honorable kills minus recorded killing blows, floored at zero. The game does not expose an exact assist count.", 1, 1, 1, true)
                GameTooltip:Show()
            end)
            card:SetScript("OnLeave", function() GameTooltip:Hide() end)
        end
    end
    panel.status = font(panel, 10, { .62, .70, .79 })
    panel.status:SetPoint("TOPRIGHT", -64, -15)
    local detail = CreateFrame("Frame", nil, panel)
    panel.details = detail
    detail:SetPoint("TOPLEFT", 15, -182)
    detail:SetSize(310, 150)
    for index, name in ipairs({ "first", "second", "third", "fourth", "fifth", "sixth", "seventh" }) do
        local y = -(index - 1) * 25
        local row = CreateFrame("Frame", nil, detail)
        row:SetPoint("TOPLEFT", 0, y)
        row:SetSize(310, 23)
        detail[name .. "Row"] = row
        local background = solid(row, "BACKGROUND", .075, .095, .13, index % 2 == 1 and .8 or .38)
        background:SetAllPoints()
        local label = font(row, 12)
        label:SetPoint("TOPLEFT", 7, -5)
        detail[name .. "Label"] = label
        local value = font(row, 13, { 1, .78, .32 })
        value:SetJustifyH("RIGHT")
        value:SetPoint("TOPRIGHT", -8, -4)
        detail[name] = value
    end
    detail.alerts = button(detail, "Disable", 65, 198, -100, function() db.alerts = not db.alerts refresh() end)
    detail.note = font(detail, 10, { .65, .72, .79 })
    detail.note:SetPoint("TOPLEFT", 2, -133)
    applyLayout()
    panel:SetScript("OnShow", refresh)
    panel:Hide()
    table.insert(UISpecialFrames, "SimplePvPPanel")

    alert = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    alert:SetSize(310, 70)
    alert:SetPoint("TOP", UIParent, "TOP", 0, -170)
    alert:SetFrameStrata("HIGH")
    style(alert)
    alert.title = font(alert, 22, { 1, .52, .42 })
    alert.title:SetPoint("TOP", 0, -12)
    alert.detail = font(alert, 12)
    alert.detail:SetPoint("TOP", 0, -40)
    alert:SetScript("OnUpdate", function(self, elapsed)
        self.elapsed = self.elapsed + elapsed
        if self.elapsed >= 3 then self:Hide()
        elseif self.elapsed > 2 then self:SetAlpha(3 - self.elapsed) end
    end)
    alert:Hide()
end

local timer = 0
events:SetScript("OnUpdate", function(_, elapsed)
    if not db then return end
    timer = timer + elapsed
    if timer < 1 then return end
    mode = context()
    updateHonor()
    if mode == "world" and safe(UnitIsPVP, "player") == true then add("world", "seconds", timer) end
    timer = 0
    updateHK()
    if mode == "bg" then checkMatch()
    elseif db.match and db.match.complete and not db.match.saved then
        if captureScore(db.match) then db.match.finalScore=true end
        if GetTime()-(db.match.finishedAt or GetTime())>=15 then saveMatch(true) end
    end
    if panel:IsShown() then refresh() end
end)

events:SetScript("OnEvent", function(self, event, a, b)
    if event == "ADDON_LOADED" then
        if a ~= addon then return end
        SimplePvPDB = SimplePvPDB or {}
        db = SimplePvPDB
        db.session = ensureStats(db.session)
        db.lifetime = ensureStats(db.lifetime)
        db.view = db.view == "bg" and "bg" or "world"
        db.scope = db.scope == "lifetime" and "lifetime" or "session"
        if db.alerts == nil then db.alerts = true end
        buildPanel()
        lastHonor = honorBalance()
        self:UnregisterEvent("ADDON_LOADED")
        print("|cffff856bSimplePvP|r Type /simplepvp or /spvp to open your PvP tracker.")
    elseif not db then return
    elseif event == "PLAYER_ENTERING_WORLD" then
        if readable(a) and a == true then
            db.session = ensureStats()
            db.lifetime.world.streak = 0
        end
        updateHonor(nil, mode)
        mode = context()
        lastHK = number(safe(GetPVPSessionStats))
        lastContext = mode
        if mode == "bg" then
            if db.match and db.match.left then
                if db.match.complete and not db.match.saved then saveMatch(true) end
                db.match=nil
            end
            startMatch() checkMatch()
        else
            if db.match then db.match.left=true; db.match.leftAt=db.match.leftAt or GetTime() end
            if db.match and db.match.complete and not db.match.saved then
                db.match.live=db.match.live or {}; db.match.score=db.match.score or {}; db.match.started=db.match.started or GetTime()
                db.match.left=true
                db.match.finishedAt=db.match.finishedAt or GetTime()
                if captureScore(db.match) then db.match.finalScore=true end
                if db.match.finalScore then saveMatch(true) end
            end
            if db.match and not db.match.complete then db.match=nil end
        end
        refresh()
    elseif event == "PARTY_KILL" then if context()=="bg" then bgKill(a,b); refresh() else worldKill(a, b) end
    elseif event == "PLAYER_DEAD" then if context()=="bg" then checkBgDeath(true); refresh() else worldDeath() end
    elseif event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
        if context()=="bg" and db.match then db.match.dead=false end
    elseif event == "PLAYER_PVP_KILLS_CHANGED" then updateHK() refresh()
    elseif event == "CHAT_MSG_COMBAT_HONOR_GAIN" then recordHonor(a) refresh()
    elseif event == "CURRENCY_DISPLAY_UPDATE" then
        if readable(a) and (number(a)==HONOR_CURRENCY or a==nil) then updateHonor(b); refresh() end
    elseif event == "PVP_MATCH_ACTIVE" or event == "PLAYER_ENTERING_BATTLEGROUND" then
        if context() == "bg" then startMatch() end
    elseif event == "PVP_MATCH_COMPLETE" then checkMatch(a, b, true)
    elseif event == "PLAYER_LEAVING_WORLD" or event == "PVP_MATCH_INACTIVE" then
        if db.match and not db.match.saved and db.match.complete then
            if captureScore(db.match) then db.match.finalScore=true end
        end
    elseif event == "PVP_MATCH_STATE_CHANGED" or event == "UPDATE_BATTLEFIELD_SCORE" then
        if context() == "bg" then startMatch(); if not db.match.saved then captureScore(db.match) end; checkMatch()
        elseif db.match and db.match.complete and not db.match.saved then
            if captureScore(db.match) then db.match.finalScore=true; saveMatch(true) end
        end
    end
end)

events:RegisterEvent("ADDON_LOADED")
for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "PARTY_KILL", "PLAYER_DEAD", "PLAYER_ALIVE", "PLAYER_UNGHOST", "PLAYER_PVP_KILLS_CHANGED",
    "CHAT_MSG_COMBAT_HONOR_GAIN", "CURRENCY_DISPLAY_UPDATE", "PVP_MATCH_ACTIVE", "PLAYER_ENTERING_BATTLEGROUND", "PVP_MATCH_COMPLETE",
    "PVP_MATCH_STATE_CHANGED", "UPDATE_BATTLEFIELD_SCORE", "PLAYER_LEAVING_WORLD", "PVP_MATCH_INACTIVE" }) do
    pcall(events.RegisterEvent, events, event)
end

SLASH_SIMPLEPVP1 = "/simplepvp"
SLASH_SIMPLEPVP2 = "/spvp"
SlashCmdList.SIMPLEPVP = function()
    if not panel then return end
    if panel:IsShown() then panel:Hide() else panel:Show() refresh() end
end
