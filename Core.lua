-- AutoFeed: keeps a single macro pointed at the best food/drink in your bags.
-- WoW: Forever (modern 12.x client API). Shares the private table `AF` across files via the addon vararg.
local ADDON, AF = ...

AF.version = C_AddOns.GetAddOnMetadata(ADDON, "Version") or "?"

local LIB = LibStub("LibForever-1.0", true)

-- The modern client dropped the global item functions; only the C_Item versions exist.
local GetItemInfo = C_Item.GetItemInfo
local GetItemInfoInstant = C_Item.GetItemInfoInstant
local GetItemSpell = C_Item.GetItemSpell

-- Backpack + equipped bags (the modern client adds a reagent bag slot after bag 4).
local LAST_BAG = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4

-- The dynamic "?" macro icon. With #showtooltip this auto-shows the item's icon.
local DYNAMIC_ICON = 134400

local MAX_BLACKLIST = 250   -- excluded items kept in SavedVariables
local MAX_CACHE = 400       -- classified items kept in memory

-- RAW FISH IS FOOD AND A COOKING MATERIAL AT ONCE. Forever moved every edible raw fish from
-- Consumable to Trade Goods > Meat (ClassID 7, SubclassID 8; Classic Era files them under 0), so
-- the Consumable gate in Classify dropped all of them without a word. These are the 19 items of
-- class 7/8 with a use effect in build 1.60.1.70790 - every one a fish, no raw meat in Forever can
-- be eaten - each with the cooking recipes that take it (skilllineability SkillLine 185 joined to
-- spellreagents and the CREATE_ITEM effect). Every one cooks into something, so whether it is
-- "food" or "a material" depends on the player: see CanCook.
local RAW_FISH = {
    [13888] = { 18245, 470359, 1225763 }, -- Darkclaw Lobster
    [6291] = { 7751 },                    -- Raw Brilliant Smallfish
    [6308] = { 7755 },                    -- Raw Bristle Whisker Catfish
    [13754] = { 18239 },                  -- Raw Glossy Mightfish
    [21153] = { 25954 },                  -- Raw Greater Sagefish
    [6317] = { 7754 },                    -- Raw Loch Frenzy
    [6289] = { 7753 },                    -- Raw Longjaw Mud Snapper
    [8365] = { 20916 },                   -- Raw Mithril Head Trout
    [13759] = { 18243 },                  -- Raw Nightfin Snapper
    [6361] = { 7827 },                    -- Raw Rainbow Fin Albacore
    [13758] = { 18241, 470370 },          -- Raw Redgill
    [6362] = { 7828, 1225762 },           -- Raw Rockscale Cod
    [21071] = { 25704 },                  -- Raw Sagefish
    [6303] = { 7752 },                    -- Raw Slitherskin Mackerel
    [8959] = { 1247741 },                 -- Raw Spinefin Halibut
    [4603] = { 18238, 1225762 },          -- Raw Spotted Yellowtail
    [13756] = { 18242 },                  -- Raw Summer Bass
    [13760] = { 18244 },                  -- Raw Sunscale Salmon
    [13889] = { 18247 },                  -- Raw Whitescale Salmon
}

-- True when the player knows a recipe that cooks this fish: then it is a material first, and the
-- macros eat it only when nothing else is left. A fish nobody here can cook is plain food.
-- IsPlayerSpell answers for profession recipes (checked in game, 2026-09-19). Without it, assume
-- they can cook: saving a fish costs one macro pick, eating a cooking material cannot be undone.
local function CanCook(itemID)
    local recipes = RAW_FISH[itemID]
    if not recipes then return false end
    if not IsPlayerSpell then return true end
    for _, spell in ipairs(recipes) do
        if IsPlayerSpell(spell) then return true end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Defaults / saved variables
-- ---------------------------------------------------------------------------
AF.PAUSE_CHOICES = { 2, 3, 5, 8, 10 }   -- seconds; under two, an ordinary rhythm of presses is a pause

-- A saved pause is data: one of the choices, or the default.
function AF.PauseSeconds(value)
    for _, seconds in ipairs(AF.PAUSE_CHOICES) do
        if value == seconds then return seconds end
    end
    return 3
end

local defaults = {
    filterBuffFood     = true,   -- ignore food/drink that grants Well Fed / stat buffs
    wellFedXP          = true,   -- ...except while leveling without Well Fed: its +5% XP makes buff food worth it
    prioritizeConjured = true,   -- put conjured (mage) food/water first
    includeDrink       = true,   -- manage the water macro (only matters for mana classes)
    oneButton          = false,  -- if true, the food macro also drinks (one click does both)
    includeHealPot     = true,   -- manage the healing-potion macro
    includeManaPot     = true,   -- manage the mana-potion macro (only matters for mana classes)
    potionWeakestFirst = false,  -- false = strongest potion first; true = drain weak ones, save the big
    healthstoneFirst   = false,  -- the healing macro uses a ready Healthstone before the potions
    potionAfterPause   = true,   -- ...and then, in a fight, a press after a pause is a potion
    pauseSeconds       = 3,      -- how long that pause is, one of AF.PAUSE_CHOICES
    includeScrolls     = true,   -- manage the scroll-buff cycler macro
    includeBandage     = true,   -- manage the bandage macro
    macroName          = "AutoFeed",
    drinkMacroName     = "AutoDrink",
    healMacroName      = "AutoHealPot",
    manaMacroName      = "AutoManaPot",
    scrollMacroName    = "AutoScroll",
    bandageMacroName   = "AutoBandage",
    hideMacroNames     = false,  -- fade the name Blizzard's action bars write under AutoFeed's macros
    blacklist          = {},     -- [itemID] = time() it was excluded, never use these
}

