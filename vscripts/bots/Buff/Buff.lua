dofile('bots/Buff/Timers')
dofile('bots/Buff/Experience')
dofile('bots/Buff/GPM')
dofile('bots/Buff/NeutralItems')
dofile('bots/Buff/Helper')
dofile('bots/Buff/Towers')
dofile('bots/Buff/Facets')
dofile('bots/Buff/Spells')
dofile('bots/Buff/Stats')

local SpellMode = require('bots/Buff/SpellsMore')

if Buff == nil
then
    Buff = {}
end

if BuffEnabled == nil then BuffEnabled = false end

local HeroTable = {
    bot = { [DOTA_TEAM_GOODGUYS] = {}, [DOTA_TEAM_BADGUYS] = {} },
    all = { [DOTA_TEAM_GOODGUYS] = {}, [DOTA_TEAM_BADGUYS] = {} },
}

function Buff:AddPlayersToTable()
    for _, team in pairs({DOTA_TEAM_GOODGUYS, DOTA_TEAM_BADGUYS}) do
        local playerCount = PlayerResource:GetPlayerCountForTeam(team)
        for j = 1, playerCount do
            local playerID = PlayerResource:GetNthPlayerIDOnTeam(team, j)
            local player = PlayerResource:GetPlayer(playerID)
            if player then
                local hero = player:GetAssignedHero()
                if hero then
                    if PlayerResource:GetSteamID(playerID) == PlayerResource:GetSteamID(playerCount + 1) then
                        table.insert(HeroTable.bot[team], hero)
                    end
                    table.insert(HeroTable.all[team], hero)
                end
            end
        end
    end
end

local function MergeTables(...)
    local result = {}
    for _, tbl in ipairs({...}) do
        for _, v in pairs(tbl) do
            table.insert(result, v)
        end
    end

    return result
end

local function GetHeroes(nHeroTable)
    return MergeTables( nHeroTable[DOTA_TEAM_GOODGUYS], nHeroTable[DOTA_TEAM_BADGUYS] )
end

local function CheckHeroTables()
    HeroTable.bot[DOTA_TEAM_GOODGUYS] = {}
    HeroTable.bot[DOTA_TEAM_BADGUYS]  = {}
    HeroTable.all[DOTA_TEAM_GOODGUYS] = {}
    HeroTable.all[DOTA_TEAM_BADGUYS]  = {}
    Buff:AddPlayersToTable()
end

-- script flags
local bBuffFlags = {
    -- Needed
    spellUsage      = true,

    -- General
    facets = {
        change  = false,  -- Set to 'false' to disable changing (a) facet/s (See /Facets.lua for the heroes).
    },
    towers = {
        radiant = false, -- Set to 'false' to disable Radiant towers buff.
        dire    = false, -- Set to 'false' to disable Dire towers buff.
    },
    neutrals = {
        radiant = true, -- Set to 'false' to disable Radiant bots receiving neutral items.
        dire    = true, -- Set to 'false' to disable Dire bots receiving neutral items.
    },
    mana_regen = {
        radiant = false, -- Set to 'false' to disable aiding Radiant bots' receiving added mana regen.
        dire    = false, -- Set to 'false' to disable aiding Dire bots' receiving added mana regen.
    },
    gpm = {
        radiant = true, -- Set to 'false' to disable Radiant bots receiving a Gold boost.
        dire    = true, -- Set to 'false' to disable Dire bots receiving a Gold boost.
    },
    morespells = {
        enable  = false, -- Set to 'false' to disable all playes getting more spells.
                        -- Proper LoD would be too tedious; pseudo.
                        -- Can be laggy.
        humans  = true, -- Set to 'false' to disable humans getting more spells.
                        -- Don't manually upgrade the added spells.
                        -- Don't hover over the added spell if not cached yet (see Console).
    },
    -- Applies to All Pick only
    xpm = {
        radiant = true, -- Set to 'false' to disable Radiant bots receiving an Experience boost.
        dire    = true, -- Set to 'false' to disable Dire bots receiving an Experience boost.
    },
    stats = {
        radiant = true, -- Set to 'false' to disable Radiant bots receiving a stats boost.
        dire    = true, -- Set to 'false' to disable Dire bots receiving a stats boost.
    },
    godmode = {
        enabled = true, -- Set to 'false' to disable god mode at the late game.
        DifficultyMultiplier = 0.0,
        StartTime = 0,
        KillThreshold = 0,
        done = false,
    },
}

