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
local media = "Interface\\AddOns\\SimplePvP\\Media\\"
local paper, leather, green = media .. "Parchment", media .. "LeatherButton", media .. "GreenButton"
local serif = media .. "PT_Serif-Web-Bold.ttf"
local ink, cream, crimson = { .025, .025, .025 }, { 1, .94, .78 }, { .55, .12, .075 }
local locale = GetLocale and GetLocale()
if locale == "koKR" or locale == "zhCN" or locale == "zhTW" or locale == "jaJP" then
    serif = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
end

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

local streakStyles = {
    [2] = { name = "DOUBLE KILL", artwork = "KillstreakBanner", color = { 1, .70, .54 }, sparks = 2, power = .35 },
    [3] = { name = "TRIPLE KILL", artwork = "TripleKill", color = { 1, .78, .43 }, sparks = 3, power = .48 },
    [4] = { name = "QUAD KILL", artwork = "QuadKill", color = { 1, .51, .43 }, sparks = 4, power = .60, wave = true },
    [5] = { name = "RAMPAGE", artwork = "Rampage", color = { 1, .79, .26 }, sparks = 6, power = .73, wave = true },
    spree = { name = "KILLING SPREE", artwork = "KillingSpree", color = { 1, .48, .37 }, sparks = 6, power = .78, wave = true },
    unstoppable = { name = "UNSTOPPABLE", artwork = "Unstoppable", color = { 1, .86, .37 }, sparks = 8, power = .9, wave = true },
    nuclear = { name = "NUCLEAR", artwork = "Nuclear", color = { 1, .92, .53 }, sparks = 8, power = 1, wave = true, duration = 5.5 },
}

local function displayAlert(streak, battleground)
    if not db.alerts or streak < 2 or not alert then return end
    local nuclear = streak == 25
    local style = nuclear and streakStyles.nuclear or streakStyles[streak] or (streak >= 10 and streakStyles.unstoppable or streakStyles.spree)
    alert.style, alert.nuclear = style, nuclear
    alert.banner:SetTexture(media .. style.artwork)
    alert.title:SetText(style.name)
    local titleSize = nuclear and 33 or 25
    if alert.title:SetFont(serif, titleSize, "") == false then alert.title:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", titleSize, "") end
    alert.title:ClearAllPoints(); alert.title:SetPoint("TOPLEFT", 150, nuclear and -45 or -51)
    alert.title:SetSize(312, nuclear and 40 or 30)
    alert.detail:SetText(streak .. " killing blows without dying" .. (battleground and "  •  BG" or ""))
    local color = style.color
    alert.title:SetTextColor(unpack(color))
    alert.halo:SetVertexColor(unpack(color))
    alert.wave:SetVertexColor(unpack(color))
    for _, spark in ipairs(alert.sparks) do spark:SetVertexColor(unpack(color)) end
    alert.fx:SetAlpha(0)
    alert.fx:SetShown(nuclear)
    alert.streak = streak
    alert.elapsed = 0
    alert:SetAlpha(0)
    alert.content:SetScale(nuclear and .7 or .86)
    alert.wave:Hide()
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
    if label:SetFont(serif, size, "") == false then label:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", size, "") end
    label:SetTextColor(unpack(color or ink))
    label:SetJustifyH("LEFT")
    return label
end

local function solid(parent, layer, r, g, b, a)
    local texture = parent:CreateTexture(nil, layer)
    texture:SetColorTexture(r, g, b, a)
    return texture
end

