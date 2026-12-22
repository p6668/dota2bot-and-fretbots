--[[
Banned:
    - abilities with sub-abilities (eg Sharpshooter).
    - shard/scepter that requires a native ability (eg Wolf Bite).
    - hero specific (eg Life Break)
    - summons
    - auto-cast / toggle (except AUTOCAST_SPELLS, for humans)
    - weak
    - etc
]]

local SM = {}
local Role = require('bots/FunLib/aba_role')
local SPL = require('bots/FunLib/aba_spell_list')

require('bots/Buff/Helper')

-- Precache state lives in globals so hot reloads (script_reload_code) keep cached heroes and in-flight queue state.
BuffPrecacheUnits = BuffPrecacheUnits or {}
BuffPrecacheState = BuffPrecacheState or {
    queue    = {},
    queued   = {},
    busy     = false,
    token    = 0,
    watchdog = nil,
}
local AbilityPickedList = {}
local AbilityIncompatibility = {}

local function shuffle(t)
    for i = #t, 2, -1 do
        local j = math.random(1, i)
        t[i], t[j] = t[j], t[i]
    end
    return t
end

local function HasFlag(val, flag)
    return math.floor(val / flag) % 2 == 1
end

local SpellByName = {}
local SpellOwnerByName = {}
local SpellIsInnateByName = {}
for _, spell in pairs(SPL['SpellsMap']) do
    if spell and spell.name then
        SpellByName[spell.name] = spell
        if spell.owner then
            SpellOwnerByName[spell.name] = spell.owner
        end
        if spell.type and HasFlag(spell.type, SPL.SPELL_TYPE_INNATE) then
            SpellIsInnateByName[spell.name] = true
        end
    end
end

local function AddIncompatible(...)
    local nList = {...}
    for i = 1, #nList do
        for j = i + 1, #nList do
            local a, b = nList[i], nList[j]
            AbilityIncompatibility[a] = AbilityIncompatibility[a] or {}
            AbilityIncompatibility[b] = AbilityIncompatibility[b] or {}
            AbilityIncompatibility[a][b] = true
            AbilityIncompatibility[b][a] = true
        end
    end
end

AddIncompatible('earth_spirit_rolling_boulder',
                'rattletrap_hookshot',
                'slardar_sprint',
                'shredder_timber_chain',
                'antimage_blink',
                'ember_spirit_fire_remnant',
                'faceless_void_time_walk',
                'kez_grappling_claw',
                'mirana_leap',
                'morphling_waveform',
                'phantom_assassin_phantom_strike',
                'riki_blink_strike',
                'slark_pounce',
                'ursa_earthshock',
                'queenofpain_blink',
                'storm_spirit_ball_lightning',
                'zuus_heavenly_jump',
                'magnataur_skewer',
                'furion_teleportation',
                'void_spirit_astral_step'
            )
AddIncompatible('bounty_hunter_wind_walk',
                'clinkz_wind_walk',
                'mirana_invis',
                'riki_backstab',
                'slark_shadow_dance',
                'templar_assassin_meld',
                'weaver_shukuchi',
                'invoker_ghost_walk',
                'nyx_assassin_vendetta',
                'sandking_sand_storm',
                'visage_silent_as_the_grave'
            )
AddIncompatible('sven_great_cleave',
                'tiny_tree_grab',
                'luna_moon_glaive',
                'medusa_split_shot',
                'templar_assassin_psi_blades',
                'magnataur_empower'
            )
AddIncompatible('slardar_bash',
                'spirit_breaker_greater_bash',
                'faceless_void_time_lock'
            )
AddIncompatible('chaos_knight_chaos_strike',
                'dawnbreaker_luminosity',
                'skeleton_king_mortal_strike',
                'juggernaut_blade_dance',
                'phantom_assassin_coup_de_grace'
            )
AddIncompatible('obsidian_destroyer_astral_imprisonment',
                'shadow_demon_disruption'
            )
AddIncompatible('necrolyte_ghost_shroud',
                'leshrac_greater_lightning_storm'
            )
AddIncompatible('muerta_spectral_slug',
                'pugna_decrepify'
            )
AddIncompatible('life_stealer_rage',
                'juggernaut_blade_fury'
            )
-- Multishot already brings Frost Arrows as its (inactive) helper
AddIncompatible('drow_ranger_multishot',
                'drow_ranger_frost_arrows'
            )

local function IsIncompatible(sAbilityName1, sAbilityName2)
    return AbilityIncompatibility[sAbilityName1] ~= nil and AbilityIncompatibility[sAbilityName1][sAbilityName2] == true
end

-- build the set of hero levels an ult can be leveled at
local function UltLevelSlots(nStartLevel, nCooldown, nMaxLevel, nHeroLevelMax)
    local slots = {}
    local nLevel = nStartLevel
    while nLevel <= nHeroLevelMax and #slots < nMaxLevel do
        table.insert(slots, nLevel)
        nLevel = nLevel + nCooldown
    end
    return slots
end