-- Game modes, selected by the console aliases (see bots/Buff/mode/ and README.md).
-- DifficultyMultiplier is read by Experience.lua. rerollOnDeath: a hero's extra spells are re-rolled every time it dies.
local GameModes = {
    normal  = { DifficultyMultiplier = 0.0, moreSpells = false, label = 'Normal' },
    omg     = { DifficultyMultiplier = 1.0, moreSpells = true,  label = 'OMG 4+2 (Full Bot XP Bonus)' },
    omg80   = { DifficultyMultiplier = 0.8, moreSpells = true,  label = 'OMG 4+2 (80% Bot XP Bonus)' },
    omgra   = { DifficultyMultiplier = 1.0, moreSpells = true,  rerollOnDeath = true, label = 'OMG 4+2, Re-roll on Death (Full Bot XP Bonus)' },
    omgra80 = { DifficultyMultiplier = 0.8, moreSpells = true,  rerollOnDeath = true, label = 'OMG 4+2, Re-roll on Death (80% Bot XP Bonus)' },
    omgra60 = { DifficultyMultiplier = 0.6, moreSpells = true,  rerollOnDeath = true, label = 'OMG 4+2, Re-roll on Death (60% Bot XP Bonus)' },
    -- botUltimates: ultimates per bot (default 1). Bots get 2 basic + 2 ultimate here; players keep 2 basic + 1 ultimate.
    omgult  = { DifficultyMultiplier = 0.8, moreSpells = true,  botUltimates = 2, label = 'OMG 4+2, Bots with 2 Ultimates (80% Bot XP Bonus)' },
    omg200  = { DifficultyMultiplier = 2.0, moreSpells = true,  label = 'OMG 4+2 (200% Bot XP Bonus)' },
}
local RandomModes = { 'normal', 'omg', 'omg80', 'omgra', 'omgra80', 'omgra60', 'omgult', 'omg200' }

