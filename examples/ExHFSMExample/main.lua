-- Explicitly started demo; no game entities, player state or external modules.
CreateThread(function()
    Wait(250)
    local hfsm = exports.ExHFSM
    local oldSignal
    local definition = {
        id = 'Incident', kind = 'machine', initial = 'Patrol',
        states = {
            { id = 'Patrol', kind = 'state' },
            { id = 'Engage', kind = 'hybrid', initial = 'Pursue', needsExitTime = true,
                onEnter = function(ctx) print('Engage entered: ' .. ctx.handle) end,
                states = {
                    { id = 'Pursue', kind = 'state' },
                    { id = 'Secure', kind = 'state', needsExitTime = true,
                        onExitRequest = function(ctx) oldSignal = ctx end,
                        canExit = function(ctx) return ctx.data.secured == true end },
                },
                transitions = {
                    { id = 'arrived', kind = 'poll', from = 'Pursue', to = 'Secure', guard = function(ctx) return ctx.data.arrived == true end },
                    { id = 'release', kind = 'poll', from = 'Secure', to = '$exit' },
                } },
            { id = 'Return', kind = 'state' }, { id = 'Dead', kind = 'state' },
        },
        transitions = {
            { id = 'detect', kind = 'trigger', event = 'suspect_seen', from = 'Patrol', to = 'Engage' },
            { id = 'finish', kind = 'trigger', event = 'finish', from = 'Engage', to = 'Return' },
            { id = 'death', kind = 'poll', from = '*', to = 'Dead', forceInstantly = true, guard = function(ctx) return ctx.data.dead == true end },
        },
    }
    local handle, err = hfsm:CreateMachine(definition, { label = 'Incident example', driver = 'manual',
        context = {}, debugContextKeys = { 'arrived', 'secured', 'dead' } })
    assert(handle, err)
    assert(hfsm:Start(handle)); assert(hfsm:Trigger(handle, 'suspect_seen')); assert(hfsm:Tick(handle, 100))
    assert(hfsm:Trigger(handle, 'finish')); assert(hfsm:Tick(handle, 100))
    assert(hfsm:SetContext(handle, { arrived = true })); assert(hfsm:Tick(handle, 100))
    assert(hfsm:Tick(handle, 100))
    assert(hfsm:SetContext(handle, { arrived = true, secured = true })); assert(hfsm:Tick(handle, 100))
    assert(hfsm:GetSnapshot(handle).activePath[1] == '/Return')
    local accepted, stale = hfsm:StateCanExit(handle, oldSignal.statePath, oldSignal.entryToken, oldSignal.exitRequestToken)
    assert(accepted == false and stale == 'stale_token')
    assert(hfsm:Stop(handle)); assert(hfsm:Start(handle))
    assert(hfsm:Trigger(handle, 'suspect_seen')); assert(hfsm:SetContext(handle, { dead = true })); assert(hfsm:Tick(handle, 100))
    assert(hfsm:GetSnapshot(handle).activePath[1] == '/Dead')
    print('[ExHFSM example] PASS delayed exit, stale signal, restart, forced poll wins trigger')
    -- Keep terminal state visible for the read-only debugger until resource stop.
end)
