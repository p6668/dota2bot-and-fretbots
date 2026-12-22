-- Loaded by the OMGRefresh console alias; see bots/Buff/README.md.
-- Re-rolls every hero's extra OMG spells immediately (works even while paused).
-- Buff isn't reloaded: BuffSpellRefreshGen is also bumped so any hero not initialized yet
-- stays in sync on the next timer tick (bots/Buff/SpellsMore.lua).
-- every OMG mode key starts with 'omg' (omg, omg80, omgra, omgra80)
if not string.find(BuffActiveMode or '', '^omg') then
    GameRules:SendCustomMessage('OMGRefresh only works in OMG modes.', 0, 0)
elseif GameRules:State_Get() < DOTA_GAMERULES_STATE_PRE_GAME then
    GameRules:SendCustomMessage('Extra spells are handed out when pre-game starts; nothing to refresh yet.', 0, 0)
else
    BuffSpellRefreshGen = (BuffSpellRefreshGen or 0) + 1
    local SpellMode = require('bots/Buff/SpellsMore')
    if SpellMode and SpellMode.RefreshAllNow then
        SpellMode.RefreshAllNow()
    end
    if string.find(BuffActiveMode or '', '^omgra') then
        GameRules:SendCustomMessage('Refreshing everyone\'s extra spells...', 0, 0)
    else
        GameRules:SendCustomMessage('Refreshing unlocked heroes\' extra spells...', 0, 0)
    end
end