local function style(frame)
    local cuts = { 0, .18, .82, 1 }
    local pieces = {}
    for y = 1, 3 do
        for x = 1, 3 do
            local texture = frame:CreateTexture(nil, "BACKGROUND")
            texture:SetTexture(media .. "BattleJournal")
            texture:SetTexCoord(cuts[x], cuts[x + 1], cuts[y], cuts[y + 1])
            pieces[(y - 1) * 3 + x] = texture
        end
    end
    local function resize(self, width, height)
        local edge = math.min(36, width / 3, height / 3)
        local xs, ys = { 0, edge, width - edge, width }, { 0, edge, height - edge, height }
        for y = 1, 3 do
            for x = 1, 3 do
                local texture = pieces[(y - 1) * 3 + x]
                texture:ClearAllPoints()
                texture:SetPoint("TOPLEFT", self, "TOPLEFT", xs[x], -ys[y])
                texture:SetSize(xs[x + 1] - xs[x], ys[y + 1] - ys[y])
            end
        end
    end
    frame:SetScript("OnSizeChanged", resize)
    resize(frame, frame:GetWidth(), frame:GetHeight())
end

local function parchment(frame, shade)
    frame:SetBackdrop({ bgFile = paper, edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    frame:SetBackdropColor(shade, shade * .96, shade * .90, 1)
    frame:SetBackdropBorderColor(.52, .28, .13, 1)
end

local function gradientEdge(texture, orientation, startAlpha, endAlpha)
    local r, g, b = .23, .025, .01
    if texture.SetGradient and CreateColor then
        texture:SetGradient(orientation, CreateColor(r, g, b, startAlpha), CreateColor(r, g, b, endAlpha))
    elseif texture.SetGradientAlpha then
        texture:SetGradientAlpha(orientation, r, g, b, startAlpha, r, g, b, endAlpha)
    else
        texture:SetColorTexture(r, g, b, math.max(startAlpha, endAlpha) * .65)
    end
end

local function buildNuclearEffects()
    local fx = CreateFrame("Frame", nil, UIParent)
    fx:SetAllPoints(UIParent); fx:SetFrameStrata("LOW"); fx:EnableMouse(false)
    local top = solid(fx, "BACKGROUND", 1, 1, 1, 1)
    top:SetPoint("TOPLEFT"); top:SetPoint("TOPRIGHT"); top:SetHeight(110)
    gradientEdge(top, "VERTICAL", 0, .48)
    local bottom = solid(fx, "BACKGROUND", 1, 1, 1, 1)
    bottom:SetPoint("BOTTOMLEFT"); bottom:SetPoint("BOTTOMRIGHT"); bottom:SetHeight(110)
    gradientEdge(bottom, "VERTICAL", .48, 0)
    local left = solid(fx, "BACKGROUND", 1, 1, 1, 1)
    left:SetPoint("TOPLEFT"); left:SetPoint("BOTTOMLEFT"); left:SetWidth(145)
    gradientEdge(left, "HORIZONTAL", .50, 0)
    local right = solid(fx, "BACKGROUND", 1, 1, 1, 1)
    right:SetPoint("TOPRIGHT"); right:SetPoint("BOTTOMRIGHT"); right:SetWidth(145)
    gradientEdge(right, "HORIZONTAL", 0, .50)
    fx.border, fx.edgeSparks, fx.cornerSparks = {}, {}, {}
    -- Only draw the outer strips of the artwork so the combat area stays clear.
    local side, vertical = .055, .085
    local sections = {
        { 0, 0, 1, vertical }, { 1 - side, vertical, 1, 1 - vertical },
        { 0, 1 - vertical, 1, 1 }, { 0, vertical, side, 1 - vertical },
    }
    for i, section in ipairs(sections) do
        local texture = fx:CreateTexture(nil, "ARTWORK")
        texture:SetTexture(media .. "NuclearBorder")
        texture:SetTexCoord(section[1], section[3], section[2], section[4])
        fx.border[i] = texture
    end
    local function layout(self, width, height)
        if width <= 0 or height <= 0 then return end
        self.screenWidth, self.screenHeight = width, height
        for i, section in ipairs(sections) do
            local texture = self.border[i]
            texture:ClearAllPoints()
            texture:SetPoint("TOPLEFT", self, "TOPLEFT", width * section[1], -height * section[2])
            texture:SetSize(width * (section[3] - section[1]), height * (section[4] - section[2]))
        end
    end
    fx:SetScript("OnSizeChanged", layout)
    layout(fx, UIParent:GetWidth(), UIParent:GetHeight())
    for i = 1, 12 do
        local spark = fx:CreateTexture(nil, "OVERLAY")
        spark:SetTexture("Interface\\Cooldown\\star4"); spark:SetBlendMode("ADD")
        spark:SetVertexColor(1, i % 3 == 0 and .96 or .57, .13, 1)
        fx.edgeSparks[i] = spark
    end
    for i, anchor in ipairs({ "TOPLEFT", "TOPRIGHT", "BOTTOMRIGHT", "BOTTOMLEFT" }) do
        local spark = fx:CreateTexture(nil, "OVERLAY")
        spark:SetTexture("Interface\\Cooldown\\star4"); spark:SetBlendMode("ADD")
        spark:SetVertexColor(1, .80, .22, 1)
        spark:SetPoint("CENTER", fx, anchor, (i == 1 or i == 4) and 28 or -28, i <= 2 and -28 or 28)
        fx.cornerSparks[i] = spark
    end
    fx.rings, fx.embers = {}, {}
    for i = 1, 2 do
        local ring = fx:CreateTexture(nil, "ARTWORK")
        ring:SetTexture(media .. "ToastHalo"); ring:SetBlendMode("ADD")
        ring:SetPoint("CENTER", alert, "CENTER")
        ring:SetVertexColor(1, i == 1 and .48 or .82, .16, 1)
        fx.rings[i] = ring
    end
    for i = 1, 18 do
        local ember = fx:CreateTexture(nil, "OVERLAY")
        ember:SetTexture("Interface\\Cooldown\\star4"); ember:SetBlendMode("ADD")
        ember:SetVertexColor(1, i % 3 == 0 and .9 or .40, .15, 1)
        fx.embers[i] = ember
    end
    fx:Hide()
    return fx
end

local function perimeterPosition(width, height, distance)
    local inset = 14
    width, height = math.max(1, width - inset * 2), math.max(1, height - inset * 2)
    distance = distance % (2 * (width + height))
    if distance < width then return inset + distance, -inset end
    distance = distance - width
    if distance < height then return inset + width, -inset - distance end
    distance = distance - height
    if distance < width then return inset + width - distance, -inset - height end
    return inset, -inset - height + distance - width
end

local function animateNuclear(fx, elapsed)
    local edgeAlpha = math.min(1, elapsed / .20) * math.max(0, math.min(1, (5.45 - elapsed) / 1.8))
    fx:SetAlpha(edgeAlpha)
    for i, texture in ipairs(fx.border) do
        local pulse = .79 + .21 * math.sin(elapsed * 4 - i * .8)^2
        texture:SetAlpha(pulse)
    end
    local width, height = fx.screenWidth or UIParent:GetWidth(), fx.screenHeight or UIParent:GetHeight()
    if width > 0 and height > 0 then
        local perimeter = 2 * (width + height - 56)
        for i, spark in ipairs(fx.edgeSparks) do
            local group, tail = math.floor((i - 1) / 6), (i - 1) % 6
            local distance = (elapsed * perimeter / 2.15 - tail * 32) * (group == 0 and 1 or -1) + group * perimeter / 2
            local x, y = perimeterPosition(width, height, distance)
            spark:ClearAllPoints(); spark:SetPoint("CENTER", fx, "TOPLEFT", x, y)
            local size = 38 - tail * 5
            spark:SetSize(size, size)
            spark:SetAlpha((1 - tail / 7) * math.max(.25, 1 - elapsed / 5.5))
        end
    end
    for _, spark in ipairs(fx.cornerSparks) do
        local burst = math.max(0, 1 - elapsed / .9)
        spark:SetShown(burst > 0)
        spark:SetSize(25 + 72 * burst, 25 + 72 * burst)
        spark:SetAlpha(burst)
    end
    for i, ring in ipairs(fx.rings) do
        local progress = (elapsed - (i - 1) * .30) / 1.65
        ring:SetShown(progress >= 0 and progress < 1)
        if progress >= 0 and progress < 1 then
            local size = 90 + 900 * (1 - (1 - progress)^2)
            ring:SetSize(size, size); ring:SetAlpha(.82 * (1 - progress))
        end
    end
    for i, ember in ipairs(fx.embers) do
        local progress = (elapsed - (i % 3) * .07) / (1.45 + (i % 4) * .16)
        ember:SetShown(progress >= 0 and progress < 1)
        if progress >= 0 and progress < 1 then
            local angle = i * math.pi * 2 / #fx.embers
            local radius = 48 + (230 + (i % 4) * 45) * (1 - (1 - progress)^2)
            ember:ClearAllPoints()
            ember:SetPoint("CENTER", alert, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius - 80 * progress^2)
            local size = 9 + 20 * (1 - progress)
            ember:SetSize(size, size); ember:SetAlpha(.9 * (1 - progress))
        end
    end
end

local function paintButton(control)
    local enabled = control:IsEnabled()
    local shade = enabled and (control.pressed and .76 or control.hovered and 1 or .96) or control.selected and 1 or .58
    local artwork = control.selected and green or leather
    for _, texture in ipairs(control.skin) do
        texture:SetTexture(artwork); texture:SetVertexColor(shade, shade, shade, 1)
    end
    control.caption:SetTextColor(unpack((enabled or control.selected) and cream or { .78, .69, .51 }))
end

local function button(parent, text, width, x, y, handler, height)
    height = height or 25
    local control = CreateFrame("Button", nil, parent)
    control:SetSize(width, height)
    control:SetPoint("TOPLEFT", x, y)
    local cap = math.min(height * .32, width / 2)
    local left = control:CreateTexture(nil, "BACKGROUND")
    left:SetPoint("TOPLEFT"); left:SetPoint("BOTTOMLEFT"); left:SetWidth(cap); left:SetTexCoord(0, .045, 0, 1)
    local right = control:CreateTexture(nil, "BACKGROUND")
    right:SetPoint("TOPRIGHT"); right:SetPoint("BOTTOMRIGHT"); right:SetWidth(cap); right:SetTexCoord(.955, 1, 0, 1)
    local middle = control:CreateTexture(nil, "BACKGROUND")
    middle:SetPoint("TOPLEFT", left, "TOPRIGHT"); middle:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT")
    middle:SetTexCoord(.045, .955, 0, 1)
    control.skin = { left, middle, right }
    control.caption = font(control, 12, cream)
    control.caption:SetDrawLayer("OVERLAY", 7); control.caption:SetPoint("CENTER")
    control.caption:SetSize(width - 6, height - 4); control.caption:SetWordWrap(false)
    control.caption:SetJustifyH("CENTER"); control.caption:SetJustifyV("MIDDLE")
    function control:SetText(value) self.caption:SetText(value); self.caption:Show(); paintButton(self) end
    control:SetText(text)
    control:SetScript("OnEnter", function(self) self.hovered = true; paintButton(self) end)
    control:SetScript("OnLeave", function(self) self.hovered = false; self.pressed = false; paintButton(self) end)
    control:SetScript("OnMouseDown", function(self) self.pressed = true; paintButton(self) end)
    control:SetScript("OnMouseUp", function(self) self.pressed = false; paintButton(self) end)
    control:SetScript("OnEnable", paintButton); control:SetScript("OnDisable", paintButton)
    control:SetScript("OnClick", handler)
    return control
end

local function headerControl(tooltip, handler)
    local control = button(panel, "", 23, 0, 0, handler, 23)
    control:ClearAllPoints()
    control:SetScript("OnEnter", function(self)
        self.hovered = true; paintButton(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(type(tooltip) == "function" and tooltip() or tooltip)
        GameTooltip:Show()
    end)
    control:SetScript("OnLeave", function(self)
        self.hovered = false; self.pressed = false; paintButton(self)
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
    panel:SetSize(350, db.compact and 220 or (bg and 426 or 376))
    panel.compactButton.vertical:SetShown(db.compact == true)
    panel.details:SetShown(not db.compact)
    panel.details:SetHeight(bg and 200 or 150)
    panel.details.sixthRow:SetShown(bg)
    panel.details.seventhRow:SetShown(bg)
    panel.details.alerts:ClearAllPoints()
    panel.details.alerts:SetPoint("TOPLEFT", 198, bg and -150 or -100)
    panel.details.note:ClearAllPoints()
    panel.details.note:SetPoint("TOP", 0, bg and -183 or -133)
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
    panel.bg.selected, panel.world.selected = bg, not bg
    panel.session.selected, panel.lifetime.selected = db.scope == "session", db.scope == "lifetime"
    for _, control in ipairs({ panel.bg, panel.world, panel.session, panel.lifetime }) do
        control:SetEnabled(not control.selected)
        paintButton(control)
    end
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
    detail.firstLabel:SetText(bg and "Matches completed" or "Current kill streak")
    detail.first:SetText(formatValue(bg and stats.matches or stats.streak))
    detail.secondLabel:SetText(bg and "Wins / losses" or "Best kill streak")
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
    detail.sixthLabel:SetText("Current / best kill streak")
    detail.sixth:SetText(formatValue(currentStreak) .. " / " .. formatValue(stats.best))
    detail.seventhLabel:SetText("Killstreak popups")
    detail.seventh:SetText(db.alerts and "On" or "Off")
    detail.alerts:SetText(db.alerts and "Disable" or "Enable")
    detail.note:SetText(bg and (liveMatch and "Live estimates; final scores at match end." or (stats.partial>0 and (stats.partial.." partial BG records.") or "Completed BG scoreboard totals.")) or "World deaths require a readable PvP death recap.")
    panel.status:SetText(mode == "bg" and "In battleground" or mode == "world" and "In world" or "Outside tracked PvP")
end

local function buildPanel()
    panel = CreateFrame("Frame", "SimplePvPPanel", UIParent, "BackdropTemplate")
    panel:SetSize(350, 376)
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
    local title = font(panel, 22)
    title:SetPoint("TOPLEFT", 38, -17)
    title:SetText("SimplePvP")
    local close = headerControl("Close", function() panel:Hide() end)
    close:SetPoint("TOPRIGHT", -32, -16)
    for _, angle in ipairs({ math.pi / 4, -math.pi / 4 }) do
        local stroke = solid(close, "OVERLAY", cream[1], cream[2], cream[3], 1)
        stroke:SetSize(2, 14); stroke:SetPoint("CENTER"); stroke:SetRotation(angle)
    end
    panel.compactButton = headerControl(function() return db.compact and "Expand" or "Minimize" end, function()
        db.compact = not db.compact
        applyLayout()
    end)
    panel.compactButton:SetPoint("RIGHT", close, "LEFT", -4, 0)
    local horizontal = solid(panel.compactButton, "OVERLAY", cream[1], cream[2], cream[3], 1)
    horizontal:SetSize(11, 2)
    horizontal:SetPoint("CENTER")
    panel.compactButton.vertical = solid(panel.compactButton, "OVERLAY", cream[1], cream[2], cream[3], 1)
    panel.compactButton.vertical:SetSize(2, 11)
    panel.compactButton.vertical:SetPoint("CENTER")
    panel.world = button(panel, "World PvP", 153, 19, -45, function() db.view = "world" applyLayout() refresh() end)
    panel.bg = button(panel, "Battlegrounds", 153, 178, -45, function() db.view = "bg" applyLayout() refresh() end)
    panel.session = button(panel, "Session", 100, 19, -76, function() db.scope = "session" refresh() end)
    panel.lifetime = button(panel, "Lifetime", 100, 125, -76, function() db.scope = "lifetime" refresh() end)
    panel.reset = button(panel, "Reset session", 100, 231, -76, function()
        db.session[db.view] = newStats()
        refresh()
    end)
    local metrics = { { "kills", "Killing blows" }, { "deaths", "PvP deaths" }, { "kd", "K/D ratio" },
        { "hk", "Honorable kills" }, { "assists", "Assists" }, { "honor", "Honor" } }
    for index, metric in ipairs(metrics) do
        local x, y = 19 + ((index - 1) % 3) * 106, -107 - math.floor((index - 1) / 3) * 49
        local card = CreateFrame("Frame", nil, panel, "BackdropTemplate")
        card:SetPoint("TOPLEFT", x, y)
        card:SetSize(100, 44)
        parchment(card, .94)
        local label = font(card, 11)
        label:SetPoint("TOP", 0, -5); label:SetSize(94, 14); label:SetJustifyH("CENTER")
        label:SetText(metric[2])
        local value = font(card, 20, metric[1] == "deaths" and crimson or ink)
        value:SetPoint("TOP", 0, -20); value:SetSize(94, 23); value:SetJustifyH("CENTER")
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
    panel.status = font(panel, 11)
    panel.status:SetPoint("TOPRIGHT", -91, -21); panel.status:SetSize(120, 15); panel.status:SetJustifyH("RIGHT"); panel.status:SetWordWrap(false)
    local detail = CreateFrame("Frame", nil, panel)
    panel.details = detail
    detail:SetPoint("TOPLEFT", 19, -210)
    detail:SetSize(312, 150)
    for index, name in ipairs({ "first", "second", "third", "fourth", "fifth", "sixth", "seventh" }) do
        local y = -(index - 1) * 25
        local row = CreateFrame("Frame", nil, detail, "BackdropTemplate")
        row:SetPoint("TOPLEFT", 0, y)
        row:SetSize(312, 23)
        detail[name .. "Row"] = row
        parchment(row, index % 2 == 1 and .94 or 1)
        local label = font(row, 12)
        label:SetPoint("TOPLEFT", 7, -2); label:SetSize(184, 19); label:SetJustifyV("MIDDLE"); label:SetWordWrap(false)
        detail[name .. "Label"] = label
        local value = font(row, 13)
        value:SetJustifyH("RIGHT")
        value:SetPoint("TOPRIGHT", -8, -2); value:SetSize(105, 19); value:SetJustifyV("MIDDLE"); value:SetWordWrap(false)
        detail[name] = value
    end
    detail.alerts = button(detail, "Disable", 65, 198, -100, function() db.alerts = not db.alerts refresh() end, 23)
    detail.alerts:SetFrameLevel(detail:GetFrameLevel() + 3)
    detail.note = font(detail, 10)
    detail.note:SetPoint("TOP", 0, -133)
    detail.note:SetSize(280, 16); detail.note:SetJustifyH("CENTER"); detail.note:SetWordWrap(false)
    applyLayout()
    panel:SetScript("OnShow", refresh)
    panel:Hide()
    table.insert(UISpecialFrames, "SimplePvPPanel")

    alert = CreateFrame("Frame", "SimplePvPAlert", UIParent)
    alert:SetSize(510, 170)
    alert:SetPoint("TOP", UIParent, "TOP", 0, -145)
    alert:SetFrameStrata("FULLSCREEN_DIALOG")
    local content = CreateFrame("Frame", nil, alert)
    content:SetSize(510, 170); content:SetPoint("CENTER", alert, "CENTER")
    alert.content = content
    local banner = content:CreateTexture(nil, "BACKGROUND")
    banner:SetTexture(media .. "KillstreakBanner"); banner:SetAllPoints(); banner:SetTexCoord(0, 1, 0, 342 / 512)
    alert.banner = banner
    alert.halo = content:CreateTexture(nil, "ARTWORK")
    alert.halo:SetTexture(media .. "ToastHalo"); alert.halo:SetBlendMode("ADD")
    alert.halo:SetSize(155, 155); alert.halo:SetPoint("CENTER", content, "TOPLEFT", 96, -83)
    alert.wave = content:CreateTexture(nil, "ARTWORK")
    alert.wave:SetTexture(media .. "ToastHalo"); alert.wave:SetBlendMode("ADD")
    alert.wave:SetPoint("CENTER", content, "TOPLEFT", 96, -83); alert.wave:Hide()
    alert.sparks = {}
    local positions = { { 96, -20 }, { 55, -120 }, { 290, -23 }, { 470, -82 }, { 292, -146 }, { 137, -137 }, { 213, -36 }, { 403, -133 } }
    for i, position in ipairs(positions) do
        local spark = content:CreateTexture(nil, "OVERLAY")
        spark:SetTexture("Interface\\Cooldown\\star4"); spark:SetBlendMode("ADD")
        spark:SetPoint("CENTER", content, "TOPLEFT", position[1], position[2]); spark:Hide()
        alert.sparks[i] = spark
    end
    alert.title = font(content, 25, cream)
    alert.title:SetPoint("TOPLEFT", 150, -51); alert.title:SetSize(312, 30); alert.title:SetJustifyH("CENTER")
    alert.detail = font(content, 13, cream)
    alert.detail:SetPoint("TOPLEFT", 154, -87); alert.detail:SetSize(304, 22); alert.detail:SetJustifyH("CENTER")
    alert.fx = buildNuclearEffects()
    alert:SetScript("OnHide", function(self) self.fx:Hide() end)
    alert:SetScript("OnUpdate", function(self, elapsed)
        self.elapsed = self.elapsed + elapsed
        local duration = self.style.duration or 3
        if self.elapsed >= duration then self:Hide(); return end
        local reveal = math.min(1, self.elapsed / (self.nuclear and .32 or .22))
        local fade = math.min(1, (duration - self.elapsed) / .55)
        local settle = math.max(0, 1 - math.max(0, self.elapsed - .32) / .40)
        self:SetAlpha(reveal * fade)
        local scale = self.nuclear and (.70 + .60 * (1 - (1 - reveal)^3) - .12 * (1 - settle))
            or (.86 + .18 * (1 - (1 - reveal)^3) - .04 * (1 - settle))
        self.content:SetScale(scale)
        local strength = self.style.power
        local flash = math.max(0, 1 - self.elapsed / .55)
        self.halo:SetAlpha(math.min(1, strength * (.55 + .45 * math.sin(self.elapsed * 4)^2) + flash * .30))
        self.halo:SetSize(145 + flash * 28, 145 + flash * 28)
        local waveProgress = self.elapsed / .9
        self.wave:SetShown(self.style.wave == true and waveProgress < 1)
        if self.style.wave and waveProgress < 1 then
            local size = 65 + 220 * waveProgress
            self.wave:SetSize(size, size); self.wave:SetAlpha(strength * .60 * (1 - waveProgress))
        end
        local count = self.style.sparks
        for i, spark in ipairs(self.sparks) do
            spark:SetShown(i <= count)
            if i <= count then
                local size = 10 + strength * 9 + flash * 9
                spark:SetSize(size, size)
                spark:SetAlpha(math.min(1, strength * (.28 + .72 * math.sin(self.elapsed * 5 + i)^4) + flash * .4))
            end
        end
        if self.nuclear then animateNuclear(self.fx, self.elapsed) end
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
SlashCmdList.SIMPLEPVP = function(message)
    if not panel then return end
    if message == "preview" then displayAlert(5, db.view == "bg"); return end
    if message == "preview nuclear" then displayAlert(25, db.view == "bg"); return end
    if message == "preview all" then
        local battleground = db.view == "bg"
        for index, streak in ipairs({ 2, 3, 4, 5, 7, 10 }) do
            local value = streak
            C_Timer.After((index - 1) * 3.2, function() displayAlert(value, battleground) end)
        end
        return
    end
    if panel:IsShown() then panel:Hide() else panel:Show() refresh() end
end