local function ApplyDefaults()
    AutoFeedDB = AutoFeedDB or {}
    for k, v in pairs(defaults) do
        if AutoFeedDB[k] == nil then
            if type(v) == "table" then
                AutoFeedDB[k] = {}
            else
                AutoFeedDB[k] = v
            end
        end
    end
    AF.db = AutoFeedDB

    -- Per character: which macros AutoFeed made (never touch anyone else's).
    AutoFeedCharDB = AutoFeedCharDB or {}
    if type(AutoFeedCharDB.owned) ~= "table" then AutoFeedCharDB.owned = {} end
    AF.char = AutoFeedCharDB

    -- The exclusion list is the only saved table that grows with use. Each entry is the time it was
    -- excluded; keep the newest MAX_BLACKLIST and drop the rest, so it can't grow without bound.
    local ids = {}
    for id, v in pairs(AutoFeedDB.blacklist) do
        ids[#ids + 1] = { id = id, t = tonumber(v) or 0 }
    end
    if #ids > MAX_BLACKLIST then
        table.sort(ids, function(a, b) return a.t > b.t end)
        for i = MAX_BLACKLIST + 1, #ids do AutoFeedDB.blacklist[ids[i].id] = nil end
    end
end

-- ---------------------------------------------------------------------------
-- Tooltip reading (locale: tuned for enUS health/mana strings)
-- ---------------------------------------------------------------------------
-- Empty when the item's tooltip hasn't loaded yet; Classify() then leaves the item uncached and
-- UpdateMacro retries.
local function GetTooltipLines(bag, slot)
    local lines = {}
    local data = C_TooltipInfo.GetBagItem(bag, slot)
    if not (data and data.lines) then return lines end
    for _, line in ipairs(data.lines) do
        -- TooltipUtil only loads for game type "mainline", so on Forever the fields are already
        -- surfaced and there is nothing to call.
        if TooltipUtil and TooltipUtil.SurfaceArgs then TooltipUtil.SurfaceArgs(line) end
        if line.leftText then
            lines[#lines + 1] = line.leftText
        end
    end
    return lines
end

-- ---------------------------------------------------------------------------
-- Classify a single bag slot -> consumable info table or nil
-- ---------------------------------------------------------------------------
local function num(s) return tonumber((s:gsub(",", ""))) end

-- How much of `resource` ("health" or "mana") a tooltip line restores, or nil. Potions use ranges
-- (instant; the average counts), food and drink a single number (over time).
--
-- ONE LINE CAN RESTORE BOTH, worded four ways, and this used to read only the word straight after
-- the number - so the second half of each was lost. 49 Consumables in build 1.60.1.70790 have spell
-- text that restores two things; the shapes, lowercased as Classify hands them over:
--   "restores 720 to 880 mana and health."             Tessa's Tonic, Major Rejuvenation Potion
--   "restores 90 to 150 mana and 90 to 150 health."    Minor Rejuvenation Potion, Wildvine Potion
--   "restores 2148 health and 4410 mana over 30 sec."  Enriched Manna Biscuit, the battleground rations
--   "restores 1200 health and mana."                   Tea with Sugar
-- Tessa's Tonic never reached the healing-potion macro, and no ration or manna biscuit was ever
-- water for a mana class. Amounts given as a percentage ("4% of your health") are still not read.
local function ParseRestore(t, resource)
    local other = (resource == "health") and "mana" or "health"
    -- One amount for both: "<amount> mana and health", in either order.
    for _, pair in ipairs({ other .. "%s+and%s+" .. resource, resource .. "%s+and%s+" .. other }) do
        local lo, hi = t:match("restores%s+([%d,]+)%s+to%s+([%d,]+)%s+" .. pair)
        if lo and hi then return (num(lo) + num(hi)) / 2 end
        local n = t:match("restores%s+([%d,]+)%s+" .. pair)
        if n then return num(n) end
    end
    -- Its own amount, anywhere in the same sentence ([^%.] stops at the full stop, so a later
    -- sentence - "gain 15 Stamina", "4 mana every 5 seconds" - is never read as the restore).
    local lo, hi = t:match("restores[^%.]-([%d,]+)%s+to%s+([%d,]+)%s+" .. resource)
    if lo and hi then return (num(lo) + num(hi)) / 2 end
    local n = t:match("restores[^%.]-([%d,]+)%s+" .. resource)
    if n then return num(n) end
    return nil
end

-- An item's tooltip never changes for a given itemID, so parse it once and
-- cache the static classification. false = "not a consumable we care about".
-- Bounded by distinct items seen in bags - tiny.
local classifyCache = {}
local classifyCount = 0

local function CacheVerdict(itemID, verdict)
    if classifyCount >= MAX_CACHE then   -- rebuilt on demand; bounded by items actually seen
        classifyCache, classifyCount = {}, 0
    end
    if classifyCache[itemID] == nil then classifyCount = classifyCount + 1 end
    classifyCache[itemID] = verdict
end

local function Classify(bag, slot, ignoreBlacklist)
    local info = C_Container.GetContainerItemInfo(bag, slot)
    if not info or not info.itemID then return nil end

    local itemID = info.itemID
    if not ignoreBlacklist and AF.db.blacklist[itemID] then return nil end

    local cached = classifyCache[itemID]
    if cached == false then return nil end
    if cached then
        return {
            id       = itemID,
            name     = cached.name,
            count    = info.stackCount or 1,
            reqLevel = cached.reqLevel,
            buff     = cached.buff,
            conjured = cached.conjured,
            health   = cached.health,
            mana     = cached.mana,
            kind     = cached.kind,
            raw      = cached.raw,
        }
    end

    -- Gate on Consumable (classID 0), plus the raw fish Forever files under Trade Goods (RAW_FISH).
    -- Food shows up under several different subclasses, so we don't trust the subclass number --
    -- we classify food vs potion from the tooltip wording below ("restores X over N sec" = food).
    local _, _, _, _, _, classID, subClassID = GetItemInfoInstant(itemID)
    local raw = RAW_FISH[itemID] ~= nil
    if classID ~= 0 and not raw then CacheVerdict(itemID, false); return nil end

    local itemName = GetItemInfo(itemID)
    local loaded = itemName ~= nil
    if not itemName then
        -- Not cached yet: ask for it, flag the scan incomplete (so UpdateMacro
        -- retries once data arrives), and skip caching this pass.
        C_Item.RequestLoadItemDataByID(itemID)
        AF.scanPending = true
        itemName = (info.hyperlink and info.hyperlink:match("%[(.-)%]")) or ("item:" .. itemID)
    end
    local lname = itemName:lower()

    local lines = GetTooltipLines(bag, slot)
    -- Only cache verdicts from fully-loaded data. A not-yet-loaded item can
    -- momentarily look like "nothing"; caching that would wrongly hide a real
    -- food/potion until /reload (see the "Use:" check below for negatives).
    local cacheable = loaded and #lines > 0

    local health, mana, reqLevel, buff, overTime = 0, 0, 0, false, false
    for _, raw in ipairs(lines) do
        local t = raw:lower()
        local h = ParseRestore(t, "health")
        if h then health = h; if t:find("over%s+%d") then overTime = true end end
        local m = ParseRestore(t, "mana")
        if m then mana = m; if t:find("over%s+%d") then overTime = true end end
        local rl = t:match("requires level%s+(%d+)")
        if rl then reqLevel = tonumber(rl) or reqLevel end
        if t:find("well fed") then buff = true end
    end

    -- Bandages say "Heals X damage over N sec" (not "Restores") and are named
    -- "... Bandage". Detect them before the food/potion logic.
    if lname:find("bandage") then
        local heal = 0
        for _, raw in ipairs(lines) do
            local n = raw:lower():match("heals%s+([%d,]+)")
            if n then heal = num(n); break end
        end
        if heal > 0 then
            local rec = { name = itemName, reqLevel = reqLevel, buff = false,
                conjured = false, health = heal, mana = 0, kind = "bandage" }
            if cacheable then CacheVerdict(itemID, rec) end
            return {
                id = itemID, name = itemName, count = info.stackCount or 1,
                reqLevel = reqLevel, buff = false, conjured = false,
                health = heal, mana = 0, kind = "bandage",
            }
        end
    end

    if health == 0 and mana == 0 then
        -- Nothing we use (Swiftness, Free Action, Rage, alcohol...). Once the item and its
        -- "Use:" text have loaded, cache that for good; without the use text, a Potion (1) or
        -- Food & Drink (5) probably hasn't loaded its effect yet, so retry.
        local hasUseText = false
        for _, raw in ipairs(lines) do
            if raw:lower():match("^use:%s*%S") then hasUseText = true; break end
        end
        if cacheable and hasUseText then
            CacheVerdict(itemID, false)
        elseif subClassID == 1 or subClassID == 5 then
            AF.scanPending = true
        end
        return nil
    end

    -- Food/drink restores over time; potions are instant. Use the subclass when
    -- it's the well-known value, otherwise fall back to the "over time" wording.
    local kind
    if subClassID == 5 then
        kind = "food"
    elseif subClassID == 1 then
        kind = "potion"
    elseif overTime then
        kind = "food"
    else
        kind = "potion"
    end

    -- Avoid grabbing Healthstones / mana gems as "potions": they have a separate
    -- cooldown and would double-fire in the fallback list. Real potions are
    -- subclass 1 or literally contain "Potion" in the name (enUS).
    if kind == "potion" and subClassID ~= 1 and not lname:find("potion") then
        if cacheable then CacheVerdict(itemID, false) end
        return nil
    end

    local conjured = (lname:find("conjured") ~= nil)
    if cacheable then
        CacheVerdict(itemID, {
            name = itemName, reqLevel = reqLevel, buff = buff, conjured = conjured,
            health = health, mana = mana, kind = kind, raw = raw,
        })
    end

    return {
        id       = itemID,
        name     = itemName,
        count    = info.stackCount or 1,
        reqLevel = reqLevel,
        buff     = buff,
        conjured = conjured,
        health   = health,
        mana     = mana,
        kind     = kind,
        raw      = raw,
    }
end

-- ---------------------------------------------------------------------------
-- Scan all bags -> filtered + unfiltered candidate lists
-- ---------------------------------------------------------------------------
-- HEALTHSTONES CAN GO FIRST IN THE HEALING MACRO (a CurseForge request, 2026-11-22; a setting, off until
-- it is ticked). They are not potions:
-- every one is cooldown category 1153 and every healing potion is category 4 (itemeffect, build 70959),
-- so two plain /use lines spend both on one press. By item ID, so no item name or language is involved.
-- { level it needs, health it restores (EffectBasePointsF) }: the improved stones are items of their own.
local HEALTHSTONE = {
    [5512]  = { 1, 120 },   [19004] = { 1, 110 },   [19005] = { 1, 120 },    -- Minor
    [5511]  = { 12, 300 },  [19006] = { 12, 275 },  [19007] = { 12, 300 },   -- Lesser
    [5509]  = { 24, 600 },  [19008] = { 24, 550 },  [19009] = { 24, 600 },   -- Healthstone
    [5510]  = { 36, 960 },  [19010] = { 36, 880 },  [19011] = { 36, 960 },   -- Greater
    [9421]  = { 48, 1440 }, [19012] = { 48, 1320 }, [19013] = { 48, 1440 },  -- Major
}

-- Seconds until the stone can be used, 0 when it can, or nil when the client won't say. Mana gems,
-- Thistle Tea and some trinkets share its cooldown, so "in the bags" is not "ready".
local function StoneWait(id)
    local start, duration = C_Container.GetItemCooldown(id)
    if issecretvalue(start) or issecretvalue(duration) then return nil end
    if not start or not duration or start <= 0 or duration <= 1.5 then return 0 end
    return math.max(0, start + duration - GetTime())
end

-- What the bags hold right now, as a cheap string. Item data isn't read, only IDs and counts.
local function BagSignature()
    local parts = {}
    for bag = 0, LAST_BAG do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID then
                parts[#parts + 1] = info.itemID .. "x" .. (info.stackCount or 1)
                -- learning the recipe turns a fish from food into a material without the bags
                -- changing, so what we know about it is part of what the scan depends on
                if RAW_FISH[info.itemID] then
                    parts[#parts + 1] = CanCook(info.itemID) and "k" or "n"
                end
            end
        end
    end
    parts[#parts + 1] = "L" .. UnitLevel("player")
    return table.concat(parts, ",")
end

local function ScanBags()
    AF.scanPending = false   -- Classify() sets this true if any item wasn't loaded yet
    local level = UnitLevel("player")
    local foods, foodsAll, drinks, drinksAll = {}, {}, {}, {}
    local foodsLast, drinksLast = {}, {}
    local healPots, manaPots, bandages, wellFed = {}, {}, {}, {}
    local stones = {}

    for bag = 0, LAST_BAG do
        local slots = C_Container.GetContainerNumSlots(bag)
        for slot = 1, slots do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local stone = info and info.itemID and HEALTHSTONE[info.itemID]
            if stone and AF.db.healthstoneFirst and stone[1] <= level and not AF.db.blacklist[info.itemID] then
                stones[#stones + 1] = { id = info.itemID, health = stone[2], count = info.stackCount or 1 }
            end
            -- Classify everything, excluded items too: they stay out of the macro lists below, but
            -- the Well Fed answer has to know they are in the bags (see PublishConsumables).
            local c = Classify(bag, slot, true)
            if c and c.reqLevel <= level and c.buff then wellFed[#wellFed + 1] = c end
            if c and c.reqLevel <= level and not AF.db.blacklist[c.id] then
                if c.kind == "food" then
                    -- a fish you can cook goes in the "last" lists: eaten only when nothing else is left
                    local saved = c.raw and CanCook(c.id)
                    if c.health > 0 then
                        foodsAll[#foodsAll + 1] = c
                        if not (AF.db.filterBuffFood and c.buff) then
                            local list = saved and foodsLast or foods
                            list[#list + 1] = c
                        end
                    end
                    if c.mana > 0 then
                        drinksAll[#drinksAll + 1] = c
                        if not (AF.db.filterBuffFood and c.buff) then
                            local list = saved and drinksLast or drinks
                            list[#list + 1] = c
                        end
                    end
                elseif c.kind == "potion" then
                    if c.health > 0 then healPots[#healPots + 1] = c end
                    if c.mana > 0 then manaPots[#manaPots + 1] = c end
                elseif c.kind == "bandage" then
                    bandages[#bandages + 1] = c
                end
            end
        end
    end

    -- foodsAll/drinksAll include the buff food the filter keeps out of foods/drinks; they word the
    -- "nothing usable" message, feed the Well Fed exception, and rank everything for BagWarden.
    -- wellFed is every Well Fed food and drink in the bags, excluded ones included. foodsLast and
    -- drinksLast hold the raw fish the player can cook, for when foods/drinks come up empty.
    return {
        foods = foods, foodsAll = foodsAll, foodsLast = foodsLast,
        drinks = drinks, drinksAll = drinksAll, drinksLast = drinksLast,
        healPots = healPots, manaPots = manaPots, bandages = bandages, stones = stones,
        wellFed = wellFed,
    }
end

-- Pick the best candidate: conjured-first (optional), then strongest restore,
-- then smallest stack (to drain partial stacks).
local function Pick(list, key)
    if not list or #list == 0 then return nil end
    local sorted = {}
    for i = 1, #list do sorted[i] = list[i] end
    table.sort(sorted, function(a, b)
        if AF.db.prioritizeConjured and a.conjured ~= b.conjured then
            return a.conjured
        end
        if a[key] ~= b[key] then
            return a[key] > b[key]
        end
        return a.count < b.count
    end)
    return sorted[1]
end

-- Returns up to n distinct items for the combat-potion fallback lists, ranked
-- purely by strength. Strongest first by default; weakest first if the user
-- prefers to drain small potions and save the big ones.
local function PickTop(list, key, n)
    if not list or #list == 0 then return {} end
    local sorted = {}
    for i = 1, #list do sorted[i] = list[i] end
    local weakFirst = AF.db.potionWeakestFirst
    table.sort(sorted, function(a, b)
        if a[key] ~= b[key] then
            if weakFirst then return a[key] < b[key] end
            return a[key] > b[key]
        end
        return a.count < b.count
    end)
    local out, seen = {}, {}
    for _, c in ipairs(sorted) do
        if not seen[c.id] then
            seen[c.id] = true
            out[#out + 1] = c
            if #out >= n then break end
        end
    end
    return out
end

-- ---------------------------------------------------------------------------
-- Scroll buffs: cycle through scrolls for buffs you don't have yet
-- ---------------------------------------------------------------------------
local SCROLL_STATS = { "Stamina", "Strength", "Agility", "Intellect", "Spirit", "Protection" }
local STAT_SET = {}
for _, s in ipairs(SCROLL_STATS) do STAT_SET[s] = true end

-- Class buffs that raise the SAME stat and so don't stack with the scroll - if
-- one is up, using the scroll just fails ("a more powerful spell is already
-- active"), so we don't suggest it. enUS buff names.
local STAT_BUFFS = {
    Stamina   = { "Power Word: Fortitude", "Prayer of Fortitude" },
    Intellect = { "Arcane Intellect", "Arcane Brilliance" },
    Spirit    = { "Divine Spirit", "Prayer of Spirit" },
}

local ROMAN = { I = 1, II = 2, III = 3, IV = 4, V = 5, VI = 6 }
local function ParseRank(name)
    local r = name:match("%s([IVX]+)$")
    return (r and ROMAN[r]) or 1
end

-- The player's helpful auras: names and spell IDs we can read, plus whether any aura was secret.
-- Walks the list by index: C_UnitAuras.GetAuraDataBySpellName needs a non-secret aura and just
-- returns nil otherwise, which looked like "buff missing" (Well Fed was re-suggested).
-- GetAuraDataByIndex throws a Lua error for a secret aura (combat, encounters, PvP), so every index
-- is asked about first; a secret one is skipped and marks the result unreadable.
local function ReadPlayerAuras()
    local names, ids, unreadable = {}, {}, false
    for i = 1, 255 do
        if C_Secrets.ShouldUnitAuraIndexBeSecret("player", i, "HELPFUL") then
            unreadable = true
        else
            local a = C_UnitAuras.GetAuraDataByIndex("player", i, "HELPFUL")
            if not a then break end
            local name, id = a.name, a.spellId
            if issecretvalue(name) or issecretvalue(id) then
                unreadable = true
            else
                if name then names[name] = true end
                if id then ids[id] = true end
            end
        end
    end
    return names, ids, unreadable
end

-- Best (highest-rank) scroll per stat that's in your bags.
-- Which scrolls you own only changes when the bags do, so the sweep is keyed on the bag signature;
-- which one you'd use changes with your buffs and is still decided per update in PickScroll. Out of
-- combat every buff change runs an update, and this is a full bag walk with an item lookup per slot.
local scrollScan, scrollScanSig
local function ScanScrolls()
    if scrollScan and scrollScanSig == AF.bagSig then return scrollScan end

    local found, incomplete = {}, false
    for bag = 0, LAST_BAG do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID and not AF.db.blacklist[info.itemID] then
                local name = GetItemInfo(info.itemID)
                if not name then
                    -- Not loaded yet (right after login): ask for it and let UpdateMacro retry,
                    -- as Classify does, instead of reporting "all scroll buffs active".
                    C_Item.RequestLoadItemDataByID(info.itemID)
                    AF.scanPending = true
                    incomplete = true
                end
                local stat = name and name:match("^Scroll of (%a+)")
                if stat and STAT_SET[stat] then
                    local rank = ParseRank(name)
                    if not found[stat] or rank > found[stat].rank then
                        -- The aura a scroll grants isn't always named after the stat
                        -- (Scroll of Protection -> "Armor"), so capture the actual
                        -- on-use buff name and check that.
                        local buffName = GetItemSpell(info.itemID)
                        if not buffName then AF.scanPending = true; incomplete = true end
                        found[stat] = { id = info.itemID, rank = rank, name = name,
                            stat = stat, buffName = buffName }
                    end
                end
            end
        end
    end

    -- Never cache a sweep that ran before the item data had loaded: the retry has to see the gap.
    if incomplete then
        scrollScan, scrollScanSig = nil, nil
    else
        scrollScan, scrollScanSig = found, AF.bagSig
    end
    return found
end

-- Potions and scrolls currently in bags, for the settings exclude list.
-- Ignores the blacklist so excluded items remain visible (and re-includable).
function AF:GetExcludables()
    local out, seen = {}, {}
    for bag = 0, LAST_BAG do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local id = info and info.itemID
            if id and not seen[id] then
                seen[id] = true
                local name = GetItemInfo(id)
                if name then
                    local stat = name:match("^Scroll of (%a+)")
                    if AF.db.healthstoneFirst and HEALTHSTONE[id] then
                        out[#out + 1] = { id = id, name = name, kind = "heal" }
                    elseif stat and STAT_SET[stat] then
                        out[#out + 1] = { id = id, name = name, kind = "scroll" }
                    else
                        local c = Classify(bag, slot, true)
                        if c and c.kind == "potion" then
                            out[#out + 1] = { id = id, name = name,
                                kind = (c.health > 0) and "heal" or "mana" }
                        end
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end

-- A stat is "covered" if the scroll's own buff is up, an aura named after the
-- stat is up, or a non-stacking class buff for that stat is up (using the scroll
-- then would only fail with "a more powerful spell is already active").
local function StatCovered(s, auras)
    if (s.buffName and auras[s.buffName]) or auras[s.stat] then return true end
    local conflicts = STAT_BUFFS[s.stat]
    if conflicts then
        for _, b in ipairs(conflicts) do
            if auras[b] then return true end
        end
    end
    return false
end

-- The next scroll whose stat isn't already covered (in stat order); nil if done. Also returns
-- whether some buffs couldn't be read (so the answer can't be trusted), and every scroll found.
local function PickScroll()
    local found = ScanScrolls()
    local auras, _, unreadable = ReadPlayerAuras()  -- once, not per stat
    if unreadable then return nil, true, found end
    for _, stat in ipairs(SCROLL_STATS) do
        local s = found[stat]
        if s and not StatCovered(s, auras) then return s, false, found end
    end
    return nil, false, found
end

-- ---------------------------------------------------------------------------
-- Well Fed XP: on Forever every Well Fed buff also carries "Well Fed XP Boost"
-- (+5% experience from kills), so buff food is worth eating while leveling.
-- ---------------------------------------------------------------------------
local WELL_FED_XP_SPELL = 1243969  -- the hidden "Well Fed XP Boost" aura every Well Fed carries

-- "yes", "no", or "unknown" (an aura was secret, so we can't be sure it's missing).
function AF:WellFedState()
    local names, ids, unreadable = ReadPlayerAuras()
    if names["Well Fed"] or ids[WELL_FED_XP_SPELL] then return "yes" end  -- aura name is enUS
    return unreadable and "unknown" or "no"
end

-- Levelling, as far as food goes: below max level, earning experience, with the Well Fed XP setting on.
local function Leveling()
    if not AF.db.wellFedXP then return false end
    if IsXPUserDisabled() then return false end
    return UnitLevel("player") < GetMaxLevelForPlayerExpansion()
end

-- true/false, or the previous answer when buffs can't be read (keep the macro as it was).
local function WantsWellFed()
    if not Leveling() then return false end
    local state = AF:WellFedState()
    if state == "unknown" then return AF.lastWantBuff or false end
    AF.lastWantBuff = (state == "no")
    return AF.lastWantBuff
end

-- Macro lines are built from our own text plus an item ID as a number, never from an item name,
-- link or tooltip text, so nothing a weird item name contains can end up as macro commands.
local function UseLine(id, self_)
    id = tonumber(id)
    if not id then return nil end
    return self_ and ("/use [@player] item:%d"):format(id) or ("/use item:%d"):format(id)
end

local STONE_HOLD = 2        -- seconds the macro stays on a stone just used, without the pause (see AF:UpdateMacro)

-- The healing macro with a Healthstone ready and no potion after a pause: a plain press is the stone and
-- nothing else, a right-click is a potion and nothing else.
-- NO /castsequence, here or with the pause. "The stone, then a potion on the next press" spends both
-- within a second when the button is spammed, as a button pressed in a panic is (the user, 2026-11-22):
-- a castsequence moves on when the stone's cast succeeds, however soon the next press comes.
local function StoneBody(stone, pots)
    if #pots == 0 then return "#showtooltip\n" .. UseLine(stone.id) end
    local body = { "#showtooltip", ("/use [nobtn:2] item:%d"):format(tonumber(stone.id)) }
    for _, c in ipairs(pots) do
        body[#body + 1] = ("/use [btn:2] item:%d"):format(tonumber(c.id))
    end
    return table.concat(body, "\n")
end

-- ---------------------------------------------------------------------------
-- The potion after a pause: telling a spammed button from one pressed again
-- ---------------------------------------------------------------------------
-- A macro can't change in combat and a secure snippet has no GetTime. The secure state driver has a beat:
-- it resolves every 0.2 s, and its handler runs only when the value changed. So a driver whose value is
-- always 1, with a handler that sets the state back to 0, ticks for as long as it is registered.
-- The macro clicks four hidden secure buttons and their wraps decide which one may act:
--   a press in a fight     uses the stone, and starts the count again;
--   the count runs out     the clock stops by itself;
--   the press after that   cancels the stone and opens the potions, for the rest of the fight;
--   the fight's end        back to the stone.
-- The driver also resolves early on a modifier press, a target change and a few other events, so the
-- pause can come out shorter than set: three such events a second take a tenth off it, ten take half.
-- A press cannot shorten it, as each one starts it again.
-- The restricted environment refuses the word "function" and curly braces, in comments too.
local STONE_BUTTON, POT_BUTTON, POT_BUTTONS = "AutoFeedStone", "AutoFeedPot", 3
local TICK_SECONDS = 0.2    -- SecureStateDriver.lua, unless somebody set its "updatetime"

local ON_STONE = [[
    control:SetAttribute("presses", (control:GetAttribute("presses") or 0) + 1)
    local pause = control:GetAttribute("pause")
    if not pause or control:GetAttribute("state-fight") ~= 1 then return end
    if control:GetAttribute("drink") then return false end
    local quiet = control:GetAttribute("quiet")
    if quiet and quiet >= pause then
        control:SetAttribute("drink", true)
        return false
    end
    control:SetAttribute("quiet", 0)
    RegisterStateDriver(control, "tick", "1")
]]
-- "quiet" goes to 0 BEFORE the driver is registered: registering ticks at once, and if that tick reached
-- the pause it would stop the clock of the press that has just started it, for good.

local ON_POTION = [[
    if not control:GetAttribute("drink") then return false end
]]

local ON_TICK = [[
    if newstate ~= 1 then return end
    local pause = self:GetAttribute("pause")
    local quiet = (self:GetAttribute("quiet") or 0) + 1
    self:SetAttribute("quiet", quiet)
    self:SetAttribute("state-tick", 0)
    if not pause or quiet >= pause then UnregisterStateDriver(self, "tick") end
]]

local ON_FIGHT = [[
    UnregisterStateDriver(self, "tick")
    self:SetAttribute("quiet", nil)
    self:SetAttribute("drink", nil)
]]

local pauseHeader, stoneButton
local potButtons = {}
local armedKey

-- Wildcards, or a keybind with Shift, Ctrl or Alt looks up shift-type1 and finds nothing. useOnKeyDown
-- off, or /click, which is always a release, is ignored when action buttons act on key down.
local function PauseButton(name, onPress)
    local b = CreateFrame("Button", name, UIParent, "SecureActionButtonTemplate")
    b:SetAttribute("*type*", "item")
    b:SetAttribute("useOnKeyDown", false)
    SecureHandlerWrapScript(b, "OnClick", pauseHeader, onPress)
    return b
end

-- The beats in a pause of that many seconds. Two more than the arithmetic: registering gives one at once
-- and the next one can be due any moment.
local function PauseTicks(seconds)
    local driver = SecureStateDriverManager
    local every = tonumber(driver and driver:GetAttribute("updatetime")) or TICK_SECONDS
    if every <= 0 then every = TICK_SECONDS end
    return math.ceil(seconds / every - 0.001) + 2
end

-- Point the buttons at `arm` ({ stone, seconds, pots }), or switch them off with nil. Out of combat only.
-- Nothing is created until a macro needs it, and switched off no driver is left registered.
local function ArmPause(arm)
    if InCombatLockdown() or not (arm or pauseHeader) then return end
    local key = arm and (arm.stone .. "/" .. arm.seconds .. "/" .. table.concat(arm.pots, ",")) or ""
    if key == armedKey then return end

    if not pauseHeader then
        pauseHeader = CreateFrame("Frame", "AutoFeedPause", UIParent, "SecureHandlerStateTemplate")
        pauseHeader:SetAttribute("_onstate-tick", ON_TICK)
        pauseHeader:SetAttribute("_onstate-fight", ON_FIGHT)
        stoneButton = PauseButton(STONE_BUTTON, ON_STONE)
        for i = 1, POT_BUTTONS do potButtons[i] = PauseButton(POT_BUTTON .. i, ON_POTION) end
    end

    UnregisterStateDriver(pauseHeader, "tick")
    pauseHeader:SetAttribute("quiet", nil)
    pauseHeader:SetAttribute("drink", nil)
    pauseHeader:SetAttribute("pause", arm and PauseTicks(arm.seconds) or nil)
    stoneButton:SetAttribute("*item*", arm and ("item:%d"):format(arm.stone) or nil)
    for i = 1, POT_BUTTONS do
        local id = arm and arm.pots[i]
        potButtons[i]:SetAttribute("*item*", id and ("item:%d"):format(id) or nil)
    end
    if arm then
        RegisterStateDriver(pauseHeader, "fight", "[combat] 1; 0")
    else
        UnregisterStateDriver(pauseHeader, "fight")
    end
    armedKey = key
end

-- How often the stone's button has been pressed: out of combat that is how we see a button still hammered.
local function StonePresses()
    return pauseHeader and pauseHeader:GetAttribute("presses") or 0
end

-- The macro outlives a /reload and the buttons it clicks don't. They are rebuilt as the addon loads,
-- which is before lockdown returns on a /reload in combat, from what they last pointed at. Saved data,
-- so every ID is checked.
local function RestorePause()
    local saved = type(AutoFeedCharDB) == "table" and AutoFeedCharDB.armed
    if type(saved) ~= "table" or type(saved.pots) ~= "table" then return end
    local stone = tonumber(saved.stone)
    if not (stone and HEALTHSTONE[stone]) then return end
    local arm = { stone = stone, seconds = AF.PauseSeconds(saved.seconds), pots = {} }
    for i = 1, POT_BUTTONS do
        local id = tonumber(saved.pots[i])
        if id and id > 0 and id < 2 ^ 31 and id % 1 == 0 then arm.pots[#arm.pots + 1] = id end
    end
    if #arm.pots > 0 then ArmPause(arm) end
end

-- The healing macro with the potion after a pause: the buttons for a plain press, and still a potion at
-- once on right-click. The icon is named, as a /click gives #showtooltip nothing to show.
local function PauseBody(stone, pots)
    local body = { ("#showtooltip item:%d"):format(tonumber(stone.id)),
        "/click [nobtn:2] " .. STONE_BUTTON }
    for i in ipairs(pots) do
        body[#body + 1] = "/click [nobtn:2] " .. POT_BUTTON .. i
    end
    for _, c in ipairs(pots) do
        body[#body + 1] = ("/use [btn:2] item:%d"):format(tonumber(c.id))
    end
    return table.concat(body, "\n")
end

-- How much each consumable would be missed, so BagWarden can offer the cheap stacks first and the
-- food you are saving last. Covers everything the scan saw, not only what the macros point at: buff
-- food is the most precious thing in the bags even while a macro ignores it.
local RANK = { critical = 3, useful = 2, spare = 1 }

local function BuildTiers(lists, protect, foundScrolls, hasMana)
    local tiers = {}
    local function Rank(id, tier)
        local cur = tiers[id]
        if not cur or RANK[tier] > RANK[cur] then tiers[id] = tier end
    end
    -- Conjured is checked before anything else on purpose: the tier answers "how annoyed would you
    -- be to lose this?", and a mage remakes conjured food and water in seconds, for free - even the
    -- conjured kind that grants a buff.
    -- Raw fish is never "spare": that is BagWarden's first group, ahead of grey junk, and a cooking
    -- material is not something anyone replaces for free. Unless the macro is eating it, it gets no
    -- tier at all and BagWarden judges it as the trade good it is.
    for _, c in ipairs(lists.foodsAll) do
        if c.conjured then Rank(c.id, "spare")
        elseif c.buff then Rank(c.id, "critical")       -- Well Fed / stat / +5% XP food
        elseif protect[c.id] then Rank(c.id, "useful")  -- the plain food the macro eats
        elseif not c.raw then Rank(c.id, "spare") end   -- surplus stacks further down the ranking
    end
    for _, c in ipairs(lists.drinksAll) do
        if c.raw then
            if protect[c.id] then Rank(c.id, "useful") end
        elseif c.conjured then Rank(c.id, "spare")
        elseif c.buff then Rank(c.id, "critical")
        elseif not hasMana then Rank(c.id, "spare")       -- a rage/energy class doesn't drink
        elseif protect[c.id] then Rank(c.id, "critical")  -- water matters most to a mana class
        else Rank(c.id, "useful") end
    end
    for _, key in ipairs({ "healPots", "manaPots", "bandages" }) do
        for _, c in ipairs(lists[key]) do
            Rank(c.id, protect[c.id] and "useful" or "spare")
        end
    end
    -- never spare: for anyone but a warlock a Healthstone is not replaced for free
    for _, s in ipairs(lists.stones) do Rank(s.id, "useful") end
    for _, s in pairs(foundScrolls or {}) do Rank(s.id, "useful") end
    return tiers
end

-- The best Well Fed food in the bags, as an itemID, or false when there is none. Food before
-- drink (both grant the buff), and a usable one before an excluded one - but an excluded item
-- still counts, because excluding something from a macro isn't the same as not owning it.
local function PickWellFed(wellFed, blacklist)
    local foodOk, foodNo, drinkOk, drinkNo = {}, {}, {}, {}
    for _, c in ipairs(wellFed) do
        local excluded = blacklist[c.id] ~= nil
        if c.health > 0 then
            local list = excluded and foodNo or foodOk
            list[#list + 1] = c
        end
        if c.mana > 0 then
            local list = excluded and drinkNo or drinkOk
            list[#list + 1] = c
        end
    end
    local best = Pick(foodOk, "health") or Pick(drinkOk, "mana")
        or Pick(foodNo, "health") or Pick(drinkNo, "mana")
    return best and best.id or false
end

local function BuffOnly(list)
    local out = {}
    for _, c in ipairs(list) do
        if c.buff then out[#out + 1] = c end
    end
    return out
end

-- ---------------------------------------------------------------------------
-- Macro writing
-- ---------------------------------------------------------------------------
-- Everything the macros would say right now: one body per managed macro, what they point at (for
-- BagWarden) and the picks. Pure on purpose - it writes nothing - so the self-test can build the
-- same bodies and throw them away.
local function BuildPlan(db, lists, hasMana)
    local plan = { bodies = {}, protect = {}, picks = {} }
    local protect = plan.protect

    -- Use the FILTERED lists: when "filter buff food" is on, Well Fed / stat food is intentionally
    -- never auto-suggested (saved for raids) - even if it's all you have. foodsAll/drinksAll only
    -- word the "nothing usable" message and feed the Well Fed exception below.
    -- Exception: while leveling without Well Fed, buff food wins (it's +5% XP). One buff item is
    -- enough, so buff drink is only picked when there's no buff food.
    local wantBuff = WantsWellFed()
    -- What BuffWarden asks about: is there anything in the bags that grants Well Fed at all?
    plan.buffFood = PickWellFed(lists.wellFed, db.blacklist)

    -- What the food macro would eat for the buff: the same ranking, but from the macro lists, so
    -- excluded items are out.
    local buffFood = Pick(BuffOnly(lists.foodsAll), "health")
    local buffDrink = Pick(BuffOnly(lists.drinksAll), "mana")

    -- The same food, but only when the player is actually willing to eat it: with the buff-food
    -- filter on it is being saved for raids, and the only thing that overrides that is their own
    -- Well Fed XP setting while leveling.
    local eatable = (wantBuff or not db.filterBuffFood) and (buffFood or buffDrink) or nil
    plan.eatableBuffFood = eatable and eatable.id or false

    -- The "last" lists only when the ordinary ones are empty: a fish you can cook into better food
    -- is eaten raw only when there is nothing else, and then the macro still has something to eat.
    --
    -- Levelling, buff food is food too, after plain food. Saving it for raids is a max-level idea:
    -- Forever gives Well Fed to ordinary food, and with a bag of Longjaw Mud Snapper (level 5) the
    -- macro said there was no food at all once the buff was up (the owner, 2026-11-23). At max level
    -- it stays saved. It goes before a fish you can cook, which is eaten only when nothing else is.
    local leveling = Leveling()
    local food = wantBuff and buffFood or nil
    food = food or Pick(lists.foods, "health") or (leveling and buffFood or nil)
        or Pick(lists.foodsLast, "health")

    local drink
    if db.includeDrink and hasMana then
        if wantBuff and not (food and food.buff) then
            drink = buffDrink
        end
        drink = drink or Pick(lists.drinks, "mana") or (leveling and buffDrink or nil)
            or Pick(lists.drinksLast, "mana")
    end
    plan.forWellFed = wantBuff and ((food and food.buff) or (drink and drink.buff)) or false

    local function Note(msg)
        return '/run print("|cff66ccffAutoFeed|r: ' .. msg .. '")'
    end

    -- Food macro: food, plus the drink line too when one-button mode is on.
    local foodBody = { "#showtooltip" }
    if food then
        foodBody[#foodBody + 1] = UseLine(food.id)
        protect[food.id] = "your food macro eats this"
    end
    if db.oneButton and drink and (not food or drink.id ~= food.id) then
        foodBody[#foodBody + 1] = UseLine(drink.id)
    end
    if #foodBody == 1 then
        foodBody[2] = Note((#lists.foodsAll > 0)
            and "only buff food in bags - saved for raids (/autofeed to change)"
            or "no usable food in bags")
    end
    plan.bodies.macroName = table.concat(foodBody, "\n")

    -- Water macro: drink only. Only managed for mana classes with drink enabled.
    if db.includeDrink and hasMana then
        local body = { "#showtooltip" }
        if drink then
            body[2] = UseLine(drink.id)
            protect[drink.id] = "your water macro drinks this"
        else
            body[2] = Note((#lists.drinksAll > 0)
                and "only buff drink in bags - saved for raids (/autofeed to change)"
                or "no usable water in bags")
        end
        plan.bodies.drinkMacroName = table.concat(body, "\n")
    end

    -- Potion and bandage macros: best-first fallback lists (the potions work mid-fight, so if the
    -- top one runs out the next fires; they share a cooldown, so only one is used).
    local function Fallbacks(slot, list, key, n, reason, empty)
        local top = PickTop(list, key, n)
        local body = { "#showtooltip" }
        for _, c in ipairs(top) do
            body[#body + 1] = UseLine(c.id)
            protect[c.id] = reason
        end
        if #body == 1 then body[2] = Note(empty) end
        plan.bodies[slot] = table.concat(body, "\n")
        return top[1]
    end

    if db.includeHealPot then
        plan.picks.heal = Fallbacks("healMacroName", lists.healPots, "health", 3,
            "your healing-potion macro uses this", "no healing potion in bags")
        local stone = db.healthstoneFirst and PickTop(lists.stones, "health", 1)[1]
        if stone then
            local wait = StoneWait(stone.id)
            plan.picks.stone, plan.stoneWait = stone, wait
            protect[stone.id] = "your healing-potion macro uses this first"
            -- Only a stone that is ready goes first: one on cooldown would hold the potions back.
            if wait == 0 or #lists.healPots == 0 then
                local pots = PickTop(lists.healPots, "health", POT_BUTTONS)
                if db.potionAfterPause and #pots > 0 then
                    local ids = {}
                    for i, c in ipairs(pots) do ids[i] = c.id end
                    plan.arm = { stone = stone.id, seconds = AF.PauseSeconds(db.pauseSeconds), pots = ids }
                    plan.bodies.healMacroName = PauseBody(stone, pots)
                else
                    plan.bodies.healMacroName = StoneBody(stone, pots)
                end
                plan.stoneFirst = true
            end
        end
    end
    if db.includeManaPot and hasMana then
        plan.picks.mana = Fallbacks("manaMacroName", lists.manaPots, "mana", 3,
            "your mana-potion macro uses this", "no mana potion in bags")
    end
    if db.includeBandage then
        plan.picks.bandage = Fallbacks("bandageMacroName", lists.bandages, "health", 2,
            "your bandage macro uses this", "no bandage in bags")
    end

    -- Scroll-buff cycler: the next scroll whose buff you lack; blank once fully buffed. Buffs that
    -- can't be read (secret) mean no body at all, so the macro keeps what it had: neither "covered"
    -- nor "missing".
    if db.includeScrolls then
        local scroll, aurasUnreadable, foundScrolls = PickScroll()
        plan.foundScrolls = foundScrolls
        -- The cycler works through every stat in turn, so all of them are "in use", not just today's.
        for _, s in pairs(foundScrolls or {}) do
            protect[s.id] = "your scroll macro uses this"
        end
        if not aurasUnreadable then
            plan.scrollKnown, plan.picks.scroll = true, scroll
            plan.bodies.scrollMacroName = "#showtooltip\n" .. (scroll
                and UseLine(scroll.id, true)  -- always buff yourself
                or Note("all scroll buffs active (or none in bags)"))
        end
    end

    plan.picks.food, plan.picks.drink = food, drink
    return plan
end

-- A body only AutoFeed writes: "#showtooltip", then /use lines with a plain item ID, the Healthstone
-- lines of StoneBody, or one of our own /run print notes. Or PauseBody's: "#showtooltip item:ID" and
-- clicks on our own buttons - that first line on its own is anybody's. Used to recognise our macros from
-- before we recorded them.
local function IsStoneLine(line)
    return (line:match("^/use %[nobtn:2%] item:%d+$") or line:match("^/use %[btn:2%] item:%d+$")) ~= nil
end

local function LooksLikeOurs(body)
    if not body or body == "" then return false end
    local lines, first, named, clicks = 0, true, false, false
    for line in body:gmatch("[^\n]+") do
        lines = lines + 1
        if first then
            named = line:match("^#showtooltip item:%d+$") ~= nil
            if line ~= "#showtooltip" and not named then return false end
            first = false
        elseif line == "/click [nobtn:2] " .. STONE_BUTTON then
            clicks = true
        elseif not (line:match("^/use item:%d+$")
            or line:match("^/click %[nobtn:2%] " .. POT_BUTTON .. "[1-3]$")
            or line:match("^/use %[@player%] item:%d+$")
            or IsStoneLine(line)
            or line:match('^/run print%("|cff66ccffAutoFeed|r: [^"]*"%)$')) then
            return false
        end
    end
    return lines > 0 and (clicks or not named)
end

-- Only ever edit a macro AutoFeed made. Installs from before we recorded that adopt a macro whose
-- body is one we would have written; anything else with the same name is somebody's own macro and
-- is left alone (said once per name).
local function OwnedMacro(name)
    local owned = AF.char and AF.char.owned
    if not owned then return false end
    if owned[name] then return true end
    if LooksLikeOurs(GetMacroBody(name)) then
        owned[name] = true
        return true
    end
    AF.warnedForeign = AF.warnedForeign or {}
    if not AF.warnedForeign[name] then
        AF.warnedForeign[name] = true
        print("|cff66ccffAutoFeed|r: '" .. tostring(name)
            .. "' is a macro AutoFeed didn't create, so it is left untouched. "
            .. "Rename or delete it, then create the AutoFeed macro again.")
    end
    return false
end

-- Updates an EXISTING macro's body (skips the call if unchanged). It never
-- creates a macro - macros cost a per-character slot, so the player makes the
-- ones they want on the settings page. Missing macros are skipped.
function AF:WriteMacro(name, body)
    self.lastBody = self.lastBody or {}
    local idx = GetMacroIndexByName(name)
    if not (idx and idx > 0) then
        self.lastBody[name] = nil   -- doesn't exist; nothing to keep in sync
        return
    end
    if not OwnedMacro(name) then return end
    if self.lastBody[name] == body then return end
    -- The self-test builds bodies and throws them away; if it ever reaches here, that is a bug.
    assert(not AF.noWrite, "AutoFeed self-test tried to edit a macro")
    self.lastBody[name] = body
    pcall(EditMacro, idx, name, DYNAMIC_ICON, body)
    self.writeCount = (self.writeCount or 0) + 1
end

-- The macros AutoFeed manages, in display order. need="mana" entries only matter
-- for mana users; toggle = the "manage this" setting to switch on when created.
AF.MACROS = {
    { key = "food",   slot = "macroName",       short = "Food",     need = "always" },
    { key = "drink",  slot = "drinkMacroName",  short = "Water",    need = "mana",   toggle = "includeDrink" },
    { key = "heal",   slot = "healMacroName",   short = "Heal pot", need = "always", toggle = "includeHealPot" },
    { key = "mana",   slot = "manaMacroName",   short = "Mana pot", need = "mana",   toggle = "includeManaPot" },
    { key = "scroll", slot = "scrollMacroName", short = "Scroll",   need = "always", toggle = "includeScrolls" },
    { key = "bandage", slot = "bandageMacroName", short = "Bandage", need = "always", toggle = "includeBandage" },
}

-- ---------------------------------------------------------------------------
-- Macro names on the action bars
-- ---------------------------------------------------------------------------
-- "can you add a option to hide the macro text?" (a player on CurseForge, 2026-11-27). Blizzard's action
-- buttons write a macro's name under the icon, and set only its text, on every update (ActionButton.lua,
-- ActionBarActionButtonMixin:Update) - never its alpha. So with the setting on, the name is faded out
-- on the buttons that hold one of AutoFeed's own macros, nobody else's, and a name we faded is given
-- back the moment its button holds something else or the setting goes off. Blizzard's bars only: bar
-- addons draw their own buttons. Never in combat; a page that turns in a fight is put right after it.
local fadedNames = setmetatable({}, { __mode = "k" })   -- [the button's Name fontstring] = true

function AF:ApplyMacroNames()
    if InCombatLockdown() then
        AF.namesPending = true
        return
    end
    AF.namesPending = nil
    local frames = ActionBarButtonEventsFrame and ActionBarButtonEventsFrame.frames
    if type(frames) ~= "table" then return end
    local hide = AF.db and AF.db.hideMacroNames
    local ours = {}
    if hide then
        local owned = AF.char and AF.char.owned or {}
        for _, def in ipairs(AF.MACROS) do
            local name = AF.db[def.slot]
            if name and owned[name] then ours[name] = true end
        end
    end
    for _, button in pairs(frames) do
        local label = type(button) == "table" and button.Name
        if type(label) == "table" and label.SetAlpha then
            local slot, mine = button.action, false
            if hide and type(slot) == "number" and GetActionInfo(slot) == "macro" then
                -- the name itself, as the button writes it: GetActionInfo's id for a macro is not
                -- always the macro's index
                local text = C_ActionBar and C_ActionBar.GetActionText and C_ActionBar.GetActionText(slot)
                mine = text ~= nil and ours[text] == true
            end
            if mine then
                label:SetAlpha(0)
                fadedNames[label] = true
            elseif fadedNames[label] then
                label:SetAlpha(1)
                fadedNames[label] = nil
            end
        end
    end
end

-- Action bars change in bursts (a page turn fires an event per slot): one look after the burst.
-- Costs nothing while the setting is off and nothing is faded.
function AF:QueueMacroNames()
    if not (AF.db and (AF.db.hideMacroNames or next(fadedNames))) or AF.namesQueued then return end
    AF.namesQueued = true
    C_Timer.After(0.2, function()
        AF.namesQueued = nil
        AF:ApplyMacroNames()
    end)
end

-- Create every macro that applies to this class, in one go (for a "Create all" button).
local function CombatBlocked()
    if not InCombatLockdown() then return false end
    print("|cff66ccffAutoFeed|r: can't create macros in combat - try again after the fight.")
    return true
end

function AF:CreateAllMacros()
    if CombatBlocked() then return end
    local hasMana = (UnitPowerMax("player", 0) or 0) > 0
    for _, m in ipairs(AF.MACROS) do
        if not (m.need == "mana" and not hasMana) then AF:CreateMacroByKey(m.key) end
    end
end

-- Create one managed macro on demand (per-character). Enables its "manage" toggle
-- so UpdateMacro keeps it current, then fills the body immediately. Returns false
-- (with a chat note) if the character's macro slots are full. `quiet` drops the "drag it onto
-- your bars" note, for a caller that places the macro itself.
function AF:CreateMacroByKey(key, quiet)
    if not self.db or CombatBlocked() then return false end
    local def
    for _, m in ipairs(AF.MACROS) do if m.key == key then def = m; break end end
    if not def then return false end

    local name = self.db[def.slot]
    if def.toggle then self.db[def.toggle] = true end

    local idx = GetMacroIndexByName(name)
    if idx and idx > 0 then
        if not OwnedMacro(name) then return false end   -- somebody else's macro with that name
    else
        assert(not AF.noWrite, "AutoFeed self-test tried to create a macro")
        local ok = pcall(CreateMacro, name, DYNAMIC_ICON, "#showtooltip", true) -- per-character
        self.createCount = (self.createCount or 0) + 1
        if not ok then
            print("|cff66ccffAutoFeed|r: couldn't create '" .. name
                .. "' - your character macro slots are full. Free one (Esc > Macros) and try again.")
            return false
        end
        self.char.owned[name] = true   -- ours from now on
        if not quiet then
            print("|cff66ccffAutoFeed|r: created '" .. name
                .. "'. Drag it from Esc > Macros onto your action bars.")
        end
    end

    self.lastBody = self.lastBody or {}
    self.lastBody[name] = nil   -- force a fresh body on the next write
    self:UpdateMacro()
    return true
end

function AF:UpdateMacro()
    if not self.db then return end
    if InCombatLockdown() then
        self.pending = true
        return
    end
    self.pending = nil

    -- Bag events fire for all sorts of reasons (moving things around, a stack merging). When the
    -- bags and the level are what they were at the last scan, reuse that scan's lists instead of
    -- classifying everything again; a settings change clears bagSig to force a fresh scan.
    local sig = BagSignature()
    if sig ~= self.bagSig or not self.lists then
        self.lists = ScanBags()
        self.bagSig = sig
    end
    local lists = self.lists
    local hasMana = (UnitPowerMax("player", 0) or 0) > 0
    local plan = BuildPlan(self.db, lists, hasMana)

    -- The stone was just used: the macro stays on it for a moment, or whoever is still hammering the
    -- button drinks a potion the instant it turns back into potions (out of combat that was 0.4 s later,
    -- after a fight at once). With the pause that moment is the pause, and a press seen during it starts
    -- it again, as in a fight. A fight that starts meanwhile keeps the stone's macro, as it must.
    if plan.stoneFirst then
        self.stoneFirst, self.holdUntil = true, nil
    elseif self.stoneFirst and not self.db.healthstoneFirst then
        self.stoneFirst, self.holdUntil = nil, nil   -- switched off: at once
    elseif self.stoneFirst then
        local now = GetTime()
        local presses = StonePresses()
        if not self.holdUntil or presses ~= self.holdPresses then
            self.holdPresses = presses
            self.holdUntil = now + (self.char.armed and AF.PauseSeconds(self.char.armed.seconds) or STONE_HOLD)
        end
        if now < self.holdUntil then
            plan.bodies.healMacroName = nil       -- no body: the macro keeps the one it has
            if not self.holdTimer then
                self.holdTimer = C_Timer.NewTimer(self.holdUntil - now + 0.1, function()
                    AF.holdTimer = nil
                    AF:UpdateMacro()
                end)
            end
        else
            self.stoneFirst, self.holdUntil = nil, nil
        end
    end

    -- The buttons follow the body: only when the healing macro gets one, so a macro kept during the hold,
    -- or no longer managed, still has the buttons it clicks.
    if plan.bodies.healMacroName then
        local arm = plan.arm
        if arm and (GetMacroIndexByName(self.db.healMacroName) or 0) == 0 then arm = nil end
        ArmPause(arm)
        self.char.armed = arm
    end

    -- The only place a macro is written. WriteMacro skips any macro AutoFeed didn't create.
    for _, m in ipairs(AF.MACROS) do
        local body = plan.bodies[m.slot]
        if body then self:WriteMacro(self.db[m.slot], body) end
    end

    self.forWellFed = plan.forWellFed
    self.lastFood, self.lastDrink = plan.picks.food, plan.picks.drink
    self.lastHealPot, self.lastManaPot = plan.picks.heal, plan.picks.mana
    self.lastStone, self.stoneReady = plan.picks.stone, plan.stoneWait == 0
    -- a stone on cooldown moves to the front when the cooldown is over
    if plan.stoneWait and plan.stoneWait > 0 and not self.stoneTimer then
        self.stoneTimer = C_Timer.NewTimer(plan.stoneWait + 0.5, function()
            AF.stoneTimer = nil
            AF:UpdateMacro()
        end)
    end
    self.lastBandage = plan.picks.bandage
    if plan.scrollKnown then self.lastScroll = plan.picks.scroll end  -- else keep what we last knew
    self.protected = plan.protect
    self.buffFood = plan.buffFood   -- an itemID, or false for "scanned, none in the bags"
    self.eatableBuffFood = plan.eatableBuffFood   -- the same, but only what they'd actually eat
    self.tiers = BuildTiers(lists, plan.protect, plan.foundScrolls, hasMana)

    -- Right after login (and sometimes after big bag changes) item data isn't
    -- cached yet, so the scan can miss food/potions that really are in the bags.
    -- When ScanBags flagged that, retry shortly - bounded - until it settles.
    -- One retry timer at a time, however many updates run meanwhile.
    --
    -- The retry has to SCAN AGAIN, and it did not: the bags are exactly what they were, so the
    -- signature check above handed back the very scan that missed the item, eight times over, and
    -- a freshly looted Spider Sausage stayed out of the food macro until something else changed in
    -- the bags or the UI was reloaded ("jeg reloadet og den viste seg", 2026-11-15). Clearing the
    -- signature is what makes the retry read the item whose data has arrived since.
    if self.scanPending and (self.loadRetries or 0) < 8 then
        self.loadRetries = (self.loadRetries or 0) + 1
        if not self.retryTimer then
            self.retryTimer = C_Timer.NewTimer(1.5, function()
                AF.retryTimer = nil
                AF.bagSig = nil
                AF:UpdateMacro()
            end)
        end
    elseif not self.scanPending then
        self.loadRetries = 0
    end
end

-- Debounced update (bag events can fire in bursts)
function AF:ScheduleUpdate()
    self.loadRetries = 0   -- a fresh event gets a fresh retry budget
    if self.timer then return end
    self.timer = C_Timer.NewTimer(0.4, function()
        AF.timer = nil
        AF:UpdateMacro()
    end)
end

-- ---------------------------------------------------------------------------
-- Our macros, made on request by another YippYapp addon
-- ---------------------------------------------------------------------------
-- An addon that sets up action bars asks us to make our own macro rather than copying
-- another character's: a copy is a second macro with our name that we don't own, so we would refuse
-- to fill it. Create(name) makes the macro configured under that name, exactly as the "Create"
-- button does, and returns its macro index - or nil if no macro of ours has that name, or it could
-- not be made (in combat, macro slots full, or somebody else's macro already has the name).
function AF:PublishMacroMaker()
    if not (LIB and LIB.ProvideData) then return end
    LIB.ProvideData("AutoFeedMacros", {
        Create = function(name)
            for _, m in ipairs(AF.MACROS) do
                if AF.db and AF.db[m.slot] == name then
                    if not AF:CreateMacroByKey(m.key, true) then return nil end
                    local idx = GetMacroIndexByName(name)
                    return (idx and idx > 0) and idx or nil
                end
            end
        end,
    })
end

-- ---------------------------------------------------------------------------
-- What our macros use, for the other YippYapp addons
-- ---------------------------------------------------------------------------
-- BagWarden asks before it offers an item for deletion: Keep() for the ones our macros point at,
-- Tier() for how much everything else would be missed. Both are table lookups, because they are
-- called for every candidate while the bags are open; the tables are rebuilt with the macros, so
-- they follow the current settings and ranking and are never stale. Excluded items are in neither.
function AF:PublishConsumables()
    if not (LIB and LIB.ProvideData) then return end
    LIB.ProvideData("AutoFeedConsumables", {
        Keep = function(itemID)
            local protect = AF.protected
            if not protect then return nil end   -- no opinion until the first scan
            return protect[tonumber(itemID) or itemID]
        end,
        -- "critical" (buff food, and water for a mana class), "useful" (what the macros use),
        -- "spare" (conjured, and stacks further down the ranking), or nil for no opinion.
        Tier = function(itemID)
            local tiers = AF.tiers
            if not tiers then return nil end
            return tiers[tonumber(itemID) or itemID]
        end,
        -- The best Well Fed food (or drink) in the bags, so BuffWarden can drop its Well Fed row
        -- when there is nothing to eat for it. Three answers, and the difference matters:
        --   itemID  the best one in the bags right now
        --   false   we have scanned, and there is none
        --   nil     no opinion yet, because the first scan hasn't run
        -- nil means "don't know", never "there is none": hide the row only on an explicit false,
        -- or it vanishes for the seconds before the first scan - or silently, if a scan never ran.
        -- The answer is about what the bags hold, not about what AutoFeed would eat, so no setting
        -- changes whether it is false - including the exclusion list, which only says "don't put
        -- this in my macro", not "pretend I don't own it". An excluded item still counts; a usable
        -- one is just preferred when the bags hold both.
        BuffFood = function()
            return AF.buffFood
        end,
        -- The difference in one line: BuffFood is what the player OWNS, EatableBuffFood is what
        -- they are willing to USE. Ask the first to decide whether a Well Fed row can be acted on
        -- at all; ask this one before telling them to eat something. Same three answers, same rule
        -- that nil means "don't know". This one respects their settings: with the buff-food filter
        -- on, the food is being saved for raids, so the answer is false even though they own it -
        -- unless their own Well Fed XP setting says to eat it while leveling.
        EatableBuffFood = function()
            return AF.eatableBuffFood
        end,
    })
end

-- ---------------------------------------------------------------------------
-- Self-test (/yippyapp test): does everything except write
-- ---------------------------------------------------------------------------
-- Exercises the paths that break when something is deleted but still called: the bag scan and
-- classification (which reads tooltips), every macro body, the tiers, and the Keep/Tier provider
-- over the items actually in the bags. It must never touch a macro, so it sets AF.noWrite (which
-- makes WriteMacro and CreateMacroByKey throw) and then proves it by comparing the write counters.
function AF:SelfTest()
    if not self.db then return false, "not loaded yet" end
    local writes, creates = self.writeCount or 0, self.createCount or 0
    local scanPending = self.scanPending
    self.noWrite = true

    local ok, result = pcall(function()
        local lists = ScanBags()
        local hasMana = (UnitPowerMax("player", 0) or 0) > 0
        local plan = BuildPlan(self.db, lists, hasMana)

        local bodies = 0
        for slot, body in pairs(plan.bodies) do
            assert(type(self.db[slot]) == "string", "no macro name for " .. tostring(slot))
            assert(type(body) == "string" and body:match("^#showtooltip"),
                "malformed macro body for " .. tostring(slot))
            bodies = bodies + 1
        end

        local tiers, ranked = BuildTiers(lists, plan.protect, plan.foundScrolls, hasMana), 0
        for _ in pairs(tiers) do ranked = ranked + 1 end

        local data = LIB and LIB.GetData and LIB.GetData("AutoFeedConsumables")
        assert(data and data.Keep and data.Tier and data.BuffFood and data.EatableBuffFood,
            "AutoFeedConsumables is not published")
        for name, answer in pairs({ BuffFood = data.BuffFood(), EatableBuffFood = data.EatableBuffFood() }) do
            assert(answer == nil or answer == false or type(answer) == "number",
                name .. " must be an itemID, false or nil")
        end
        assert(not (data.EatableBuffFood() and not data.BuffFood()),
            "EatableBuffFood says yes while BuffFood says no")
        local items, kept = 0, 0
        for bag = 0, LAST_BAG do
            for slot = 1, C_Container.GetContainerNumSlots(bag) do
                local info = C_Container.GetContainerItemInfo(bag, slot)
                if info and info.itemID then
                    items = items + 1
                    if data.Keep(info.itemID) then kept = kept + 1 end
                    local tier = data.Tier(info.itemID)
                    assert(tier == nil or RANK[tier], "unknown tier: " .. tostring(tier))
                end
            end
        end
        return ("%d macro bodies, %d bag items, %d protected, %d ranked"):format(
            bodies, items, kept, ranked)
    end)

    self.noWrite = nil
    self.scanPending = scanPending   -- the test's scan isn't the one UpdateMacro retries for
    if not ok then return false, tostring(result) end
    if (self.writeCount or 0) ~= writes or (self.createCount or 0) ~= creates then
        return false, "the self-test changed a macro"
    end
    return true, result
end

-- ---------------------------------------------------------------------------
-- Slash command
-- ---------------------------------------------------------------------------
SLASH_AUTOFEED1 = "/autofeed"
SLASH_AUTOFEED2 = "/af"

-- "Refresh now" (settings button and /af update): re-read everything and rewrite the macros.
-- Macros can't be edited in combat, so then it's queued for the end of the fight - and says so.
function AF:RefreshNow()
    AF.lastBody = nil
    wipe(classifyCache)   -- drop any stale verdicts so everything is re-read
    classifyCount = 0
    AF.bagSig = nil       -- and rescan the bags even if nothing in them changed
    AF.loadRetries = 0
    AF:UpdateMacro()
    if AF.pending then
        print("|cff66ccffAutoFeed|r: macros can't change in combat - they'll refresh when the fight ends.")
    else
        print("|cff66ccffAutoFeed|r: macros refreshed.")
    end
end

SlashCmdList.AUTOFEED = function(msg)
    msg = (msg or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
    if msg == "update" or msg == "refresh" then
        AF:RefreshNow()
    elseif msg == "status" then
        local function lbl(c) return c and (c.name .. " x" .. c.count) or "none" end
        print("|cff66ccffAutoFeed|r food: " .. lbl(AF.lastFood) .. "  |  water: " .. lbl(AF.lastDrink)
            .. (AF.forWellFed and "  |cffffd100(buff food: you're missing Well Fed, +5% XP)|r" or ""))
        local _, _, unreadable = ReadPlayerAuras()
        print("|cff66ccffAutoFeed|r Well Fed: " .. AF:WellFedState()
            .. (unreadable and "  |cff999999(some of your buffs are hidden from addons)|r" or ""))
        print("|cff66ccffAutoFeed|r heal pot: " .. lbl(AF.lastHealPot)
            .. (AF.lastStone and (not AF.stoneReady and " (Healthstone on cooldown)"
                or not AF.db.potionAfterPause and " (Healthstone first, potion on right-click)"
                or (" (Healthstone first, potion after a %d sec pause)"):format(
                    AF.PauseSeconds(AF.db.pauseSeconds))) or "")
            .. "  |  mana pot: " .. lbl(AF.lastManaPot))
        print("|cff66ccffAutoFeed|r next scroll: "
            .. (AF.lastScroll and AF.lastScroll.name or "none (fully buffed or no scrolls)")
            .. "  |  bandage: " .. (AF.lastBandage and AF.lastBandage.name or "none"))
        print("|cff66ccffAutoFeed|r: drag macros '" .. AF.db.macroName .. "' (food), '"
            .. AF.db.drinkMacroName .. "' (water), '" .. AF.db.healMacroName .. "' (heal pot), '"
            .. AF.db.manaMacroName .. "' (mana pot), '" .. AF.db.scrollMacroName
            .. "' (scrolls) from the ? Macros tab onto your action bars.")
    elseif msg == "debug" or msg == "scan" then
        print("|cff66ccffAutoFeed|r debug -- consumables and raw fish in bags:")
        local found = 0
        for bag = 0, LAST_BAG do
            for slot = 1, C_Container.GetContainerNumSlots(bag) do
                local info = C_Container.GetContainerItemInfo(bag, slot)
                if info and info.itemID then
                    local name, _, _, _, _, _, _, _, _, _ = GetItemInfo(info.itemID)
                    local _, itype, isub, _, _, classID, subClassID = GetItemInfoInstant(info.itemID)
                    if classID == 0 or RAW_FISH[info.itemID] then
                        local c = Classify(bag, slot)
                        local res = c and (c.kind .. " hp=" .. c.health .. " mp=" .. c.mana) or "ignored"
                        print(("  %s |cffaaaaaa[c%s s%s %s/%s]|r -> %s"):format(
                            name or ("item:" .. info.itemID),
                            tostring(classID), tostring(subClassID),
                            tostring(itype), tostring(isub), res))
                        found = found + 1
                    end
                end
            end
        end
        if found == 0 then print("  (no Consumable-class items found in bags)") end
    else
        AF:OpenOptions()
    end
end

-- ---------------------------------------------------------------------------
-- Events
-- ---------------------------------------------------------------------------
local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("BAG_UPDATE_DELAYED")
f:RegisterEvent("PLAYER_LEVEL_UP")
-- a cooking recipe learned at a trainer changes no bag, and turns a fish from food into a material
f:RegisterEvent("NEW_RECIPE_LEARNED")
f:RegisterEvent("PLAYER_REGEN_ENABLED")
-- a trinket on the Healthstone's cooldown changes no bag
f:RegisterEvent("BAG_UPDATE_COOLDOWN")
f:RegisterUnitEvent("UNIT_AURA", "player")  -- re-pick the scroll when buffs change
-- what can put a macro on a button, or take it off: for "Hide macro names on action bars"
local BAR_EVENTS = { ACTIONBAR_SLOT_CHANGED = true, ACTIONBAR_PAGE_CHANGED = true, UPDATE_BONUS_ACTIONBAR = true,
                     UPDATE_MACROS = true, PLAYER_ENTERING_WORLD = true }
for event in pairs(BAR_EVENTS) do f:RegisterEvent(event) end
f:SetScript("OnEvent", function(self, event, name)
    if event == "ADDON_LOADED" then
        if name ~= ADDON then return end
        self:UnregisterEvent("ADDON_LOADED")
        RestorePause()
    elseif event == "PLAYER_LOGIN" then
        ApplyDefaults()
        -- The minimap button first: the settings page has a "show me in the minimap row" tick that
        -- reads its state from the library, and an unregistered button answers "hidden".
        if AF.ApplyMinimapButton then AF:ApplyMinimapButton() end
        if AF.BuildOptions then AF:BuildOptions() end
        C_Timer.After(2, function() AF:UpdateMacro() end) -- let item data cache first
        AF:PublishConsumables()
        AF:PublishMacroMaker()
        if LIB and LIB.RegisterSelfTest then
            LIB.RegisterSelfTest("AutoFeed", function() return AF:SelfTest() end)
        end
    elseif BAR_EVENTS[event] then
        AF:QueueMacroNames()
    elseif event == "PLAYER_REGEN_ENABLED" then
        AF.holdUntil = nil    -- whatever is left of the hold is counted from the end of the fight
        if AF.pending or AF.lastStone or AF.stoneFirst then AF:ScheduleUpdate() end
        if AF.namesPending then AF:ApplyMacroNames() end
    elseif event == "BAG_UPDATE_COOLDOWN" then
        -- fires for every cooldown, so only a Healthstone turning ready or not is worth an update
        if AF.lastStone and not InCombatLockdown()
            and (StoneWait(AF.lastStone.id) == 0) ~= AF.stoneReady then
            AF:ScheduleUpdate()
        end
    elseif event == "UNIT_AURA" then
        -- Aura changes only matter for the scroll cycler and the Well Fed check. Macros can't be
        -- edited in combat, so a change during combat is caught up on when it ends.
        if AF.db and (AF.db.includeScrolls or AF.db.wellFedXP) then
            if InCombatLockdown() then AF.pending = true else AF:ScheduleUpdate() end
        end
    else -- BAG_UPDATE_DELAYED / PLAYER_LEVEL_UP / NEW_RECIPE_LEARNED
        if AF.db then AF:ScheduleUpdate() end
    end
end)