-- greedy
local function AssignAbilities(slots, defs)
    local remaining = {}
    local nextAllowed = {}
    local cooldownOf = {}

    for _, d in ipairs(defs) do
        remaining[d.name] = d.maxLevel
        nextAllowed[d.name] = d.startLevel
        cooldownOf[d.name] = d.cooldown
    end

    local result = {}

    for _, heroLevel in ipairs(slots) do
        local eligible = {}
        for _, d in ipairs(defs) do
            if remaining[d.name] > 0 and nextAllowed[d.name] <= heroLevel then
                table.insert(eligible, d.name)
            end
        end

        if #eligible > 0 then
            local pick = eligible[math.random(1, #eligible)]
            table.insert(result, { level = heroLevel, ability = pick })
            remaining[pick] = remaining[pick] - 1
            nextAllowed[pick] = heroLevel + cooldownOf[pick]
        end
    end

    for _, d in ipairs(defs) do
        if remaining[d.name] > 0 then return nil end
    end

    return result
end

-- build the level up list
local function BuildAbilityLevelUpList(nBasicNames, nUltNames, rules)
    local maxLvl = rules.heroLevelMax or 30

    -- according to set rules
    local function BindNames(names, ruleset, bUlt)
        assert(#names == #ruleset, string.format('mismatch: %d names but %d rule entries', #names, #ruleset))
        local defs = {}
        for i, name in ipairs(names) do
            local maxLevel = ruleset[i].maxLevel
            local startLevel = ruleset[i].startLevel
            local cooldown = ruleset[i].cooldown

            -- cases; override
            if string.find(name, 'invoker_') then
                maxLevel = 8 -- max is 9, but they already start at 1
                cooldown = 1
            end

            for _, spell in pairs(SPL['SpellsMap']) do
                if spell and not spell.banned and spell.name == name then
                    if HasFlag(spell.type, SPL.SPELL_AGHANIMS_SHARD) or HasFlag(spell.type, SPL.SPELL_AGHANIMS_SCEPTER) then
                        maxLevel = 1 -- they are 1 point level ups
                    elseif bUlt and HasFlag(spell.type, SPL.SPELL_TYPE_BASIC) then
                        maxLevel = 4 -- a basic spell in the ult slot (e.g. Aftershock) has 4 levels, not 3
                    end
                end
            end

            defs[i] = {
                name       = name,
                maxLevel   = maxLevel,
                startLevel = startLevel,
                cooldown   = cooldown,
            }
        end
        return defs
    end

    local nUltDefs = BindNames(nUltNames,   rules.ults   or {}, true)
    local nBasicDefs = BindNames(nBasicNames, rules.basics or {})

    -- union of all valid ult hero levels across every ult def, then deduplicate and sort.
    -- each ult still enforces its own cooldown internally via nextAllowed; opens up slots for any ult.
    local nUltSlotSet = {}
    for _, d in ipairs(nUltDefs) do
        for _, lvl in ipairs(UltLevelSlots(d.startLevel, d.cooldown, d.maxLevel, maxLvl)) do
            nUltSlotSet[lvl] = true
        end
    end

    local nUltSlots = {}
    for lvl in pairs(nUltSlotSet) do table.insert(nUltSlots, lvl) end
    table.sort(nUltSlots)

    -- assign ults
    local nUltEntries = {}
    if #nUltDefs > 0 then
        local assigned
        for _ = 1, 500 do
            local order = {}
            for _, d in ipairs(nUltDefs) do table.insert(order, d) end
            shuffle(order)
            assigned = AssignAbilities(nUltSlots, order)
            if assigned then break end
        end
        assert(assigned,
            'could not assign ultimates after 500 attempts. ' ..
            'check that startLevel + cooldown fit within heroLevelMax.')
        nUltEntries = assigned
    end

    -- basics, every hero level not occupied by an ult upgrade
    local nUltLevelSet = {}
    for _, e in ipairs(nUltEntries) do nUltLevelSet[e.level] = true end

    local nBasicSlots = {}
    for lvl = 1, maxLvl do
        if not nUltLevelSet[lvl] then table.insert(nBasicSlots, lvl) end
    end

    local nBasicEntries = {}
    if #nBasicDefs > 0 then
        local assigned
        for _ = 1, 500 do
            local order = {}
            for _, d in ipairs(nBasicDefs) do table.insert(order, d) end
            shuffle(order)
            assigned = AssignAbilities(nBasicSlots, order)
            if assigned then break end
        end
        assert(assigned,
            'could not assign basic abilities after 500 attempts. ' ..
            'check that startLevel, cooldown, and maxLevel fit within available hero levels.')
        nBasicEntries = assigned
    end

    -- merge and sort
    local slotted = {}
    for _, e in ipairs(nUltEntries)   do table.insert(slotted, e) end
    for _, e in ipairs(nBasicEntries) do table.insert(slotted, e) end
    table.sort(slotted, function(a, b) return a.level < b.level end)

    return slotted
end

local PRECACHE_STEP_DELAY = 0.03
local PRECACHE_TIMEOUT    = 8.0

local function ProcessPrecacheQueue()
    local tState = BuffPrecacheState
    if tState.busy then return end

    local sHeroName
    while #tState.queue > 0 do
        local sNext = table.remove(tState.queue, 1)
        tState.queued[sNext] = nil
        if not BuffPrecacheUnits[sNext] then
            sHeroName = sNext
            break
        end
    end

    if not sHeroName then return end

    BuffPrecacheUnits[sHeroName] = true
    tState.busy = true
    tState.token = (tState.token or 0) + 1
    local nMyToken = tState.token

    local function Finish(bTimedOut)
        if tState.token ~= nMyToken then return end
        tState.token = nMyToken + 1
        if tState.watchdog and Timers then
            Timers:RemoveTimer(tState.watchdog)
            tState.watchdog = nil
        end
        if bTimedOut then
            print('[SpellsMore] precache timed out for ' .. sHeroName .. ', continuing queue')
        else
            print(sHeroName .. ' is cached!')
        end
        tState.busy = false
        if #tState.queue > 0 then
            if Timers then
                Timers:CreateTimer(PRECACHE_STEP_DELAY, function()
                    ProcessPrecacheQueue()
                end)
            else
                ProcessPrecacheQueue()
            end
        end
    end

    -- Watchdog: prevent a dropped async callback from stalling the serial queue permanently.
    if Timers then
        tState.watchdog = Timers:CreateTimer(PRECACHE_TIMEOUT, function()
            Finish(true)
        end)
    end

    local ok, sErr = pcall(function()
        PrecacheUnitByNameAsync(sHeroName, function()
            Finish(false)
        end)
    end)
    if not ok then
        print('[SpellsMore] PrecacheUnitByNameAsync failed for ' .. sHeroName .. ': ' .. tostring(sErr))
        Finish(true)
    end
end

local function MarkLobbyHeroesPrecached(nTeams)
    if nTeams then
        for _, team in pairs({DOTA_TEAM_GOODGUYS, DOTA_TEAM_BADGUYS}) do
            for _, hHero in pairs(nTeams[team] or {}) do
                if hHero and not hHero:IsNull() then
                    BuffPrecacheUnits[hHero:GetUnitName()] = true
                end
            end
        end
    elseif HeroList and HeroList.GetAllHeroes then
        for _, hHero in ipairs(HeroList:GetAllHeroes()) do
            if hHero and not hHero:IsNull() then
                BuffPrecacheUnits[hHero:GetUnitName()] = true
            end
        end
    end
end

local function EnqueueUnitPrecache(sHeroName)
    if not sHeroName or sHeroName == '' then return end
    if BuffPrecacheUnits[sHeroName] or BuffPrecacheState.queued[sHeroName] then return end
    BuffPrecacheState.queued[sHeroName] = true
    BuffPrecacheState.queue[#BuffPrecacheState.queue + 1] = sHeroName
    ProcessPrecacheQueue()
end

local function PrecacheHeroSpells(hero, nTeams)
    if not hero or hero:IsNull() then return end
    MarkLobbyHeroesPrecached(nTeams)
    for _, sAbilityName in ipairs(hero.spellAddedNames or {}) do
        local sOwner = SpellOwnerByName[sAbilityName]
        if sOwner then
            EnqueueUnitPrecache(sOwner)
        end
    end
end

local function PrecacheSingleSpell(spell, nTeams)
    if not spell then return end
    MarkLobbyHeroesPrecached(nTeams)
    local sOwner = spell.owner or SpellOwnerByName[spell.name]
    if sOwner then
        EnqueueUnitPrecache(sOwner)
    end
end

-- having spells from a lobby hero is allowed; too much ban shrinks the pool
-- from the original author: picks from a list of eligible candidates (no repeats, uniform random if every score is 0),
-- and puts Shard/Scepter spells last, higher scores first
local function GetAbilityBuild(hero, nAbilityCount, hAbilityList, bAllowDuplicate)
    local tAbilityList = {}
    local tPickedHere = {}

    local function IsEligible(spell)
        if tPickedHere[spell] then return false end
        if not bAllowDuplicate and AbilityPickedList[spell] then return false end

        for i = 0, hero:GetAbilityCount() - 1 do
            local hAbility = hero:GetAbilityByIndex(i)
            if hAbility and IsIncompatible(hAbility:GetAbilityName(), spell.name) then return false end
        end

        for s, _ in pairs(tPickedHere) do if IsIncompatible(s.name, spell.name) then return false end end
        for s, _ in pairs(AbilityPickedList) do if IsIncompatible(s.name, spell.name) then return false end end

        return true
    end

    while #tAbilityList < nAbilityCount do
        local tCandidates, nTotal = {}, 0
        for spell, value in pairs(hAbilityList) do
            if IsEligible(spell) then
                table.insert(tCandidates, { spell = spell, value = value })
                nTotal = nTotal + value
            end
        end

        if #tCandidates == 0 then
            print('GetAbilityBuild: no eligible candidates left for ' .. hero:GetUnitName())
            break
        end

        local chosen
        if nTotal <= 0 then
            chosen = tCandidates[RandomInt(1, #tCandidates)].spell
        else
            local pAccum = 0
            local pRoll = RandomFloat(0, nTotal)
            for _, c in ipairs(tCandidates) do
                pAccum = pAccum + c.value
                if pRoll <= pAccum then chosen = c.spell break end
            end

            chosen = chosen or tCandidates[#tCandidates].spell
        end

        table.insert(tAbilityList, chosen)
        tPickedHere[chosen] = true
        AbilityPickedList[chosen] = true
    end

    local function IsNonBasic(spell)
        return HasFlag(spell.type, SPL.SPELL_AGHANIMS_SHARD)
            or HasFlag(spell.type, SPL.SPELL_AGHANIMS_SCEPTER)
    end

    -- by what scored hgher, push shard/scepter to the back
    if hAbilityList then
        table.sort(tAbilityList, function(a, b)
            local sa, sb = IsNonBasic(a), IsNonBasic(b)
            if sa ~= sb then return not sa end
            return hAbilityList[a] > hAbilityList[b]
        end)
    end

    return tAbilityList
end

-- pos-to-role relevance: which roles matter when picking for this pos
local posRoleRelevance = {
    [1] = { carry = 1.2, disabler = 0.5, durable = 0.5, escape = 0.5, initiator = 0.6, jungler = 0.4, nuker = 0.8, support = 0.2, pusher = 0.8, healer = 0.0 },
    [2] = { carry = 0.7, disabler = 0.6, durable = 0.3, escape = 0.6, initiator = 0.8, jungler = 0.2, nuker = 1.0, support = 0.3, pusher = 0.5, healer = 0.2 },
    [3] = { carry = 0.4, disabler = 0.8, durable = 1.0, escape = 0.5, initiator = 0.9, jungler = 0.2, nuker = 0.5, support = 0.5, pusher = 0.4, healer = 0.2 },
    [4] = { carry = 0.2, disabler = 1.3, durable = 0.3, escape = 0.4, initiator = 0.6, jungler = 0.1, nuker = 0.6, support = 1.3, pusher = 0.3, healer = 0.4 },
    [5] = { carry = 0.2, disabler = 1.3, durable = 0.3, escape = 0.4, initiator = 0.5, jungler = 0.1, nuker = 0.6, support = 1.3, pusher = 0.3, healer = 0.6 },
}
-- active spells that are rolled like passives: they need no hotkey (Borrowed Time triggers by itself, Thundergod's
-- Wrath is cast rarely and stays click-only) and may be picked where a passive spell is wanted
local PASSIVE_LIKE_SPELLS = {
    ['abaddon_borrowed_time']  = true,
    ['zuus_thundergods_wrath'] = true,
}

-- Orb effects (auto-cast attack modifiers) count as passive too: they need no hotkey, auto-cast is toggled with a
-- right click. The known orbs are listed; any other ability whose KV behavior is AUTOCAST + ATTACK is an orb as well.
-- Not orbs (still rolled as normal spells): Tar Bomb, Split Shot, Phantom Edge, Pulse Nova, Saltwater Shiv.
local ORB_SPELLS = {
    ['ancient_apparition_chilling_touch'] = true,
    ['clinkz_searing_arrows']             = true,
    ['drow_ranger_frost_arrows']          = true,
    ['enchantress_impetus']               = true,
    ['huskar_burning_spear']              = true,
    ['jakiro_liquid_fire']                = true,
    ['obsidian_destroyer_arcane_orb']     = true,
    ['silencer_glaives_of_wisdom']        = true,
    ['viper_poison_attack']               = true,
}

local tOrbKVCache = {}
local function IsOrbSpellName(sAbilityName)
    if ORB_SPELLS[sAbilityName] then return true end

    if tOrbKVCache[sAbilityName] == nil then
        local bOrb = false
        if GetAbilityKeyValuesByName then
            local ok, tKV = pcall(GetAbilityKeyValuesByName, sAbilityName)
            if ok and type(tKV) == 'table' and type(tKV['AbilityBehavior']) == 'string' then
                bOrb = string.find(tKV['AbilityBehavior'], 'DOTA_ABILITY_BEHAVIOR_AUTOCAST', 1, true) ~= nil
                   and string.find(tKV['AbilityBehavior'], 'DOTA_ABILITY_BEHAVIOR_ATTACK', 1, true) ~= nil
            end
        end
        tOrbKVCache[sAbilityName] = bOrb
    end
    return tOrbKVCache[sAbilityName]
end

-- spells that need no hotkey: PASSIVE_LIKE_SPELLS and the orbs (a real passive is checked on the ability itself)
local function IsPassiveLikeName(sAbilityName)
    return PASSIVE_LIKE_SPELLS[sAbilityName] == true or IsOrbSpellName(sAbilityName)
end

-- is the spell a passive? read from the ability KV data, so it works before the spell is added to the hero.
-- bStrict: real passives only (not PASSIVE_LIKE_SPELLS or orbs)
local bWarnedNoKV = false
local function IsPassiveSpellName(sAbilityName, bStrict)
    if not bStrict and IsPassiveLikeName(sAbilityName) then return true end

    if not GetAbilityKeyValuesByName then
        if not bWarnedNoKV then
            bWarnedNoKV = true
            print('[SpellsMore] GetAbilityKeyValuesByName is not available; cannot guarantee a passive spell')
        end
        return false
    end

    local ok, tKV = pcall(GetAbilityKeyValuesByName, sAbilityName)
    if ok and type(tKV) == 'table' and type(tKV['AbilityBehavior']) == 'string' then
        return string.find(tKV['AbilityBehavior'], 'DOTA_ABILITY_BEHAVIOR_PASSIVE', 1, true) ~= nil
    end

    return false
end

-- 'shard' / 'scepter' if the ability is granted by that Aghanim upgrade (from the ability KV), else nil
local function GetUpgradeKind(sAbilityName)
    if not GetAbilityKeyValuesByName then return nil end
    local ok, tKV = pcall(GetAbilityKeyValuesByName, sAbilityName)
    if ok and type(tKV) == 'table' then
        if tostring(tKV['IsGrantedByShard']) == '1' then return 'shard' end
        if tostring(tKV['IsGrantedByScepter']) == '1' then return 'scepter' end
    end
    return nil
end

-- weighted random passive spell from hPool (spell -> score) that is compatible with the hero and with the
-- spells in tKeep (the new spells that stay); nil if there is none
local function PickPassiveSpell(hero, hPool, tKeep)
    local tCandidates, nTotal = {}, 0
    for spell, value in pairs(hPool) do
        if value > 0 and IsPassiveSpellName(spell.name) and not hero:HasAbility(spell.name) then
            local bOk = true

            for i = 1, #tKeep do
                if tKeep[i] == spell or IsIncompatible(tKeep[i].name, spell.name) then bOk = false end
            end
            for i = 0, hero:GetAbilityCount() - 1 do
                local hAbility = hero:GetAbilityByIndex(i)
                if hAbility and IsIncompatible(hAbility:GetAbilityName(), spell.name) then bOk = false break end
            end
            for sPicked, _ in pairs(AbilityPickedList) do
                if type(sPicked) == 'table' and IsIncompatible(sPicked.name, spell.name) then bOk = false break end
            end

            if bOk then
                tCandidates[#tCandidates + 1] = { spell = spell, value = value }
                nTotal = nTotal + value
            end
        end
    end

    if #tCandidates == 0 then return nil end

    local nRoll, nAccum, tPicked = RandomFloat(0, nTotal), 0, tCandidates[#tCandidates].spell
    for i = 1, #tCandidates do
        nAccum = nAccum + tCandidates[i].value
        if nRoll <= nAccum then tPicked = tCandidates[i].spell break end
    end

    AbilityPickedList[tPicked] = true
    return tPicked
end

-- at least one of the new spells (2 basic + 1 ultimate) must be passive.
-- if none is, the lowest-scoring basic is replaced by a passive spell from the basic pool.
local function EnsurePassiveSpell(hero, basicAbilities, ultimateAbilities, hBasicPool)
    if #basicAbilities == 0 then return end

    for i = 1, #basicAbilities do
        if IsPassiveSpellName(basicAbilities[i].name) then return end
    end
    for i = 1, #ultimateAbilities do
        if IsPassiveSpellName(ultimateAbilities[i].name) then return end
    end

    -- the basic that gets replaced: lowest score
    local nReplace, nLowest = 1, math.huge
    for i = 1, #basicAbilities do
        local nScore = hBasicPool[basicAbilities[i]] or 0
        if nScore < nLowest then nReplace, nLowest = i, nScore end
    end

    local tKeep = {}
    for i = 1, #basicAbilities do
        if i ~= nReplace then tKeep[#tKeep + 1] = basicAbilities[i] end
    end
    for i = 1, #ultimateAbilities do tKeep[#tKeep + 1] = ultimateAbilities[i] end

    local tPicked = PickPassiveSpell(hero, hBasicPool, tKeep)
    if not tPicked then
        print('[SpellsMore] no passive spell available for ' .. hero:GetUnitName())
        return
    end

    basicAbilities[nReplace] = tPicked
end

local function IsHumanHero(hero)
    local nPlayerID = hero:GetPlayerOwnerID()
    return nPlayerID ~= nil and nPlayerID >= 0 and not PlayerResource:IsFakeClient(nPlayerID)
end

-- Humans can sit in any slot, so their slot position says nothing about how the hero is played.
-- true: humans pick spells by the hero's own roles (GetRoleRelevance / GetClickerRole below).
-- false: humans pick by their slot position, like bots.
local HUMAN_SPELLS_IGNORE_POSITION = true

local function UsesPosition(hero)
    return not HUMAN_SPELLS_IGNORE_POSITION or not IsHumanHero(hero)
end

-- role weights for humans come from the hero's own roles: 0.2 for a role the hero lacks, up to 1.2 for
-- its strongest role (the same range as posRoleRelevance).
local function GetRoleRelevance(hero, nPos)
    if UsesPosition(hero) then return posRoleRelevance[nPos] end

    local tHeroRoles = Role['hero_roles'][hero:GetUnitName()]
    local nMax = 0
    for r, _ in pairs(posRoleRelevance[1]) do
        nMax = math.max(nMax, tHeroRoles[r] or 0)
    end

    local tRelevance = {}
    for r, _ in pairs(posRoleRelevance[1]) do
        tRelevance[r] = 0.2 + (nMax > 0 and (tHeroRoles[r] or 0) / nMax or 0)
    end
    return tRelevance
end

-- is this a support hero? Which of the five positions fits the hero's roles best (the same posRoleRelevance table
-- the spell scoring uses): position 4 or 5 = support. Works for humans too, who have no fixed position.
local function IsSupportHero(hero)
    local tHeroRoles = Role['hero_roles'] and Role['hero_roles'][hero:GetUnitName()]
    if not tHeroRoles then return false end

    local nBestPos, nBestScore = 1, -1
    for nPos = 1, 5 do
        local nScore = 0
        for r, nRelevance in pairs(posRoleRelevance[nPos]) do
            nScore = nScore + (tHeroRoles[r] or 0) * nRelevance
        end
        if nScore > nBestScore then nBestPos, nBestScore = nPos, nScore end
    end
    return nBestPos >= 4
end

-- the hero's clicker type ({r, c}); humans: right-clicker/caster if the hero is one in any position
local function GetClickerRole(hero, nPos)
    -- newer aba_role.lua keeps it under ['other']; older ones at the top level of the hero's roles
    local tHeroRoles = Role['hero_roles'][hero:GetUnitName()]
    local tClicker = (tHeroRoles['other'] and tHeroRoles['other']['clicker']) or tHeroRoles['clicker']
    if UsesPosition(hero) then return tClicker[nPos] end

    local tRole = { r = 0, c = 0 }
    for i = 1, 5 do
        if tClicker[i] then
            if tClicker[i].r == 1 then tRole.r = 1 end
            if tClicker[i].c == 1 then tRole.c = 1 end
        end
    end
    return tRole
end

local function GetSpellScore(spell, hero, nTeam)
    if not hero then return 0 end
    if not spell or spell == '' then return 0 end

    local sHeroName = hero:GetUnitName()
    local nPos = Helper.GetPosition(hero, nTeam)

    local totalRole = {}
    local score = 0

    if Role['hero_roles'] and Role['hero_roles'][sHeroName] then
        for role1, v1 in pairs(Role['hero_roles'][sHeroName]) do
            if type(v1) == 'number' then
                if totalRole[role1] == nil then totalRole[role1] = 0 end
                totalRole[role1] = totalRole[role1] + v1
                for role2, v2 in pairs(spell.tags) do
                    if type(v2) == 'number' then
                        if role1 == role2 then totalRole[role1] = totalRole[role1] + v2 end
                    end
                end
            end
        end

        for r, v in pairs(GetRoleRelevance(hero, nPos)) do
            local heroVal = totalRole[r] or 0
            score = score + heroVal * v
        end

        local tagSum = 0
        for _, v in pairs(totalRole) do tagSum = tagSum + v end
        score = score^2 / math.max(tagSum, 1)
    end

    return score
end

local function IsRangedAttacker(hUnit)
    if hUnit:Script_GetAttackRange() <= 300 and hUnit:GetUnitName() ~= 'npc_dota_hero_templar_assassin' then
        return false
    end
    return true
end

local function SetAbilityLevel(hUnit, sAbilityName, nLevel)
    local abilityCount = hUnit:GetAbilityCount()
    for i = abilityCount - 1, 0, -1 do
        local hAbility = hUnit:GetAbilityByIndex(i)
        if hAbility and hAbility:GetAbilityName() == sAbilityName then
            hAbility:SetLevel(nLevel)
        end
    end
end

local function SetAbilityActivated(hUnit, sAbilityName, bActivate)
    local abilityCount = hUnit:GetAbilityCount()
    for i = abilityCount - 1, 0, -1 do
        local hAbility = hUnit:GetAbilityByIndex(i)
        if hAbility and hAbility:GetAbilityName() == sAbilityName then
            hAbility:SetActivated(bActivate)
        end
    end
end

local function SetAbilityHidden(hUnit, sAbilityName, bHidden)
    local abilityCount = hUnit:GetAbilityCount()
    for i = abilityCount - 1, 0, -1 do
        local hAbility = hUnit:GetAbilityByIndex(i)
        if hAbility and hAbility:GetAbilityName() == sAbilityName then
            hAbility:SetHidden(bHidden)
        end
    end
end

-- Dota only binds hotkeys (Q W E D F R) to ability slots 0-5.
-- AddAbility puts the new spell after the hero's talents, so it has no hotkey (click only).
-- To give it one, swap it into a slot in 0-5 that is not really used for casting:
--   1) a 'generic_hidden' placeholder (heroes with fewer than 6 abilities, usually D/F)
--   2) a hidden Aghanim's Shard/Scepter ability
--   3) a passive hero ability (innates like Lion's to_hell_and_back, Counter Helix, ...); a passive can't be
--      cast, so its hotkey is passed to the new active spell. Passive NEW spells get no slot at all.
--   New BASIC spells prefer the passive slots on Q/W/E; the ultimate takes what is left (D/F first).
--   The hero's own active abilities always keep their original hotkeys (e.g. Take Aim stays on E);
--   only passive slots are handed to new spells.
-- The displaced ability keeps its hidden/activated state and keeps working (passives and
-- upgrades don't need a slot); it just moves to the end of the list with no hotkey.
-- Hero sub-abilities that the game shows/hides itself (e.g. Morphling) are never touched.
-- set to true to print what sits in each hotkey slot (D/F = slots 3/4) to the console
local DEBUG_HOTKEY_SLOTS = false

-- heroes (also bots) whose spell picks and slot layout are always reported to the chat, even when
-- DEBUG_HOTKEY_SLOTS is false. Used to find out why a hero does not get an expected spell.
local DEBUG_CHAT_HEROES = {
    ['npc_dota_hero_bane'] = true,
}

-- prints to the console, and also to the in-game chat for human players (no console needed)
local function DebugSay(hero, sMsg)
    local bListed = DEBUG_CHAT_HEROES[hero:GetUnitName()] == true
    if not DEBUG_HOTKEY_SLOTS and not bListed then return end
    print('[SpellsMore] ' .. sMsg)
    local nPlayerID = hero:GetPlayerOwnerID()
    if bListed or (nPlayerID and nPlayerID >= 0 and not PlayerResource:IsFakeClient(nPlayerID)) then
        GameRules:SendCustomMessage('[SpellsMore] ' .. sMsg, 0, 0)
    end
end

local function PrintHotkeySlots(hero, sLabel)
    if not DEBUG_HOTKEY_SLOTS and not DEBUG_CHAT_HEROES[hero:GetUnitName()] then return end
    local t = {}
    for i = 0, 5 do
        local hAbility = hero:GetAbilityByIndex(i)
        if hAbility then
            local sName = string.gsub(hAbility:GetAbilityName(), '^' .. string.gsub(string.gsub(hero:GetUnitName(), 'npc_dota_hero_', ''), '%-', '%%-') .. '_', '')
            t[#t + 1] = string.format('[%d]%s%s%s', i, sName, hAbility:IsHidden() and '(h)' or '', hAbility:IsPassive() and '(p)' or '')
        else
            t[#t + 1] = string.format('[%d]nil', i)
        end
    end
    DebugSay(hero, string.format('%s %s: %s', string.gsub(hero:GetUnitName(), 'npc_dota_hero_', ''), sLabel, table.concat(t, ' ')))
end

local function IsShardOrScepterAbility(sAbilityName)
    for _, spell in pairs(SPL['SpellsMap']) do
        if spell and spell.name == sAbilityName
        and (HasFlag(spell.type, SPL.SPELL_AGHANIMS_SHARD) or HasFlag(spell.type, SPL.SPELL_AGHANIMS_SCEPTER))
        then
            return true
        end
    end
    return false
end

-- hidden passives that are still locked (level 0: Shard/Scepter abilities such as Gyrocopter's Side Gunner or
-- Nyx's Neuro-Sting). A hotkey belongs to a slot, and only slots 0-5 are shown, so such an ability can't be in
-- the bar and give its key to a new spell at the same time.
-- true: a new spell uses the slot until the upgrade unlocks; then the upgrade is swapped back into its slot
--       (so it is in the UI) and that new spell becomes click-only. Not verified in game.
-- false: locked passives keep their slot, their key is unused, the new spell stays click-only.
local ALLOW_DISPLACE_LOCKED_PASSIVES = true

-- a passive can't be cast, so it never needs a hotkey: visible ones (innates, Counter Helix, ...) waste it,
-- and hidden ones that are already active (e.g. Gyrocopter's Afterburner, level 1) are not shown anyway
local function IsPassiveSlotAbility(hAbility)
    local sName = hAbility:GetAbilityName()
    if sName == 'generic_hidden' or not hAbility:IsPassive() then return false end

    -- '<hero>_empty1', '<hero>_empty2': slots the game fills itself while playing (Doom's Devour puts the eaten
    -- creep's spells there; Invoker, Rubick, ...). They look like passives, but must never be given to a new spell.
    if string.find(sName, '_empty%d+$') then return false end
    if hAbility:IsHidden() and hAbility:GetLevel() == 0 and not ALLOW_DISPLACE_LOCKED_PASSIVES then return false end
    return true
end

local function GetAbilityIndex(hero, sName)
    for i = 0, hero:GetAbilityCount() - 1 do
        local hAbility = hero:GetAbilityByIndex(i)
        if hAbility and not hAbility:IsNull() and hAbility:GetAbilityName() == sName then return i end
    end
    return -1
end

-- false: a hero's hidden Shard/Scepter spell (Lina's Flame Cloak, Nyx's Burrow, ...) is never displaced, so it
-- shows up with its original hotkey when the upgrade is bought. New spells may then stay click-only.
-- true: use those slots as a last resort; the upgrade spell can then disappear once unlocked.
local ALLOW_UPGRADE_SLOT_DISPLACEMENT = false

-- how many castable new spells a human hero may keep without a hotkey (click only). Console binds such as
-- 'dota_ability_execute' are blocked, so 0: a castable spell that gets no slot is replaced by a passive spell.
local MAX_CLICK_ONLY_SPELLS = 0

-- support heroes pick their ultimate FIRST and give it a hotkey first, so it has a good chance of staying an active
-- spell (with few free keys the basics used to take them, and a key-less ultimate was turned into a passive).
-- The basics come after: the ones that get no key become passive spells. Other heroes are unchanged.
local ULT_FIRST_FOR_SUPPORTS = true

-- names of abilities that can be swapped out of a hotkey slot, best first
-- tTaken: spells we already moved into a hotkey slot (never displaced) + the '__ghBlocked' flag
-- bPreferQWE: new BASIC spells take the passive slots on Q/W/E first (the easiest keys), then the rest
local function GetFreeHotkeySlotNames(hero, tTaken, bPreferQWE)
    local tNames, tSeen = {}, {}

    local function AddPassiveSlots(tSlots)
        for _, i in ipairs(tSlots) do
            local hSlot = hero:GetAbilityByIndex(i)
            if hSlot then
                local sSlotName = hSlot:GetAbilityName()
                if not tSeen[sSlotName] and not tTaken[sSlotName] and IsPassiveSlotAbility(hSlot) then
                    tSeen[sSlotName] = true
                    tNames[#tNames + 1] = sSlotName
                end
            end
        end
    end

    -- 1) basics: passives on Q/W/E
    if bPreferQWE then AddPassiveSlots({0, 1, 2}) end

    -- 2) empty placeholders. SwapAbilities finds abilities BY NAME, and a hero can have several
    --    'generic_hidden' (Earthshaker: D and F), so only one of them can be reached reliably.
    --    GiveHotkeySlot verifies the swap and sets '__ghBlocked' when it hits the wrong one.
    if not tTaken['__ghBlocked'] then
        for i = 0, 5 do
            local hSlot = hero:GetAbilityByIndex(i)
            if hSlot and hSlot:GetAbilityName() == 'generic_hidden' then
                tNames[#tNames + 1] = 'generic_hidden'
                break
            end
        end
    end

    -- 3) remaining passive abilities (innates, passive spells); D/F before Q/W/E/R for the ultimate
    if bPreferQWE then
        AddPassiveSlots({3, 4, 5, 0, 1, 2})
    else
        AddPassiveSlots({3, 4, 0, 1, 2, 5})
    end

    -- 4) hidden shard/scepter abilities (off by default: they are real spells once the upgrade is bought, and
    --    the engine won't show them again once they have been moved past slot 5, e.g. Lina's Flame Cloak)
    if ALLOW_UPGRADE_SLOT_DISPLACEMENT then
        for i = 0, 5 do
            local hSlot = hero:GetAbilityByIndex(i)
            if hSlot and hSlot:IsHidden() then
                local sSlotName = hSlot:GetAbilityName()
                if sSlotName ~= 'generic_hidden' and not tTaken[sSlotName] and IsShardOrScepterAbility(sSlotName) then
                    tNames[#tNames + 1] = sSlotName
                end
            end
        end
    end

    return tNames
end

-- SwapAbilities finds abilities by NAME and always takes the LAST 'generic_hidden'. Every swap with a placeholder
-- parks the displaced placeholder outside the bar (where the new spell used to be), and from then on that copy is
-- the one that gets picked. Removing the copies outside the bar (exact handles) keeps the placeholders inside the
-- bar reachable, one after the other. Never remove the ones inside the bar: AddAbility does not refill an empty
-- slot (it adds after the last ability), so that key would stay without an ability for the rest of the game.
local function RemoveOutsidePlaceholders(hero)
    for i = hero:GetAbilityCount() - 1, 6, -1 do
        local hAbility = hero:GetAbilityByIndex(i)
        if hAbility and hAbility:GetAbilityName() == 'generic_hidden' then
            hero:RemoveAbilityByHandle(hAbility)
        end
    end
end

-- DIAGNOSTIC ONLY (nothing is changed): report every slot that points at the same ability after SetAbilityByIndex,
-- to find out whether it leaves a copy on the old slot. Removing such a copy by deleting abilities left dangling
-- slots behind and broke the script, so it is not touched.
local function ReportAbilityCopies(hero, hAbility)
    local tSlots = {}
    for i = 0, hero:GetAbilityCount() - 1 do
        local hSlot = hero:GetAbilityByIndex(i)
        if hSlot and hSlot == hAbility then tSlots[#tSlots + 1] = i end
    end
    if #tSlots > 1 then
        local sMsg = string.format('[SpellsMore] %s sits on %d slots after SetAbilityByIndex: %s',
            hAbility:GetAbilityName(), #tSlots, table.concat(tSlots, ', '))
        print(sMsg)
        GameRules:SendCustomMessage(sMsg, 0, 0)
    end
end

-- put an ability on a key that has NO ability at all (nil). SwapAbilities needs two abilities and AddAbility only
-- adds after the last one, so neither can fill such a slot; SetAbilityByIndex can. Returns true if the ability
-- really sits on that slot afterwards. Hidden/activated flags are put back as they were.
local function SetAbilityOnEmptyKey(hero, hAbility, nSlot)
    local sName = hAbility:GetAbilityName()
    local bHidden, bActivated = hAbility:IsHidden(), hAbility:IsActivated()

    local ok = pcall(function() hero:SetAbilityByIndex(hAbility, nSlot) end)
    local bPlaced = ok and GetAbilityIndex(hero, sName) == nSlot

    if bPlaced then ReportAbilityCopies(hero, hAbility) end

    hAbility:SetHidden(bHidden); hAbility:SetActivated(bActivated)
    return bPlaced
end

-- the first key inside the bar that has no ability at all, or nil
local function FindEmptyKey(hero)
    for i = 0, 5 do
        if hero:GetAbilityByIndex(i) == nil then return i end
    end
    return nil
end

-- returns 'OK', 'NO-SLOT' (stays click-only), 'PASSIVE' (no hotkey needed) or 'MISSING'
local function GiveHotkeySlot(hero, sAbilityName, tTaken, bPreferQWE)
    local hNew = hero:FindAbilityByName(sAbilityName)
    if not hNew then return 'MISSING' end

    -- a passive spell can't be cast, so don't spend a hotkey slot on it
    if hNew:IsPassive() or IsPassiveLikeName(sAbilityName) then return 'PASSIVE' end

    -- AddAbility may already have put it into a freed placeholder slot
    local nIdx = GetAbilityIndex(hero, sAbilityName)
    if nIdx <= 5 then
        -- a basic spell sitting on D/F moves onto a passive's Q/W/E key if there is one (both stay in the bar)
        if bPreferQWE and nIdx > 2 then
            for _, i in ipairs({0, 1, 2}) do
                local hSlot = hero:GetAbilityByIndex(i)
                if hSlot and not tTaken[hSlot:GetAbilityName()] and IsPassiveSlotAbility(hSlot) then
                    local sSlotName = hSlot:GetAbilityName()
                    local bSlotHidden, bSlotActivated = hSlot:IsHidden(), hSlot:IsActivated()
                    local bNewHidden, bNewActivated = hNew:IsHidden(), hNew:IsActivated()
                    hero:SwapAbilities(sSlotName, sAbilityName, true, true)
                    hSlot:SetHidden(bSlotHidden); hSlot:SetActivated(bSlotActivated)
                    hNew:SetHidden(bNewHidden);   hNew:SetActivated(bNewActivated)
                    break
                end
            end
        end
        tTaken[sAbilityName] = true
        return 'OK'
    end

    local bNewHidden, bNewActivated = hNew:IsHidden(), hNew:IsActivated()

    -- a key with no ability at all (7.42): put the spell there, it costs the hero nothing. A basic still prefers
    -- a passive on Q/W/E when there is one.
    local bPassiveOnQWE = false
    if bPreferQWE then
        for _, i in ipairs({0, 1, 2}) do
            local hSlot = hero:GetAbilityByIndex(i)
            if hSlot and not tTaken[hSlot:GetAbilityName()] and IsPassiveSlotAbility(hSlot) then bPassiveOnQWE = true end
        end
    end
    local nEmptyKey = FindEmptyKey(hero)
    if nEmptyKey and not bPassiveOnQWE and SetAbilityOnEmptyKey(hero, hNew, nEmptyKey) then
        if string.find(sAbilityName, 'invoker_') then SetAbilityActivated(hero, sAbilityName, false) end
        tTaken[sAbilityName] = true
        return 'OK'
    end

    for _, sSlotName in ipairs(GetFreeHotkeySlotNames(hero, tTaken, bPreferQWE)) do
        local hDisplaced = hero:FindAbilityByName(sSlotName)
        local bDisplacedHidden = hDisplaced and hDisplaced:IsHidden()
        local bDisplacedActivated = hDisplaced and hDisplaced:IsActivated()

        hero:SwapAbilities(sSlotName, sAbilityName, false, true)

        -- SwapAbilities toggles enable state; put the displaced ability back how it was
        if sSlotName ~= 'generic_hidden' and hDisplaced then
            hDisplaced:SetHidden(bDisplacedHidden)
            hDisplaced:SetActivated(bDisplacedActivated)
        end

        -- verify: the new spell must really be in a hotkey slot now
        if GetAbilityIndex(hero, sAbilityName) <= 5 then
            -- a hidden passive (Shard/Scepter ability) was moved out: remember it, so it can be brought back
            -- into the bar when it unlocks (the engine can't unhide an ability that sits past slot 5)
            if hDisplaced and bDisplacedHidden and sSlotName ~= 'generic_hidden' and hDisplaced:IsPassive()
            and hDisplaced:GetLevel() == 0 then
                hero.spellDisplacedUpgrades = hero.spellDisplacedUpgrades or {}
                hero.spellDisplacedUpgrades[sSlotName] = {
                    spell   = sAbilityName,
                    kind    = GetUpgradeKind(sSlotName),
                    scepter = hero:HasScepter(),
                    shard   = hero:HasModifier('modifier_item_aghanims_shard'),
                }
            end

            if DEBUG_HOTKEY_SLOTS and hDisplaced and sSlotName ~= 'generic_hidden' then
                DebugSay(hero, string.format('displaced %s: level=%d hidden=%s activated=%s',
                    sSlotName, hDisplaced:GetLevel(), tostring(hDisplaced:IsHidden()), tostring(hDisplaced:IsActivated())))
            end

            -- keep invoker spells locked until they are leveled
            if string.find(sAbilityName, 'invoker_') then
                SetAbilityActivated(hero, sAbilityName, false)
            end

            if sSlotName == 'generic_hidden' then RemoveOutsidePlaceholders(hero) end

            tTaken[sAbilityName] = true
            return 'OK'
        end

        -- the swap hit another 'generic_hidden' outside the hotkey slots; stop using placeholders
        if sSlotName == 'generic_hidden' then
            tTaken['__ghBlocked'] = true
        end

        -- a swap that missed leaves the new spell hidden: the engine refuses to show it past slot 5
        -- ("trying to unhide in a slot > 5"). Put its flags back, or a spell without a key would vanish.
        hNew:SetHidden(bNewHidden)
        hNew:SetActivated(bNewActivated)
    end

    return 'NO-SLOT'
end

-- how many basic/ultimate (kim level 30 ceiling, cooldown, lag, memory)
local COUNT_BASIC    = 2
local COUNT_ULTIMATE = 1
-- should match above count
local rules = {
    heroLevelMax = 30,
    basics = {
        { maxLevel = 4, startLevel = 4, cooldown = 2 },
        { maxLevel = 4, startLevel = 7, cooldown = 2 },
    },
    ults = {
        { maxLevel = 3, startLevel = 11, cooldown = 4 },
        -- second ultimate (bots): interleaves with the first, 13/17/21 next to 11/15/19
        { maxLevel = 3, startLevel = 13, cooldown = 4 },
    },
}

-- how many ultimates each BOT gets (humans always get COUNT_ULTIMATE). 1 = the usual 2 basic + 1 ultimate;
-- 2 = 2 basic + 2 ultimate (the 'omgult' mode in Buff.lua sets this). Never more than there are rules.ults entries.
SM.botUltimateCount = COUNT_ULTIMATE
function SM.SetBotUltimateCount(nCount)
    SM.botUltimateCount = math.max(COUNT_ULTIMATE, math.min(tonumber(nCount) or COUNT_ULTIMATE, #rules.ults))
end

SM.enabled = string.find(BuffActiveMode or '', '^omg') ~= nil
function SM.SetEnabled(bEnabled)
    SM.enabled = (bEnabled == true)
end

SM.rerollOnDeath = string.find(BuffActiveMode or '', '^omgra') ~= nil
function SM.SetRerollOnDeath(bEnabled)
    SM.rerollOnDeath = (bEnabled == true)
end

-- Normal OMG modes defer precaching until a hero locks in its extra spells; OMGRA re-rolls on every death.
local function IsDeferredPrecacheMode()
    return not SM.rerollOnDeath
end

function SM.IsDeferredPrecacheMode()
    return IsDeferredPrecacheMode()
end

local fPreviousTime = -math.huge

-- When the Aghanim upgrade that grants a displaced passive is bought:
--  * the engine tried to unlock it while it sat past slot 5 and could not (it stays level 0 and hidden), so
--  * swap it back into the hotkey slot it came from (the new spell that took the slot becomes click-only), and
--  * unlock it ourselves (level 1, visible), like the engine would have.
local function RestoreUnlockedUpgrades(hero)
    if not hero.spellDisplacedUpgrades then return end

    local bScepter = hero:HasScepter()
    local bShard = hero:HasModifier('modifier_item_aghanims_shard')

    for sUpgrade, tInfo in pairs(hero.spellDisplacedUpgrades) do
        local hUpgrade = hero:FindAbilityByName(sUpgrade)
        if not hUpgrade or hUpgrade:IsNull() then
            hero.spellDisplacedUpgrades[sUpgrade] = nil
        else
            local bUnlockedByEngine = hUpgrade:GetLevel() > 0
            local bBought = (tInfo.kind == 'scepter' and bScepter and not tInfo.scepter)
                         or (tInfo.kind == 'shard' and bShard and not tInfo.shard)

            if bUnlockedByEngine or bBought then
                hero.spellDisplacedUpgrades[sUpgrade] = nil

                local sSpell
                if GetAbilityIndex(hero, sUpgrade) > 5 then
                    -- the new spell that took its slot; fall back to the last new spell still in the bar
                    sSpell = tInfo.spell
                    local hSpell = hero:FindAbilityByName(sSpell)
                    if not hSpell or GetAbilityIndex(hero, sSpell) > 5 then
                        sSpell, hSpell = nil, nil
                        for _, sName in ipairs(hero.spellAddedNames or {}) do
                            local hCandidate = hero:FindAbilityByName(sName)
                            if hCandidate and not hCandidate:IsPassive() and not IsPassiveLikeName(sName) and GetAbilityIndex(hero, sName) <= 5 then
                                sSpell, hSpell = sName, hCandidate
                            end
                        end
                    end

                    if hSpell then
                        local bActivated = hSpell:IsActivated()
                        hero:SwapAbilities(sUpgrade, sSpell, true, false)
                        hSpell:SetHidden(false); hSpell:SetActivated(bActivated)
                    end
                end

                -- unlock it ourselves if the engine could not
                if hUpgrade:GetLevel() == 0 then
                    hUpgrade:UpgradeAbility(true)
                    if hUpgrade:GetLevel() == 0 then hUpgrade:SetLevel(1) end
                end
                hUpgrade:SetHidden(false)
                hUpgrade:SetActivated(true)

                DebugSay(hero, string.format('%s unlocked and moved back into the bar (%s is click-only now), level=%d',
                    sUpgrade, tostring(sSpell), hUpgrade:GetLevel()))
            end
        end
    end
end

-- helper abilities some spells need (added after all spells, so they don't take a hotkey slot)
local SPELL_HELPERS = {
    ['bristleback_bristleback'] = 'bristleback_quill_spray',
    ['drow_ranger_multishot']   = 'drow_ranger_frost_arrows',
    ['zuus_lightning_hands']    = 'zuus_arc_lightning',
    ['luna_eclipse']            = 'luna_lucent_beam',
}

local function AddNewSpell(hero, sAbilityName, bBasic, tHelpers)
    if hero:HasAbility(sAbilityName) then return end
    hero:AddAbility(sAbilityName)

    if bBasic then
        -- un-hide, general (some spells come hidden)
        SetAbilityHidden(hero, sAbilityName, false)

        -- invoker spells start at level 1, de-activate it first
        if string.find(sAbilityName, 'invoker_') then
            SetAbilityHidden(hero, sAbilityName, false)
            SetAbilityActivated(hero, sAbilityName, false)
        end

        -- un-hide; shards/scepters
        for _, spell in pairs(SPL['SpellsMap']) do
            if spell and spell.name == sAbilityName then
                if HasFlag(spell.type, SPL.SPELL_AGHANIMS_SHARD)
                or HasFlag(spell.type, SPL.SPELL_AGHANIMS_SCEPTER)
                then
                    SetAbilityHidden(hero, sAbilityName, false)
                end
            end
        end
    end

    if SPELL_HELPERS[sAbilityName] and (bBasic or sAbilityName == 'luna_eclipse') then
        tHelpers[#tHelpers + 1] = SPELL_HELPERS[sAbilityName]
    end
end

local function AddHelperAbilities(hero, tHelpers)
    for _, sHelper in ipairs(tHelpers) do
        -- the helper may have been rolled as a spell itself (Frost Arrows); keep that one usable
        if not hero:HasAbility(sHelper) then
            hero:AddAbility(sHelper)
            SetAbilityLevel(hero, sHelper, 4)
            SetAbilityActivated(hero, sHelper, false)
        end
    end
end

local function RemoveNewSpell(hero, sAbilityName)
    hero:RemoveAbility(sAbilityName)
    local sHelper = SPELL_HELPERS[sAbilityName]
    if sHelper and hero:HasAbility(sHelper) then hero:RemoveAbility(sHelper) end
end

-- OMGRefresh (bots/Buff/mode/refresh.lua) bumps BuffSpellRefreshGen; every hero whose spells were handed out
-- under an older value gets them removed and re-rolled. A global, so it survives script_reload_code.
local nPickedListGen = BuffSpellRefreshGen or 0

-- undo InitMoreSpells: put the hero's own abilities back into the hotkey slots they started in, then remove
-- the new spells (+ helpers). The freed slots are filled again by AddAbility on the next roll.
local function RemoveAddedSpells(hero)
    local tOrig = hero.spellOrigSlots or {}
    for i = 0, 5 do
        local sOrig = tOrig[i]
        local hCur = hero:GetAbilityByIndex(i)
        if sOrig and sOrig ~= 'generic_hidden' and hCur then
            local sCur = hCur:GetAbilityName()
            local hOrig = hero:FindAbilityByName(sOrig)
            -- SwapAbilities finds abilities by name, so never swap a 'generic_hidden'
            if hOrig and sCur ~= sOrig and sCur ~= 'generic_hidden' then
                local bOrigHidden, bOrigActivated = hOrig:IsHidden(), hOrig:IsActivated()
                local bCurHidden, bCurActivated = hCur:IsHidden(), hCur:IsActivated()
                hero:SwapAbilities(sCur, sOrig, false, true)
                hOrig:SetHidden(bOrigHidden); hOrig:SetActivated(bOrigActivated)
                hCur:SetHidden(bCurHidden);   hCur:SetActivated(bCurActivated)
            end
        end
    end

    for _, sName in ipairs(hero.spellAddedNames or {}) do
        if hero:HasAbility(sName) then RemoveNewSpell(hero, sName) end
    end

    hero.spellAddedNames        = nil
    hero.spellDisplacedUpgrades = nil
    hero.spellOutsideNatives    = nil
    hero.spellPassiveOnly       = nil
    hero.spellLevelUpList       = {}
    hero.spellLevelPrev         = 0 -- the new spells catch up to the hero's level right after the roll
    hero.spellInitDone          = nil
    hero.spellPrecached         = nil
end

-- '-omgrefresh' re-rolls one hero only: its spells go back into the pool, unless another hero also has them
local function ReleasePickedSpells(hero)
    local tMine = {}
    for _, sName in ipairs(hero.spellAddedNames or {}) do tMine[sName] = true end

    local tOthers = {}
    for _, hOther in ipairs(HeroList:GetAllHeroes()) do
        if hOther ~= hero then
            for _, sName in ipairs(hOther.spellAddedNames or {}) do tOthers[sName] = true end
        end
    end

    for spell, _ in pairs(AbilityPickedList) do
        if type(spell) == 'table' and tMine[spell.name] and not tOthers[spell.name] then
            AbilityPickedList[spell] = nil
        end
    end
end

-- Normal OMG lock-and-precache:
--  * Humans may freely use -omgrefresh and -spell while they have not spent any skill point and are below level 4.
--  * Bots may be refreshed with -omgrefreshbot before the 0:00 horn (GetDOTATime(false, true) < 0) and below level 4.
--  * Once a hero locks, its finalized spells are enqueued into the serial async precache queue.
local LOCK_LEVEL_THRESHOLD = 4

local function HasSpentSkillPointFallback(hero)
    local nLevel = hero:GetLevel()
    if nLevel <= 0 then return false end
    -- Ogre Magi's Dumb Luck innate starts with 0 ability points at level 1 (and grants extra points at level 2).
    if nLevel == 1 and hero:GetUnitName() == 'npc_dota_hero_ogre_magi' then
        return false
    end
    return hero:GetAbilityPoints() < nLevel
end

local function ShouldLockHero(hero)
    if not IsDeferredPrecacheMode() then return false end
    if not hero or hero:IsNull() then return false end
    if hero.spellRefreshLocked then return true end
    if hero:GetLevel() >= LOCK_LEVEL_THRESHOLD then return true end

    if IsHumanHero(hero) then
        if hero.spellHasManualPoint or HasSpentSkillPointFallback(hero) then
            hero.spellHasManualPoint = true
            return true
        end
        return false
    end

    -- Bots spend level 1 points automatically on spawn, so lock them at the 0:00 horn (or level 4).
    return GameRules:GetDOTATime(false, true) >= 0
end

local function LockAndPrecacheHero(hero, nTeams)
    if not hero or hero:IsNull() then return end
    hero.spellRefreshLocked = true
    hero.spellRefreshRequest = nil
    hero.spellForceRefresh = nil
    hero.spellRefreshGen = BuffSpellRefreshGen or 0

    if hero.spellInitDone and not hero.spellPrecached then
        PrecacheHeroSpells(hero, nTeams)
        hero.spellPrecached = true
    end
end

function SM.IsRefreshLocked(hero)
    if not hero or hero:IsNull() then return false end
    if not IsDeferredPrecacheMode() then return false end
    if ShouldLockHero(hero) then
        LockAndPrecacheHero(hero)
        return true
    end
    return false
end

-- Rebuild AbilityPickedList on global OMGRefresh without releasing ultimates owned by already-locked heroes.
local function RebuildPickedListForGlobalRefresh(nTeams)
    AbilityPickedList = {}
    if not IsDeferredPrecacheMode() then return end
    if not HeroList or not HeroList.GetAllHeroes then return end

    for _, hHero in ipairs(HeroList:GetAllHeroes()) do
        if hHero and not hHero:IsNull() then
            if ShouldLockHero(hHero) then
                LockAndPrecacheHero(hHero, nTeams)
            end
            if hHero.spellRefreshLocked then
                for _, sName in ipairs(hHero.spellAddedNames or {}) do
                    local spell = SpellByName[sName]
                    if spell then AbilityPickedList[spell] = true end
                end
            end
        end
    end
end

-- called from '-omgrefresh' (Buff.lua), '-omgrefreshbot' (SpellsMore.lua), and OMGRA death re-roll (Buff.lua);
-- the re-roll happens on the next tick. Pass bForce = true for OMGRA death re-rolls.
function SM.RequestRefresh(hero, bForce)
    if not hero or hero:IsNull() then return false end
    if not bForce and SM.IsRefreshLocked(hero) then return false end
    if not hero.spellInitDone or hero.spellRefreshRequest then return false end
    hero.spellRefreshRequest = true
    if bForce then hero.spellForceRefresh = true end
    return true
end

local function GetEventPlayerID(tEvent)
    if not tEvent then return nil end
    local nPlayerID = tEvent.PlayerID
    if nPlayerID == nil then nPlayerID = tEvent.playerid end
    if nPlayerID == nil and tEvent.player ~= nil then
        local hPlayer = EntIndexToHScript(tEvent.player)
        if hPlayer and not hPlayer:IsNull() and hPlayer.GetPlayerID then
            nPlayerID = hPlayer:GetPlayerID()
        end
    end
    return nPlayerID
end

-- Detect the first manual skill point spent by a human hero immediately, avoiding level-1 innate/Ogre Magi/helper quirks.
if SpellsMoreLearnedListener then StopListeningToGameEvent(SpellsMoreLearnedListener) end
SpellsMoreLearnedListener = ListenToGameEvent('dota_player_learned_ability', function(tEvent)
    local fnErrHandler = (debug and debug.traceback) or tostring
    local ok, sErr = xpcall(function()
        if not SM.enabled or not IsDeferredPrecacheMode() then return end
        if GameRules:State_Get() < DOTA_GAMERULES_STATE_PRE_GAME then return end

        local nPlayerID = GetEventPlayerID(tEvent)
        if nPlayerID == nil or not PlayerResource:IsValidPlayerID(nPlayerID) then return end
        if PlayerResource:IsFakeClient(nPlayerID) then return end

        local sAbilityName = tEvent and tEvent.abilityname
        if sAbilityName and (sAbilityName == 'generic_hidden' or SpellIsInnateByName[sAbilityName]) then
            return
        end

        local hero = PlayerResource:GetSelectedHeroEntity(nPlayerID)
        if not hero or hero:IsNull() or not hero:IsRealHero() then return end

        hero.spellHasManualPoint = true
        if not hero.spellRefreshLocked then
            LockAndPrecacheHero(hero)
        end
    end, fnErrHandler)
    if not ok then
        print('[SpellsMore] learned ability handler error: ' .. tostring(sErr))
    end
end, nil)

-- Safety net: an Aghanim ability that stays hidden although the hero owns the upgrade (e.g. Keeper of the Light's
-- Will-O-Wisp after buying the Scepter). The engine normally unhides it itself; if a swap in this script left a
-- "hidden" flag behind, it never does. Unhide it (and unlock it, level 1) once the matching upgrade is owned.
-- Only abilities inside the bar (slots 0-5) are touched: the engine can't show anything past slot 5.
local function EnsureUpgradeAbilitiesVisible(hero)
    local bScepter = hero:HasScepter()
    local bShard = hero:HasModifier('modifier_item_aghanims_shard')
    if not bScepter and not bShard then return end

    for i = 0, 5 do
        local hAbility = hero:GetAbilityByIndex(i)
        if hAbility and not hAbility:IsNull() and hAbility:IsHidden() then
            local sName = hAbility:GetAbilityName()
            if sName ~= 'generic_hidden' then
                local sKind = GetUpgradeKind(sName)
                if (sKind == 'scepter' and bScepter) or (sKind == 'shard' and bShard) then
                    if hAbility:GetLevel() == 0 then
                        hAbility:UpgradeAbility(true)
                        if hAbility:GetLevel() == 0 then hAbility:SetLevel(1) end
                    end
                    hAbility:SetHidden(false)
                    hAbility:SetActivated(true)
                    DebugSay(hero, string.format('%s was still hidden after the %s; unlocked it (slot %d)', sName, sKind, i))
                end
            end
        end
    end
end

-- heroes that only get PASSIVE new spells, so no hotkey is needed. Invoker's bar has no free slot (Q W E orbs,
-- D F invoked spells, R invoke) and the game re-lays out his abilities on every Invoke, which hides anything
-- placed past slot 5; Rubick's bar rearranges itself the same way. Their passives work while hidden, so the
-- script levels them itself (the player can't).
local PASSIVE_ONLY_HEROES = {
    ['npc_dota_hero_invoker'] = true,
    ['npc_dota_hero_rubick']  = true,
    ['npc_dota_hero_doom_bringer'] = true, -- Devour refills his D/F keys with the eaten creep's spells
}

-- human-only spells: the ones marked botBanned in aba_spell_list (Ball Lightning, Rot, ...). They work for
-- humans, but bots can't use them well, so bots never roll them, whatever this flag says.
-- true: humans can roll them too. false: nobody rolls them (as if they were banned).
local ENABLE_HUMAN_ONLY_SPELLS = true

local function IsBotBanned(spell, hero)
    return spell.botBanned and (not ENABLE_HUMAN_ONLY_SPELLS or not IsHumanHero(hero))
end

-- auto-cast and toggle spells that are banned in aba_spell_list but work on any hero: the orbs, Tar Bomb (thrown
-- at the attack target while auto-cast is on), Split Shot, Phantom Rush and Pulse Nova. Their roles there are
-- mostly 0, so the roles to roll them with are set here. Human-only: bots can't manage auto-cast or toggles.
-- The ones that are not banned (Quill Spray, Bloodlust, Leech Seed, ...) are rolled as usual.
-- true: humans can roll them. false: they stay banned.
local ENABLE_AUTOCAST_SPELLS = false
local AUTOCAST_SPELLS = {
    ['ancient_apparition_chilling_touch'] = { melee=1, range=1, rightclicker=1, caster=1 },
    ['clinkz_searing_arrows']             = { melee=1, range=1, rightclicker=1, caster=0 },
    -- ['clinkz_tar_bomb']                   = { melee=1, range=1, rightclicker=1, caster=1 },
    ['drow_ranger_frost_arrows']          = { melee=1, range=1, rightclicker=1, caster=0 },
    -- ['enchantress_impetus']               = { melee=0, range=1, rightclicker=1, caster=0 },
    ['huskar_burning_spear']              = { melee=1, range=1, rightclicker=1, caster=0 },
    ['jakiro_liquid_fire']                = { melee=1, range=1, rightclicker=1, caster=1 },
    ['leshrac_pulse_nova']                = { melee=1, range=1, rightclicker=0, caster=1 },
    ['medusa_split_shot']                 = { melee=0, range=1, rightclicker=1, caster=0 },
    -- ['obsidian_destroyer_arcane_orb']     = { melee=1, range=1, rightclicker=1, caster=1 },
    ['phantom_lancer_phantom_edge']       = { melee=1, range=1, rightclicker=1, caster=0 },
    ['silencer_glaives_of_wisdom']        = { melee=1, range=1, rightclicker=1, caster=1 },
    ['slark_saltwater_shiv']              = { melee=1, range=0, rightclicker=1, caster=0 },
    ['viper_poison_attack']               = { melee=1, range=1, rightclicker=1, caster=0 },
}

local function IsUnlockedAutoCast(spell, hero)
    return ENABLE_AUTOCAST_SPELLS and AUTOCAST_SPELLS[spell.name] ~= nil and IsHumanHero(hero)
end

local function GetSpellRoles(spell, hero)
    return IsUnlockedAutoCast(spell, hero) and AUTOCAST_SPELLS[spell.name] or spell.roles
end

-- spells only heroes with these hero roles (aba_role hero_roles, 0-3) can roll; Grow is too slow for anyone but tanks
local SPELL_MIN_HERO_ROLES = {
    ['tiny_grow'] = { durable = 2 },
}

local function HasSpellHeroRoles(spell, hero)
    local tMin = SPELL_MIN_HERO_ROLES[spell.name]
    if not tMin then return true end
    local tHeroRoles = Role['hero_roles'][hero:GetUnitName()] or {}
    for sRole, nMin in pairs(tMin) do
        if (tHeroRoles[sRole] or 0) < nMin then return false end
    end
    return true
end

-- =====================================================================================================
-- Changing hotkeys in game (humans). Dota hotkeys belong to ability SLOTS (Q W E D F R = slots 0-5), so
-- "changing the hotkey" of a spell means moving it to another slot.
--   -key e d    swap the abilities on E and D        (also: -swap e d, -hk e d)
--   -keys       show what sits on Q W E D F R
-- A new spell can be moved onto an empty key; the hero's own abilities can only be swapped with other
-- abilities. The choice is remembered per new spell (1st/2nd/3rd) and re-applied after an OMGRefresh.
-- =====================================================================================================
local KEY_LABELS = { 'Q', 'W', 'E', 'D', 'F', 'R' }
local KEY_SLOT   = { q = 0, w = 1, e = 2, d = 3, f = 4, r = 5 }

local function SayToAll(sMsg)
    GameRules:SendCustomMessage(sMsg, 0, 0)
end

local function GetNewSpellIndex(hero, sName)
    for i, sAdded in ipairs(hero.spellAddedNames or {}) do
        if sAdded == sName then return i end
    end
    return nil
end

local function ShortAbilityName(hero, sName)
    local sHero = string.gsub(hero:GetUnitName(), 'npc_dota_hero_', '')
    if string.sub(sName, 1, #sHero + 1) == sHero .. '_' then return string.sub(sName, #sHero + 2) end
    return sName
end

local function DescribeKeys(hero)
    local t = {}
    for i = 0, 5 do
        local hAbility = hero:GetAbilityByIndex(i)
        local sName = '-' -- no ability on that key
        if hAbility and not hAbility:IsNull() then
            sName = ShortAbilityName(hero, hAbility:GetAbilityName())
            if sName == 'generic_hidden' then sName = '-' end
            if hAbility:IsHidden() and sName ~= '-' then sName = sName .. '(hidden)' end
            if hAbility:IsPassive() and sName ~= '-' then sName = sName .. '(passive)' end
            if GetNewSpellIndex(hero, hAbility:GetAbilityName()) then sName = sName .. '*' end
        end
        t[#t + 1] = KEY_LABELS[i + 1] .. ':' .. sName
    end
    return table.concat(t, '  ')
end

-- the new spells with their number, so they can be named in -key: 1:name(E)  2:name(no hotkey)
local function DescribeNewSpells(hero)
    local t = {}
    for nIdx, sName in ipairs(hero.spellAddedNames or {}) do
        local nSlot = GetAbilityIndex(hero, sName)
        local hAbility = hero:FindAbilityByName(sName)
        local sKey
        if nSlot >= 0 and nSlot <= 5 then sKey = KEY_LABELS[nSlot + 1]
        elseif hAbility and (hAbility:IsPassive() or IsPassiveLikeName(sName)) then sKey = 'passive'
        else sKey = 'no hotkey' end
        t[#t + 1] = nIdx .. ':' .. ShortAbilityName(hero, sName) .. '(' .. sKey .. ')'
    end

    -- the hero's own abilities that were pushed out of the bar by -key
    for nIdx, sName in ipairs(hero.spellOutsideNatives or {}) do
        t[#t + 1] = ('xyz'):sub(nIdx, nIdx) .. ':' .. ShortAbilityName(hero, sName) .. '(out of bar)'
    end
    return table.concat(t, '  ')
end

-- swap two abilities with different, unique names (one may sit outside the bar, past slot 5); hidden/activated
-- flags are put back as they were
local function SwapSlotAbilities(hero, hA, hB)
    local sA, sB = hA:GetAbilityName(), hB:GetAbilityName()
    local nA, nB = GetAbilityIndex(hero, sA), GetAbilityIndex(hero, sB)
    local bHiddenA, bActivatedA = hA:IsHidden(), hA:IsActivated()
    local bHiddenB, bActivatedB = hB:IsHidden(), hB:IsActivated()

    -- A goes to B's place and B to A's: only enable what lands inside the bar (the engine can't show past slot 5)
    hero:SwapAbilities(sA, sB, nB <= 5, nA <= 5)

    hA:SetHidden(bHiddenA); hA:SetActivated(bActivatedA)
    hB:SetHidden(bHiddenB); hB:SetActivated(bActivatedB)

    return GetAbilityIndex(hero, sA) == nB and GetAbilityIndex(hero, sB) == nA
end

-- an empty key is either a 'generic_hidden' placeholder or, since 7.42 on many heroes, no ability at all (nil)
local function IsEmptySlot(hAbility)
    return hAbility == nil or hAbility:GetAbilityName() == 'generic_hidden'
end

-- move a NEW spell (inside or outside the bar) onto an empty key.
-- An empty key holds a 'generic_hidden' placeholder: the spell is swapped with it by name. SwapAbilities always takes
-- the last placeholder, so the ones outside the bar are removed after each swap and the swap is repeated until the
-- spell sits on the wanted key (with two placeholders D and F: first the spell lands on F, then it moves on to D).
-- A key that has no ability at all (nil) is filled with SetAbilityByIndex (AddAbility only adds after the last one).
local function MoveSpellToSlot(hero, hSpell, nTo)
    local sName = hSpell:GetAbilityName()
    if hero:GetAbilityByIndex(nTo) == nil then
        -- no ability on that key at all: SetAbilityByIndex is the only way to put one there
        if SetAbilityOnEmptyKey(hero, hSpell, nTo) then return true, 'moved' end
        return false, 'that key has no ability slot and SetAbilityByIndex could not place the spell there'
    end

    local bHidden, bActivated = hSpell:IsHidden(), hSpell:IsActivated()

    RemoveOutsidePlaceholders(hero)
    for _ = 1, 4 do
        local nBefore = GetAbilityIndex(hero, sName)
        if nBefore == nTo then break end
        hero:SwapAbilities('generic_hidden', sName, false, true)
        RemoveOutsidePlaceholders(hero)
        if GetAbilityIndex(hero, sName) == nBefore then break end -- no placeholder left to swap with
    end

    hSpell:SetHidden(bHidden); hSpell:SetActivated(bActivated)

    local nNow = GetAbilityIndex(hero, sName)
    if nNow == nTo then return true, 'moved' end

    local sWhere = (nNow >= 0 and nNow <= 5) and (KEY_LABELS[nNow + 1] .. ' key') or ('slot ' .. nNow .. ', outside the bar')
    return false, 'the spell ended up on the ' .. sWhere .. ' instead of ' .. KEY_LABELS[nTo + 1]
end

-- returns ok, message
local function ChangeHotkey(hero, nSlotA, nSlotB)
    local hA, hB = hero:GetAbilityByIndex(nSlotA), hero:GetAbilityByIndex(nSlotB)
    local bEmptyA, bEmptyB = IsEmptySlot(hA), IsEmptySlot(hB)

    if bEmptyA and bEmptyB then return false, 'both keys are empty' end

    if bEmptyA or bEmptyB then
        -- one empty key: only a new spell may move onto it
        local hSpell, nTo = (bEmptyA and hB) or hA, (bEmptyA and nSlotA) or nSlotB
        if not GetNewSpellIndex(hero, hSpell:GetAbilityName()) then
            return false, "only a new spell can be moved onto an empty key (the hero's own abilities keep their keys)"
        end
        return MoveSpellToSlot(hero, hSpell, nTo)
    end

    return SwapSlotAbilities(hero, hA, hB), 'swapped'
end

-- swap the ability on a key with an ability that is outside the bar (a new spell without a hotkey, or a hero
-- ability that an earlier -key pushed out); returns ok, message.
-- When the key holds one of the hero's own abilities, that ability leaves the bar (like a click-only spell). It is
-- remembered as x / y / z, so  -key e x  brings it back. A refresh puts it back as well.
local function ChangeHotkeyWithOutside(hero, nSlot, sOutside)
    local hSlot = hero:GetAbilityByIndex(nSlot)
    local hOutside = hero:FindAbilityByName(sOutside)
    if not hOutside then return false, 'ability not found' end

    if IsEmptySlot(hSlot) then
        if not GetNewSpellIndex(hero, sOutside) then
            return false, "the hero's own ability can't be moved onto an empty key"
        end
        return MoveSpellToSlot(hero, hOutside, nSlot)
    end

    local sSlot = hSlot:GetAbilityName()

    local bNativeLeaves = not GetNewSpellIndex(hero, sSlot)
    hero.spellOutsideNatives = hero.spellOutsideNatives or {}
    if bNativeLeaves and #hero.spellOutsideNatives >= 3 then
        return false, 'at most 3 of the hero\'s own abilities can be outside the bar; bring one back first (-key <key> x)'
    end

    local bOk = SwapSlotAbilities(hero, hSlot, hOutside)
    if bOk then
        -- the ability that came back into the bar is no longer outside
        for i = #hero.spellOutsideNatives, 1, -1 do
            if hero.spellOutsideNatives[i] == sOutside then table.remove(hero.spellOutsideNatives, i) end
        end
        if bNativeLeaves then hero.spellOutsideNatives[#hero.spellOutsideNatives + 1] = sSlot end
    end
    return bOk, 'swapped'
end

-- remember where the player wants each new spell (1st/2nd/3rd), keyed by position in spellAddedNames
local function RememberKeyPrefs(hero)
    hero.spellKeyPrefs = hero.spellKeyPrefs or {}
    for nIdx, sName in ipairs(hero.spellAddedNames or {}) do
        local nSlot = GetAbilityIndex(hero, sName)
        hero.spellKeyPrefs[nIdx] = (nSlot >= 0 and nSlot <= 5) and KEY_LABELS[nSlot + 1]:lower() or nil
    end
end

-- after the spells were (re)assigned: put new spells back on the keys the player chose, but never push the hero's
-- own active abilities around
local function ApplyKeyPrefs(hero)
    if not hero.spellKeyPrefs then return end

    for nIdx, sKey in pairs(hero.spellKeyPrefs) do
        local sName = (hero.spellAddedNames or {})[nIdx]
        local nTo = KEY_SLOT[sKey]
        if sName and nTo then
            local nFrom = GetAbilityIndex(hero, sName)
            local hTo = hero:GetAbilityByIndex(nTo)
            if nFrom >= 0 and nFrom <= 5 and nFrom ~= nTo
            and (hTo == nil or hTo:GetAbilityName() == 'generic_hidden' or hTo:IsPassive() or GetNewSpellIndex(hero, hTo:GetAbilityName()))
            then
                ChangeHotkey(hero, nFrom, nTo)
            end
        end
    end
end

-- =====================================================================================================
-- Choosing a new spell yourself:   -spell <number> <name>      e.g.  -spell 1 poison_attack
-- <number> is the number from -keys (1 = first new spell). <name> can be a part of the full name
-- (poison_attack -> viper_poison_attack). The spell must be in aba_spell_list and not banned.
-- =====================================================================================================

-- the spells of aba_spell_list that fit the query: the best tier that has any (exact name, name ending with the
-- query, name containing the query)
local function FindSpellsByQuery(sQuery)
    local q = string.lower(((sQuery or ''):gsub('^%s*(.-)%s*$', '%1')))
    q = (q:gsub('[%s%-]+', '_'))
    if q == '' then return {} end

    local tExact, tSuffix, tContains = {}, {}, {}
    for _, spell in pairs(SPL['SpellsMap']) do
        if spell and spell.name then
            local sName = spell.name
            if sName == q then
                tExact[#tExact + 1] = spell
            elseif #sName > #q and string.sub(sName, -(#q + 1)) == '_' .. q then
                tSuffix[#tSuffix + 1] = spell
            elseif string.find(sName, q, 1, true) then
                tContains[#tContains + 1] = spell
            end
        end
    end

    if #tExact > 0 then return tExact end
    if #tSuffix > 0 then return tSuffix end
    return tContains
end

-- does this slot hold that ability right now?
local function SlotHolds(hero, nSlot, sName)
    local hSlot = hero:GetAbilityByIndex(nSlot)
    return hSlot ~= nil and not hSlot:IsNull() and hSlot:GetAbilityName() == sName
end

-- the new spell takes over the old spell's key. Normally a swap by name; but if the old spell was put on that key
-- with SetAbilityByIndex it also sits on another slot, and the swap can pick that one instead, so the check is
-- "what is on the key now", not the result of the swap. Fallback: write the new spell onto the key directly
-- (the old one is removed afterwards, which clears every slot that still points at it).
local function TakeOverSlot(hero, hOld, hNew, nSlot)
    SwapSlotAbilities(hero, hOld, hNew)
    if SlotHolds(hero, nSlot, hNew:GetAbilityName()) then return true end

    local bHidden, bActivated = hNew:IsHidden(), hNew:IsActivated()
    pcall(function() hero:SetAbilityByIndex(hNew, nSlot) end)
    hNew:SetHidden(bHidden); hNew:SetActivated(bActivated)
    return SlotHolds(hero, nSlot, hNew:GetAbilityName())
end

-- returns ok, message
local function ReplaceNewSpell(hero, nIndex, sQuery)
    local sOld = (hero.spellAddedNames or {})[nIndex]
    if not sOld then
        return false, 'there is no new spell number ' .. tostring(nIndex) .. ' (see -keys)'
    end

    -- 1) find the spell in aba_spell_list
    local tFound = FindSpellsByQuery(sQuery)
    if #tFound == 0 then
        return false, '"' .. sQuery .. '" was not found in the spell list'
    end
    if #tFound > 1 then
        local tNames = {}
        for i = 1, math.min(#tFound, 6) do tNames[#tNames + 1] = tFound[i].name end
        table.sort(tNames)
        return false, '"' .. sQuery .. '" matches several spells, be more specific: ' .. table.concat(tNames, ', ')
            .. (#tFound > 6 and ', ...' or '')
    end

    local spell = tFound[1]
    local sNew = spell.name
    local sHeroName = hero:GetUnitName()

    -- 2) rules
    if spell.banned and not IsUnlockedAutoCast(spell, hero) then
        return false, sNew .. ' is banned'
    end
    if sNew == sOld then
        return false, 'new spell ' .. nIndex .. ' already is ' .. sNew
    end
    if spell.owner == sHeroName then
        return false, sNew .. " is this hero's own spell"
    end
    if hero:HasAbility(sNew) then
        return false, 'the hero already has ' .. sNew
    end
    if hero.spellPassiveOnly and not IsPassiveSpellName(sNew, true) then
        return false, 'this hero only gets passive new spells, ' .. sNew .. ' is not passive'
    end
    if HasFlag(spell.type, SPL.SPELL_TYPE_ULTIMATE) then
        for _, hOther in ipairs(HeroList:GetAllHeroes()) do
            if hOther ~= hero then
                for _, sName in ipairs(hOther.spellAddedNames or {}) do
                    if sName == sNew then return false, sNew .. ' is an ultimate that another hero already has' end
                end
            end
        end
    end
    for i = 0, hero:GetAbilityCount() - 1 do
        local hAbility = hero:GetAbilityByIndex(i)
        if hAbility and not hAbility:IsNull() then
            local sName = hAbility:GetAbilityName()
            if sName ~= sOld and IsIncompatible(sName, sNew) then
                return false, sNew .. ' does not work together with ' .. sName
            end
        end
    end

    -- 3) do it: add the new spell, let it take over the old one's key, remove the old one
    local hOld = hero:FindAbilityByName(sOld)
    local nOldSlot = GetAbilityIndex(hero, sOld)
    local nOldLevel = hOld and hOld:GetLevel() or 0

    local tHelpers = {}
    AddNewSpell(hero, sNew, true, tHelpers)
    AddHelperAbilities(hero, tHelpers)

    local hNew = hero:FindAbilityByName(sNew)
    if not hNew then
        return false, sNew .. ' could not be added to the hero'
    end

    local nLevel = math.min(nOldLevel, hNew:GetMaxLevel())
    if nLevel > 0 then hNew:SetLevel(nLevel) end

    -- a castable spell needs a hotkey: a spell outside the bar is not shown / not usable. It takes the old spell's
    -- key, or any free key; with none, only as many click-only spells as MAX_CLICK_ONLY_SPELLS allow.
    local bNeedsKey = not (hNew:IsPassive() or IsPassiveLikeName(sNew))
    local bGotKey = false
    if bNeedsKey then
        if hOld and nOldSlot >= 0 and nOldSlot <= 5 then
            bGotKey = TakeOverSlot(hero, hOld, hNew, nOldSlot) -- the new spell sits on the old one's key now
        end

        if not bGotKey then
            local tTaken = {}
            for _, sName in ipairs(hero.spellAddedNames) do
                if sName ~= sNew then tTaken[sName] = true end
            end
            bGotKey = (GiveHotkeySlot(hero, sNew, tTaken, true) == 'OK')
        end

        if not bGotKey then
            local nClickOnly = 0
            for _, sName in ipairs(hero.spellAddedNames) do
                if sName ~= sOld then
                    local hOther = hero:FindAbilityByName(sName)
                    if hOther and not hOther:IsPassive() and not IsPassiveLikeName(sName) and GetAbilityIndex(hero, sName) > 5 then
                        nClickOnly = nClickOnly + 1
                    end
                end
            end

            if nClickOnly >= MAX_CLICK_ONLY_SPELLS then
                RemoveNewSpell(hero, sNew) -- undo: the old spell stays as it was
                return false, sNew .. ' needs a hotkey and there is no free key for it. Choose a passive spell (or an orb), or free a key first (-key) and try again'
            end
        end
    end

    RemoveNewSpell(hero, sOld)

    hero.spellAddedNames[nIndex] = sNew
    for _, w in ipairs(hero.spellLevelUpList or {}) do
        if w.ability == sOld then w.ability = sNew end
    end

    -- In OMGRA (non-deferred mode), precache the confirmed replacement immediately via the serial queue.
    -- In normal OMG, precaching is deferred until the hero locks in its spells.
    if not IsDeferredPrecacheMode() then
        PrecacheSingleSpell(spell)
    end

    -- the pick list: the old spell goes back into the pool (unless another hero has it), the new one is taken
    local bOtherHasOld = false
    for _, hOther in ipairs(HeroList:GetAllHeroes()) do
        if hOther ~= hero then
            for _, sName in ipairs(hOther.spellAddedNames or {}) do
                if sName == sOld then bOtherHasOld = true end
            end
        end
    end
    for spellKey, _ in pairs(AbilityPickedList) do
        if type(spellKey) == 'table' and spellKey.name == sOld and not bOtherHasOld then AbilityPickedList[spellKey] = nil end
    end
    AbilityPickedList[spell] = true

    RememberKeyPrefs(hero)

    -- some spells come hidden (sub-abilities, stance-dependent ones such as Kez's): show it, and report its state
    local bWasHidden = hNew:IsHidden()
    if bWasHidden then hNew:SetHidden(false) end

    local nSlotNow = GetAbilityIndex(hero, sNew)
    local sKey = (nSlotNow >= 0 and nSlotNow <= 5) and (KEY_LABELS[nSlotNow + 1] .. ' key') or ('no hotkey (slot ' .. nSlotNow .. ')')
    return true, string.format('%s [%s, level %d, hidden before: %s, hidden now: %s, activated: %s]',
        sNew, sKey, hNew:GetLevel(), tostring(bWasHidden), tostring(hNew:IsHidden()), tostring(hNew:IsActivated()))
end

-- Build the same per-team hero table Buff.lua passes to InitMoreSpells, for synchronous refreshes outside the timer loop.
local function BuildTeamHeroTable()
    local tTeams = {
        [DOTA_TEAM_GOODGUYS] = {},
        [DOTA_TEAM_BADGUYS]  = {},
    }
    for _, nTeam in ipairs({ DOTA_TEAM_GOODGUYS, DOTA_TEAM_BADGUYS }) do
        local nPlayerCount = PlayerResource:GetPlayerCountForTeam(nTeam)
        for j = 1, nPlayerCount do
            local nPlayerID = PlayerResource:GetNthPlayerIDOnTeam(nTeam, j)
            local hPlayer = PlayerResource:GetPlayer(nPlayerID)
            local hHero = (hPlayer and hPlayer:GetAssignedHero()) or PlayerResource:GetSelectedHeroEntity(nPlayerID)
            if hHero and not hHero:IsNull() then
                table.insert(tTeams[nTeam], hHero)
            end
        end
    end
    return tTeams
end

local function HandleHotkeyChat(tEvent)
    local sText = string.lower(((tEvent.text or ''):gsub('^%s*(.-)%s*$', '%1')))
    local sArg1, sArg2

    -- -omgrefreshbot: re-roll the new spells of every unlocked bot (humans are not touched)
    if sText == '-omgrefreshbot' then
        if not SM.enabled then
            SayToAll('[SpellsMore] -omgrefreshbot only works in OMG modes.')
            return
        end

        local tTeams = BuildTeamHeroTable()
        local nBots, nLocked = 0, 0
        for _, hBot in ipairs(HeroList:GetAllHeroes()) do
            local nPlayerID = hBot:GetPlayerOwnerID()
            if hBot:IsRealHero() and nPlayerID and nPlayerID >= 0 and PlayerResource:IsFakeClient(nPlayerID) then
                if SM.IsRefreshLocked(hBot) then
                    if hBot.spellInitDone then nLocked = nLocked + 1 end
                elseif SM.RefreshHeroNow(hBot, false, tTeams) then
                    nBots = nBots + 1
                end
            end
        end

        if nBots > 0 then
            SayToAll('[SpellsMore] re-rolling the new spells of ' .. nBots .. ' bots')
        elseif nLocked > 0 then
            SayToAll('[SpellsMore] bot spells are locked after 0:00 (or level 4).')
        else
            SayToAll('[SpellsMore] no bot has new spells to re-roll yet')
        end
        return
    end

    for _, sPrefix in ipairs({ '%-key', '%-swap', '%-hk' }) do
        sArg1, sArg2 = string.match(sText, '^' .. sPrefix .. '%s+(%w)%s+(%w)$')
        if sArg1 then break end
    end
    local bShow = (sText == '-keys')
    local bSlots = (sText == '-slots')
    local sSpellNum, sSpellQuery = string.match(sText, '^%-spell%s+(%d+)%s+(.+)$')
    local bSpellUsage = (sText == '-spell') or (sText:find('^%-spell%s') ~= nil and not sSpellNum)
    if not sArg1 and not bShow and not bSlots and not sSpellNum and not bSpellUsage then return end

    local hero = PlayerResource:GetSelectedHeroEntity(tEvent.playerid)
    if not hero or not hero.spellInitDone or not hero.spellAddedNames then return end

    if bSpellUsage or sSpellNum then
        if bSpellUsage then
            SayToAll('[SpellsMore] choose a new spell:  -spell <number> <name>   e.g.  -spell 1 poison_attack   (numbers: see -keys; the name can be a part of the full name)')
            return
        end

        if SM.IsRefreshLocked(hero) then
            SayToAll('[SpellsMore] -spell is locked once you spend a skill point or reach level 4.')
            return
        end

        local ok, sMsg = ReplaceNewSpell(hero, tonumber(sSpellNum), sSpellQuery)
        if ok then
            SayToAll('[SpellsMore] new spell ' .. sSpellNum .. ' is now ' .. sMsg .. '.  ' .. DescribeNewSpells(hero))
        else
            SayToAll('[SpellsMore] could not choose that spell: ' .. tostring(sMsg))
        end
        return
    end

    -- -slots: every slot that holds an ability, also the ones outside the bar (to spot duplicates and strays)
    if bSlots then
        local tLine = {}
        for i = 0, hero:GetAbilityCount() - 1 do
            local hSlot = hero:GetAbilityByIndex(i)
            if hSlot and not hSlot:IsNull() then
                local sName = ShortAbilityName(hero, hSlot:GetAbilityName())
                if sName ~= 'generic_hidden' and not string.find(sName, 'special_bonus', 1, true) then
                    tLine[#tLine + 1] = i .. ':' .. sName .. (hSlot:IsHidden() and '(h)' or '')
                        .. (GetNewSpellIndex(hero, hSlot:GetAbilityName()) and '*' or '')
                end
            end
        end
        -- chat lines are short: 6 entries per message
        for nFrom = 1, #tLine, 6 do
            SayToAll('[SpellsMore] slots  ' .. table.concat(tLine, '  ', nFrom, math.min(nFrom + 5, #tLine)))
        end
        return
    end

    if bShow then
        SayToAll('[SpellsMore] ' .. DescribeKeys(hero) .. '   (* = new spell)')
        SayToAll('[SpellsMore] new spells:  ' .. DescribeNewSpells(hero))
        return
    end

    if hero.spellPassiveOnly then
        SayToAll('[SpellsMore] this hero only has passive new spells, there are no hotkeys to change')
        return
    end

    -- an argument is a key (q w e d f r) or the number of a new spell (1, 2, 3 ... see -keys)
    local function Resolve(sArg)
        if KEY_SLOT[sArg] then return { slot = KEY_SLOT[sArg] } end

        -- x / y / z: the hero's own abilities that an earlier -key pushed out of the bar
        local nNative = ({ x = 1, y = 2, z = 3 })[sArg]
        if nNative then
            local sNative = (hero.spellOutsideNatives or {})[nNative]
            if not sNative then return nil end
            local nNativeSlot = GetAbilityIndex(hero, sNative)
            if nNativeSlot >= 0 and nNativeSlot <= 5 then return { slot = nNativeSlot } end
            return { spell = sNative }
        end

        local nNumber = tonumber(sArg)
        local sSpell = nNumber and hero.spellAddedNames[nNumber]
        if not sSpell then return nil end

        local nSlot = GetAbilityIndex(hero, sSpell)
        if nSlot >= 0 and nSlot <= 5 then return { slot = nSlot } end
        return { spell = sSpell }
    end

    local tA, tB = Resolve(sArg1), Resolve(sArg2)
    if not tA or not tB then
        SayToAll('[SpellsMore] use keys Q W E D F R, a new spell number, or x/y/z (a hero ability pushed out of the bar), e.g.  -key e d   -key e 2   -key e x   (see -keys)')
        return
    end

    local ok, sMsg
    if tA.slot and tB.slot then
        if tA.slot == tB.slot then return end
        ok, sMsg = ChangeHotkey(hero, tA.slot, tB.slot)
    elseif tA.slot and tB.spell then
        ok, sMsg = ChangeHotkeyWithOutside(hero, tA.slot, tB.spell)
    elseif tA.spell and tB.slot then
        ok, sMsg = ChangeHotkeyWithOutside(hero, tB.slot, tA.spell)
    else
        SayToAll('[SpellsMore] pick at least one key: both spells have no hotkey')
        return
    end

    if ok then
        RememberKeyPrefs(hero)
        SayToAll('[SpellsMore] ' .. sArg1:upper() .. ' <-> ' .. sArg2:upper() .. ' done.  ' .. DescribeKeys(hero))
        SayToAll('[SpellsMore] new spells:  ' .. DescribeNewSpells(hero))
    else
        SayToAll('[SpellsMore] could not change ' .. sArg1:upper() .. ' / ' .. sArg2:upper() .. ': ' .. tostring(sMsg))
    end
end

-- one listener only, also after script_reload_code
if SpellsMoreChatListener then StopListeningToGameEvent(SpellsMoreChatListener) end
SpellsMoreChatListener = ListenToGameEvent('player_chat', function(tEvent)
    -- 'debug' is not always available in this Lua environment (Timers.lua guards it the same way)
    local fnErrHandler = (debug and debug.traceback) or tostring
    local ok, sErr = xpcall(function() HandleHotkeyChat(tEvent) end, fnErrHandler)
    if not ok then
        print('[SpellsMore] chat command error: ' .. tostring(sErr))
        SayToAll('[SpellsMore] chat command error: ' .. string.sub(tostring(sErr), 1, 180))
    end
end, nil)

-- Fallback ultimate pools, built only when the normal (strict) pool gave a hero fewer ultimates than expected
-- (e.g. a bot support whose role filters leave no ultimate that bots may use). Hard rules stay: not banned, not
-- bot-banned (for bots), not the hero's own spell.
--   tier 1: melee/range still has to fit, the role and clicker-role filters are dropped
--   tier 2: only the hard rules
-- every spell gets at least a small score, so the weighted pick can choose it
local function BuildRelaxedUltPools(hero, sHeroName, nTeam)
    local tTier1, tTier2 = {}, {}
    local sAttack = IsRangedAttacker(hero) and 'range' or 'melee'

    for _, spell in pairs(SPL['SpellsMap']) do
        if spell
        and HasFlag(spell.type, SPL.SPELL_TYPE_ULTIMATE)
        and (not spell.banned or IsUnlockedAutoCast(spell, hero))
        and not IsBotBanned(spell, hero)
        and spell.owner ~= sHeroName
        then
            local nScore = math.max(GetSpellScore(spell, hero, nTeam), 0.01)
            tTier2[spell] = nScore
            if GetSpellRoles(spell, hero)[sAttack] == 1 then tTier1[spell] = nScore end
        end
    end

    return tTier1, tTier2
end

function SM.InitMoreSpells(hero, nTeams, bImmediate)
    if not hero or hero:IsNull() then return end

    local fDotaTime = GameRules:GetDOTATime(false, true)

    if hero.spellLevelPrev   == nil then hero.spellLevelPrev   = 0 end
    if hero.spellLevelUpList == nil then hero.spellLevelUpList = {} end

    -- Normal OMG: lock and enqueue precache as soon as the hero meets its lock condition.
    if IsDeferredPrecacheMode() and ShouldLockHero(hero) then
        LockAndPrecacheHero(hero, nTeams)
    end

    -- OMGRefresh: re-roll every unlocked hero while keeping locked heroes' spells reserved in AbilityPickedList.
    local nRefreshGen = BuffSpellRefreshGen or 0
    if nPickedListGen ~= nRefreshGen then
        nPickedListGen = nRefreshGen
        RebuildPickedListForGlobalRefresh(nTeams)
    end
    if hero.spellInitDone and (hero.spellRefreshGen or 0) ~= nRefreshGen then
        if IsDeferredPrecacheMode() and hero.spellRefreshLocked then
            hero.spellRefreshGen = nRefreshGen
        else
            RemoveAddedSpells(hero)
        end
    elseif hero.spellInitDone and hero.spellRefreshRequest then
        if hero.spellForceRefresh or not (IsDeferredPrecacheMode() and hero.spellRefreshLocked) then
            ReleasePickedSpells(hero)
            RemoveAddedSpells(hero)
        end
    end
    hero.spellRefreshRequest = nil
    hero.spellForceRefresh = nil

    if not hero.spellInitDone and (bImmediate or fDotaTime >= fPreviousTime + 0.65) then
        -- the hero's own hotkey layout, so OMGRefresh can restore it before re-rolling
        if not hero.spellOrigSlots then
            hero.spellOrigSlots = {}
            for i = 0, 5 do
                local hSlot = hero:GetAbilityByIndex(i)
                if hSlot then hero.spellOrigSlots[i] = hSlot:GetAbilityName() end
            end
        end

        local abilities = { basic = {}, ult = {} }
        local sHeroName = hero:GetUnitName()
        local nHeroPosition = Helper.GetPosition(hero, nTeams[hero:GetTeam()])

        for _, spell in pairs(SPL['SpellsMap']) do
            if  spell
            and (not spell.banned or IsUnlockedAutoCast(spell, hero))
            and not IsBotBanned(spell, hero)
            and spell.owner ~= sHeroName
            and GetSpellRoles(spell, hero)[IsRangedAttacker(hero) and 'range' or 'melee'] == 1
            and HasSpellHeroRoles(spell, hero)
            then
                local tRoles = GetSpellRoles(spell, hero)
                local nClickerRole = GetClickerRole(hero, nHeroPosition)
                local bHasProperClickerRole = (nClickerRole.r == 1 and tRoles.rightclicker == 1) or (nClickerRole.c == 1 and tRoles.caster == 1)

                if bHasProperClickerRole or (nClickerRole.r == 0 and nClickerRole.c == 0) then -- if doesn't have the same pos assignment as current/(this script)
                    local spellScore = GetSpellScore(spell, hero, nTeams[hero:GetTeam()])
                    if HasFlag(spell.type, SPL.SPELL_TYPE_BASIC)
                    or HasFlag(spell.type, SPL.SPELL_AGHANIMS_SHARD)
                    then
                        abilities.basic[spell] = spellScore
                    end

                    if HasFlag(spell.type, SPL.SPELL_TYPE_ULTIMATE) then
                        abilities.ult[spell] = spellScore
                    end
                end
            end
        end

        local bPassiveOnly = PASSIVE_ONLY_HEROES[sHeroName] == true
        if bPassiveOnly then
            hero.spellPassiveOnly = true
            for spell, _ in pairs(abilities.basic) do
                if not IsPassiveSpellName(spell.name, true) then abilities.basic[spell] = nil end
            end
            for spell, _ in pairs(abilities.ult) do
                if not IsPassiveSpellName(spell.name, true) then abilities.ult[spell] = nil end
            end
        end

        local nUltCount = IsHumanHero(hero) and COUNT_ULTIMATE or SM.botUltimateCount

        local bUltFirst = ULT_FIRST_FOR_SUPPORTS and not bPassiveOnly and IsSupportHero(hero)
        local basicAbilities, ultimateAbilities
        if bUltFirst then
            ultimateAbilities = GetAbilityBuild(hero, nUltCount, abilities.ult, false)
            basicAbilities    = GetAbilityBuild(hero, COUNT_BASIC, abilities.basic, true)
        else
            basicAbilities    = GetAbilityBuild(hero, COUNT_BASIC, abilities.basic, true)
            ultimateAbilities = GetAbilityBuild(hero, nUltCount, abilities.ult, false)
        end

        -- passive ultimates are rare: if there is none, the third passive comes from the basic pool
        if bPassiveOnly and #ultimateAbilities < nUltCount then
            local tThree = GetAbilityBuild(hero, COUNT_BASIC + nUltCount, abilities.basic, true)
            basicAbilities, ultimateAbilities = {}, {}
            for i = 1, #tThree do
                if i <= COUNT_BASIC then basicAbilities[#basicAbilities + 1] = tThree[i]
                else ultimateAbilities[#ultimateAbilities + 1] = tThree[i] end
            end
        end

        -- the strict pool left a shortfall: fill up from the relaxed pools (tier 1, then tier 2)
        if not bPassiveOnly and #ultimateAbilities < nUltCount then
            local tTier1, tTier2 = BuildRelaxedUltPools(hero, sHeroName, nTeams[hero:GetTeam()])
            for nTier, tPool in ipairs({ tTier1, tTier2 }) do
                if #ultimateAbilities >= nUltCount then break end
                local tExtra = GetAbilityBuild(hero, nUltCount - #ultimateAbilities, tPool, false)
                for _, spell in ipairs(tExtra) do ultimateAbilities[#ultimateAbilities + 1] = spell end
                if #tExtra > 0 then
                    local sMsg = string.format('[SpellsMore] %s: strict ultimate pool too small, picked %d from relaxed pool %d',
                        sHeroName, #tExtra, nTier)
                    print(sMsg)
                    GameRules:SendCustomMessage(sMsg, 0, 0)
                end
            end
        end

        -- diagnostics: a hero that got fewer ultimates than expected (empty / used-up / zero-score ultimate pool)
        if #ultimateAbilities < nUltCount then
            local nPool, nPositive, nTaken = 0, 0, 0
            for spell, value in pairs(abilities.ult) do
                nPool = nPool + 1
                if value > 0 then nPositive = nPositive + 1 end
                if AbilityPickedList[spell] then nTaken = nTaken + 1 end
            end
            local sMsg = string.format('[SpellsMore] %s got %d of %d ultimates (ult pool: %d spells, %d with a score > 0, %d already taken)',
                sHeroName, #ultimateAbilities, nUltCount, nPool, nPositive, nTaken)
            print(sMsg)
            GameRules:SendCustomMessage(sMsg, 0, 0)
        end

        -- at least one passive among the new spells
        EnsurePassiveSpell(hero, basicAbilities, ultimateAbilities, abilities.basic)

        do
            local tBasicNames, tUltNames = {}, {}
            for i = 1, #basicAbilities do tBasicNames[#tBasicNames + 1] = basicAbilities[i].name end
            for i = 1, #ultimateAbilities do tUltNames[#tUltNames + 1] = ultimateAbilities[i].name end
            DebugSay(hero, string.format('%s picked basics: [%s]  ultimates: [%s]  (bot=%s)', sHeroName,
                table.concat(tBasicNames, ', '), table.concat(tUltNames, ', '), tostring(not IsHumanHero(hero))))
        end

        -- assign spells
        -- some abilities needs other abilities, i.e.
        -- eclipse (req. lucent beam, always at max level already, not activated)
        -- ^ for non-shards/ults only
        -- etc

        -- placeholders outside the bar would be picked first by SwapAbilities (it works by name): remove them.
        -- The placeholders inside the bar (D/F) stay: AddAbility never refills an empty slot.
        if not bPassiveOnly then RemoveOutsidePlaceholders(hero) end

        -- helper abilities some spells need are added after all spells, so they don't take a hotkey slot
        local tHelpers = {}
        for i = 1, #basicAbilities do AddNewSpell(hero, basicAbilities[i].name, true, tHelpers) end
        for i = 1, #ultimateAbilities do AddNewSpell(hero, ultimateAbilities[i].name, false, tHelpers) end
        AddHelperAbilities(hero, tHelpers)

        for _, tList in ipairs({ basicAbilities, ultimateAbilities }) do
            for i = 1, #tList do
                if not hero:HasAbility(tList[i].name) then
                    DebugSay(hero, 'ADD FAILED: ' .. tList[i].name .. ' is not on the hero after AddAbility')
                end
            end
        end

        -- move new spells into hotkey slots
        PrintHotkeySlots(hero, 'before')
        local tHotkeyResults = {}
        local tTaken = {}

        -- a passive new spell that landed in a hotkey slot wastes it: swap it with an active new spell
        -- that is still outside the hotkey slots (unique names, so the swap is reliable)
        local tAddedNames = {}
        for i = 1, #basicAbilities do tAddedNames[#tAddedNames + 1] = basicAbilities[i].name end
        for i = 1, #ultimateAbilities do tAddedNames[#tAddedNames + 1] = ultimateAbilities[i].name end
        hero.spellAddedNames = tAddedNames
        for _, sPassive in ipairs(tAddedNames) do
            local hPassive = hero:FindAbilityByName(sPassive)
            if hPassive and (hPassive:IsPassive() or IsPassiveLikeName(sPassive)) and GetAbilityIndex(hero, sPassive) <= 5 then
                for _, sActive in ipairs(tAddedNames) do
                    local hActive = hero:FindAbilityByName(sActive)
                    if hActive and not hActive:IsPassive() and not IsPassiveLikeName(sActive) and GetAbilityIndex(hero, sActive) > 5 then
                        hero:SwapAbilities(sPassive, sActive, false, true)
                        hPassive:SetHidden(false) -- keep it visible so it still gets leveled
                        break
                    end
                end
            end
        end
        -- basics first: they are cast far more often than the ultimate, which gets any leftover slot
        local tBasicResults, tUltResults = {}, {}
        local function GiveBasicKeys()
            for i = 1, #basicAbilities do
                tBasicResults[i] = GiveHotkeySlot(hero, basicAbilities[i].name, tTaken, true)
                tHotkeyResults[#tHotkeyResults + 1] = basicAbilities[i].name .. ' ' .. tBasicResults[i]
            end
        end
        local function GiveUltimateKeys()
            for i = 1, #ultimateAbilities do
                tUltResults[i] = GiveHotkeySlot(hero, ultimateAbilities[i].name, tTaken, false)
                tHotkeyResults[#tHotkeyResults + 1] = ultimateAbilities[i].name .. ' ' .. tUltResults[i]
            end
        end

        if bUltFirst then
            GiveUltimateKeys() -- support: the ultimate gets the first free key, the basics take what is left
            GiveBasicKeys()
        else
            GiveBasicKeys()    -- basics first: they are cast far more often than the ultimate
            GiveUltimateKeys()
        end

        -- at most MAX_CLICK_ONLY_SPELLS castable new spells may stay without a hotkey (humans; bots cast
        -- without hotkeys and keep the old limit of one); any others become passive spells.
        -- exception: with 2 ultimates per bot (omgult) the bots keep all 4 of their spells.
        local nMaxClickOnly = IsHumanHero(hero) and MAX_CLICK_ONLY_SPELLS
            or ((SM.botUltimateCount > COUNT_ULTIMATE) and math.huge or 1)
        local tNoSlot = {}
        for i = 1, #basicAbilities do
            if tBasicResults[i] == 'NO-SLOT' then
                tNoSlot[#tNoSlot + 1] = { list = basicAbilities, idx = i, pool = abilities.basic }
            end
        end
        for i = 1, #ultimateAbilities do
            if tUltResults[i] == 'NO-SLOT' then
                tNoSlot[#tNoSlot + 1] = { list = ultimateAbilities, idx = i, pool = abilities.ult, fallback = abilities.basic, ult = true }
            end
        end

        if #tNoSlot > nMaxClickOnly then
            -- the ones that may stay click-only: the ultimate first if it has no key, then the basics in order
            local tClickOnly, nClickOnly = {}, 0
            for _, bUlt in ipairs({true, false}) do
                for i = 1, #tNoSlot do
                    if nClickOnly < nMaxClickOnly and not tClickOnly[i] and (tNoSlot[i].ult == true) == bUlt then
                        tClickOnly[i] = true
                        nClickOnly = nClickOnly + 1
                    end
                end
            end

            for i = 1, #tNoSlot do
                if not tClickOnly[i] then
                    local tEntry = tNoSlot[i]
                    local tOld = tEntry.list[tEntry.idx]

                    local tKeep = {}
                    for _, tList in ipairs({basicAbilities, ultimateAbilities}) do
                        for j = 1, #tList do
                            if tList[j] ~= tOld then tKeep[#tKeep + 1] = tList[j] end
                        end
                    end

                    local tNew = PickPassiveSpell(hero, tEntry.pool, tKeep)
                    if not tNew and tEntry.fallback then tNew = PickPassiveSpell(hero, tEntry.fallback, tKeep) end

                    if tNew then
                        RemoveNewSpell(hero, tOld.name)
                        local tNewHelpers = {}
                        AddNewSpell(hero, tNew.name, true, tNewHelpers)
                        AddHelperAbilities(hero, tNewHelpers)
                        tEntry.list[tEntry.idx] = tNew
                        tHotkeyResults[#tHotkeyResults + 1] = tOld.name .. ' -> passive ' .. tNew.name
                    else
                        tHotkeyResults[#tHotkeyResults + 1] = tOld.name .. ' (no passive replacement; click-only)'
                    end
                end
            end

            -- remember the final list of added spells
            tAddedNames = {}
            for i = 1, #basicAbilities do tAddedNames[#tAddedNames + 1] = basicAbilities[i].name end
            for i = 1, #ultimateAbilities do tAddedNames[#tAddedNames + 1] = ultimateAbilities[i].name end
            hero.spellAddedNames = tAddedNames
        end

        ApplyKeyPrefs(hero)

        PrintHotkeySlots(hero, 'after')
        DebugSay(hero, table.concat(tHotkeyResults, ', '))

        if IsHumanHero(hero) and not bPassiveOnly then
            SayToAll('[SpellsMore] change a hotkey:  -key e d  (swap E and D),  -key e 2  (swap E with new spell 2),  -keys  (show the keys);  choose a spell:  -spell 1 poison_attack')
        end

        abilities = { basic = {}, ult = {} }
        for i = 1, #basicAbilities do abilities.basic[#abilities.basic+1] = basicAbilities[i].name end
        for i = 1, #ultimateAbilities do abilities.ult[#abilities.ult+1] = ultimateAbilities[i].name end

        -- fewer spells than expected (e.g. no passive spell available): trim the rules to match
        local tHeroRules = { heroLevelMax = rules.heroLevelMax, basics = {}, ults = {} }
        for i = 1, #abilities.basic do tHeroRules.basics[i] = rules.basics[i] end
        for i = 1, #abilities.ult do tHeroRules.ults[i] = rules.ults[i] end

        hero.spellLevelUpList = BuildAbilityLevelUpList(abilities.basic, abilities.ult, tHeroRules)

        hero.spellInitDone = true
        hero.spellPrecached = false
        hero.spellRefreshGen = nRefreshGen
        if not bImmediate then
            fPreviousTime = fDotaTime
        end

        if not IsDeferredPrecacheMode() then
            -- OMGRA (rerollOnDeath): precache the finalized spells right away via the serial queue.
            PrecacheHeroSpells(hero, nTeams)
            hero.spellPrecached = true
        elseif ShouldLockHero(hero) then
            -- Normal OMG: the hero already met the lock condition (e.g. spent a skill point before rollout).
            LockAndPrecacheHero(hero, nTeams)
        end
    end

    RestoreUnlockedUpgrades(hero)
    EnsureUpgradeAbilitiesVisible(hero)

    -- level up (a loop, so re-rolled spells catch up to the hero's level at once)
    while hero:GetLevel() > hero.spellLevelPrev and #hero.spellLevelUpList > 0 do
        hero.spellLevelPrev = hero.spellLevelPrev + 1
        for _, w in ipairs(hero.spellLevelUpList) do
            if w.level == hero.spellLevelPrev then
                for i = 0, hero:GetAbilityCount() - 1 do
                    local ability = hero:GetAbilityByIndex(i)
                    if ability and (not ability:IsHidden() or hero.spellPassiveOnly) then
                        local sAbilityName = ability:GetAbilityName()
                        if sAbilityName == w.ability then
                            if string.find(sAbilityName, 'invoker_') and not ability:IsActivated() then
                                ability:SetActivated(true)
                            end

                            local nBefore = ability:GetLevel()
                            ability:UpgradeAbility(true)
                            -- a hidden ability may refuse the upgrade call; set the level directly
                            if hero.spellPassiveOnly and ability:GetLevel() == nBefore and nBefore < ability:GetMaxLevel() then
                                ability:SetLevel(nBefore + 1)
                            end
                        end
                    end
                end
            end
        end
    end
end

-- Synchronously refresh one hero right away so chat commands work even while the game is paused.
function SM.RefreshHeroNow(hero, bForce, nTeams)
    if not SM.RequestRefresh(hero, bForce) then return false end
    local fnErrHandler = (debug and debug.traceback) or tostring
    local ok, sErr = xpcall(function()
        SM.InitMoreSpells(hero, nTeams or BuildTeamHeroTable(), true)
    end, fnErrHandler)
    if not ok then
        hero.spellRefreshRequest = nil
        hero.spellForceRefresh = nil
        print('[SpellsMore] immediate refresh error: ' .. tostring(sErr))
        SayToAll('[SpellsMore] refresh error: ' .. string.sub(tostring(sErr), 1, 180))
        return false
    end
    return true
end

-- Synchronously process a global OMGRefresh (after BuffSpellRefreshGen was bumped), so it works while paused.
function SM.RefreshAllNow()
    if not SM.enabled then return 0 end
    if GameRules:State_Get() < DOTA_GAMERULES_STATE_PRE_GAME then return 0 end

    local tTeams = BuildTeamHeroTable()
    local nRefreshed = 0
    local fnErrHandler = (debug and debug.traceback) or tostring
    for _, nTeam in ipairs({ DOTA_TEAM_GOODGUYS, DOTA_TEAM_BADGUYS }) do
        for _, hHero in ipairs(tTeams[nTeam]) do
            if hHero and not hHero:IsNull() and hHero.spellInitDone then
                local bLocked = IsDeferredPrecacheMode() and (hHero.spellRefreshLocked or ShouldLockHero(hHero))
                local ok, sErr = xpcall(function()
                    SM.InitMoreSpells(hHero, tTeams, true)
                end, fnErrHandler)
                if not ok then
                    print('[SpellsMore] global refresh error: ' .. tostring(sErr))
                    SayToAll('[SpellsMore] refresh error: ' .. string.sub(tostring(sErr), 1, 180))
                elseif not bLocked then
                    nRefreshed = nRefreshed + 1
                end
            end
        end
    end
    return nRefreshed
end

return SM