-- Picks the mode for this load. Returns the mode key.
-- Globals (BuffActiveMode, BuffGodmode) survive script_reload_code, locals do not.
local function SelectGameMode()
    local sRequest = BuffModeRequest
    BuffModeRequest = nil

    -- Once pre-game starts, extra spells may already be handed out, so the mode can't change any more.
    if BuffActiveMode and GameRules:State_Get() >= DOTA_GAMERULES_STATE_PRE_GAME then
        if sRequest and sRequest ~= BuffActiveMode then
            GameRules:SendCustomMessage('Game Mode is locked after pre-game starts. Still: '..GameModes[BuffActiveMode].label, 0, 0)
        end
        return BuffActiveMode
    end

    -- No request (old 'script_reload_code bots/Buff/buff' command) behaves like Random.
    if sRequest == nil or sRequest == 'random' or GameModes[sRequest] == nil then
        if sRequest and sRequest ~= 'random' then
            GameRules:SendCustomMessage('Unknown game mode "'..tostring(sRequest)..'", picking at random.', 0, 0)
        end
        sRequest = RandomModes[RandomInt(1, #RandomModes)]
    end

    BuffActiveMode = sRequest
    BuffGodmode = nil -- re-roll god mode for the new mode
    GameRules:SendCustomMessage('Game Mode: '..GameModes[sRequest].label, 0, 0)
    return sRequest
end

function Buff:Init()
    if not BuffEnabled then
        GameRules:SendCustomMessage('Buff mode enabled!', 0, 0)
        BuffEnabled = true
    end

    local tMode = GameModes[SelectGameMode()]
    bBuffFlags.morespells.enable = tMode.moreSpells
    bBuffFlags.morespells.rerollOnDeath = tMode.rerollOnDeath == true
    if SpellMode.SetEnabled then
        SpellMode.SetEnabled(bBuffFlags.morespells.enable)
    end
    if SpellMode.SetRerollOnDeath then
        SpellMode.SetRerollOnDeath(bBuffFlags.morespells.rerollOnDeath)
    end
    if SpellMode.SetBotUltimateCount then
        SpellMode.SetBotUltimateCount(tMode.botUltimates or 1)
    end

    -- Keep god mode state across reloads so it can't be re-rolled or re-triggered mid-game.
    if BuffGodmode == nil then
        BuffGodmode = bBuffFlags.godmode
        BuffGodmode.StartTime = RandomInt(40, 59)
        BuffGodmode.KillThreshold = RandomInt(40, 49)
        -- GameRules:SendCustomMessage("Godmode StartTime:"..tostring(BuffGodmode.StartTime), -1, 0)
        -- GameRules:SendCustomMessage("Godmode KillThreshold:"..tostring(BuffGodmode.KillThreshold), -1, 0)
    end
    BuffGodmode.DifficultyMultiplier = tMode.DifficultyMultiplier
    bBuffFlags.godmode = BuffGodmode

    -- How many times all players combined may use '-omgrefresh' in OMGRA modes (normal OMG uses the
    -- skill-point / level-4 lock instead, with unlimited refreshes before locking). Set with 'omg_refresh_limit <n>'.
    -- Globals, so the convar is registered once and the shared used count survives script_reload_code.
    if not BuffRefreshConvarRegistered then
        Convars:RegisterConvar('omg_refresh_limit', '15', "Total shared uses of -omgrefresh per match (OMGRA modes)", 0)
        BuffRefreshConvarRegistered = true
    end
    -- Migrate old per-player counts on hot reload, without restoring spent uses.
    if type(BuffRefreshUsed) == 'table' then
        local nTotal = 0
        for _, nCount in pairs(BuffRefreshUsed) do
            if type(nCount) == 'number' then nTotal = nTotal + nCount end
        end
        BuffRefreshUsed = nTotal
    elseif type(BuffRefreshUsed) ~= 'number' then
        BuffRefreshUsed = 0
    end

    -- '-omgrefresh' deadline for OMGRA modes (normal OMG uses the skill-point / level-4 lock instead).
    -- Set in the console with 'omg_refresh_deadline <minutes>'.
    if not BuffRefreshDeadlineConvarRegistered then
        Convars:RegisterConvar('omg_refresh_deadline', '10', "Minutes after the game starts until -omgrefresh stops working (OMGRA modes)", 0)
        BuffRefreshDeadlineConvarRegistered = true
    end

    -- '-omgrefresh' in chat: re-roll only the extra spells of the player who typed it.
    -- Reloading must not stack a second listener, so the old one is removed first.
    if BuffChatListener then
        StopListeningToGameEvent(BuffChatListener)
    end
    BuffChatListener = ListenToGameEvent('player_chat', function(event)
        local sText = string.lower(string.gsub(tostring(event.text or ''), '^%s*(.-)%s*$', '%1'))
        if sText ~= '-omgrefresh' then return end

        local nPlayerID = event.playerid
        if nPlayerID == nil or not PlayerResource:IsValidPlayerID(nPlayerID) then return end
        local sPlayerName = PlayerResource:GetPlayerName(nPlayerID)

        if not bBuffFlags.morespells.enable then
            GameRules:SendCustomMessage('-omgrefresh only works in OMG modes.', 0, 0)
            return
        end

        local hero = PlayerResource:GetSelectedHeroEntity(nPlayerID)

        -- Normal OMG modes defer precaching until the player locks in (first skill point spent or level 4);
        -- while unlocked, refreshes are unlimited (the legacy 10-minute deadline and shared 15-use cap are disabled).
        if not bBuffFlags.morespells.rerollOnDeath then
            if SpellMode.IsRefreshLocked and SpellMode.IsRefreshLocked(hero) then
                GameRules:SendCustomMessage(sPlayerName..': -omgrefresh is locked once you spend a skill point or reach level 4.', 0, 0)
                return
            end

            if SpellMode.RefreshHeroNow(hero) then
                GameRules:SendCustomMessage('Refreshing '..sPlayerName..'\'s extra spells...', 0, 0)
            else
                GameRules:SendCustomMessage(sPlayerName..': your extra spells aren\'t ready (not handed out yet, or a refresh is in progress).', 0, 0)
            end
            return
        end

        -- OMGRA modes (reroll on death): keep the deadline and shared limit for manual -omgrefresh.
        local nDeadline = math.max(Convars:GetInt('omg_refresh_deadline') or 10, 0)
        if GameRules:GetDOTATime(false, false) > nDeadline * 60 then
            GameRules:SendCustomMessage(sPlayerName..': -omgrefresh is only available in the first '..nDeadline..' minutes of the game.', 0, 0)
            return
        end

        local nLimit = math.max(Convars:GetInt('omg_refresh_limit') or 15, 0)
        local nUsed = BuffRefreshUsed
        if nUsed >= nLimit then
            GameRules:SendCustomMessage(sPlayerName..': shared -omgrefresh limit reached ('..nUsed..'/'..nLimit..' used).', 0, 0)
            return
        end

        if SpellMode.RefreshHeroNow(hero) then
            BuffRefreshUsed = nUsed + 1
            GameRules:SendCustomMessage('Refreshing '..sPlayerName..'\'s extra spells... ('..(nLimit - nUsed - 1)..' shared uses left)', 0, 0)
        else
            GameRules:SendCustomMessage(sPlayerName..': your extra spells aren\'t ready (not handed out yet, or a refresh is in progress).', 0, 0)
        end
    end, nil)

    -- Reloading must not stack a second think loop on top of the old one.
    if BuffTimerName then
        Timers:RemoveTimer(BuffTimerName)
    end

    BuffTimerName = Timers:CreateTimer(function()
        CheckHeroTables()

        local nBotHeroes = GetHeroes(HeroTable.bot)
        local nAllHeroes = GetHeroes(HeroTable.all)

        for _, hero in pairs(nAllHeroes) do
            -- Facet Change
            if bBuffFlags.facets.change and GameRules:GetDOTATime(false, true) < 0 then
                if not hero.facet_flag then
                    F.ChangeHeroFacet(hero)
                end
            end
        end

        for _, hero in pairs(nBotHeroes) do
            if hero and hero:IsAlive() then
                -- Spell Usage
                if bBuffFlags.spellUsage then
                    if S.AbilityUsageHeroList[hero:GetUnitName()] then
                        S.AbilityUsageThink(hero)
                    end
                end
            end
        end

        -- More Spells
        if bBuffFlags.morespells.enable and GameRules:State_Get() >= DOTA_GAMERULES_STATE_PRE_GAME then
            local hHeroList = (bBuffFlags.morespells.humans and nAllHeroes) or nBotHeroes
            for _, hero in pairs(hHeroList) do
                if hero then
                    -- OMGRA: a hero that died re-rolls its extra spells while it is dead. Retried every tick
                    -- until accepted (spells not handed out yet, or a refresh still in progress).
                    if bBuffFlags.morespells.rerollOnDeath then
                        if hero:IsAlive() then
                            hero.spellDeathReroll = nil
                        elseif hero.spellDeathReroll == nil and not hero:IsReincarnating() then
                            hero.spellDeathReroll = false
                        end
                        if hero.spellDeathReroll == false and SpellMode.RequestRefresh(hero, true) then
                            hero.spellDeathReroll = true
                        end
                    end

                    SpellMode.InitMoreSpells(hero, HeroTable.all)
                end
            end
        end

        if GameRules:GetDOTATime(false, false) > 0 then
            -- Mana
            for _, hero in pairs(nBotHeroes) do
                if  hero then
                    if (bBuffFlags.mana_regen.radiant and hero:GetTeam() == DOTA_TEAM_GOODGUYS)
                    or (bBuffFlags.mana_regen.dire and hero:GetTeam() == DOTA_TEAM_BADGUYS)
                    then
                        local nManaCost = 0
                        for i = 0, hero:GetAbilityCount() - 1 do
                            local hAbility = hero:GetAbilityByIndex(i)
                            if hAbility then nManaCost = nManaCost + hAbility:GetManaCost(-1) end
                        end

                        local idx = {0, 1, 2, 3, 4, 5, 15, 16}
                        for _, i in ipairs(idx) do
                            local hItem = hero:GetItemInSlot(i)
                            if hItem then nManaCost = nManaCost + hItem:GetManaCost(-1) end
                        end

                        hero:SetBaseManaRegen(((math.max(nManaCost - hero:GetMana(), 0)) / 30))
                    end
                end
            end

            -- Towers
            T.HandleTowerBuff(DOTA_TEAM_GOODGUYS, bBuffFlags.towers.radiant)
            T.HandleTowerBuff(DOTA_TEAM_BADGUYS, bBuffFlags.towers.dire)

            -- Neutral Items
            local hHeroList = {}
            if bBuffFlags.neutrals.radiant then
                for _, h in pairs(HeroTable.bot[DOTA_TEAM_GOODGUYS]) do
                    table.insert(hHeroList, h)
                end
            end
            if bBuffFlags.neutrals.dire then
                for _, h in pairs(HeroTable.bot[DOTA_TEAM_BADGUYS]) do
                    table.insert(hHeroList, h)
                end
            end

            NeutralItems.GiveNeutralItems(hHeroList)

            -- Gold, Experience, and Stats
            if not Helper.IsTurboMode() then
                local isGodmodeDone = false
                for _, hero in pairs(nBotHeroes) do
                    if hero then
                        local nTeam = hero:GetTeam()
                        if (bBuffFlags.gpm.radiant and nTeam == DOTA_TEAM_GOODGUYS)
                        or (bBuffFlags.gpm.dire and nTeam == DOTA_TEAM_BADGUYS)
                        then
                            GPM.UpdateBotGold(hero, HeroTable.all[hero:GetTeam()], bBuffFlags.godmode)
                        end

                        if (bBuffFlags.xpm.radiant and nTeam == DOTA_TEAM_GOODGUYS)
                        or (bBuffFlags.xpm.dire and nTeam == DOTA_TEAM_BADGUYS)
                        then
                            XP.UpdateXP(hero, HeroTable.all[hero:GetTeam()], bBuffFlags.godmode)
                        end

                        if (bBuffFlags.stats.radiant and nTeam == DOTA_TEAM_GOODGUYS)
                        or (bBuffFlags.stats.dire and nTeam == DOTA_TEAM_BADGUYS)
                        then
                            isGodmodeDone = Stats.UpdateStats(hero, bBuffFlags.godmode)
                        end
                    end
                end

                if isGodmodeDone then
                    bBuffFlags.godmode.done = true
                    GameRules:SendCustomMessage("God mode enabled!", -1, 0)
                end
            end
        end

        return 1
    end)
end

Buff:Init()