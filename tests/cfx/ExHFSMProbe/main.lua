-- Opt-in real Cfx function-reference verification, on both sides.
local side = IsDuplicityVersion() and 'server' or 'client'
local hfsm = exports.ExHFSM
local handles = {}
local function create(definition)
    local h, err = hfsm:CreateMachine(definition, { driver = 'manual' })
    assert(h, err); handles[#handles + 1] = h; return h
end
local function definition(callback)
    return { id = 'Probe', kind = 'machine', initial = 'Nested', states = {
        { id = 'Nested', kind = 'hybrid', initial = 'Leaf', states = {
            { id = 'Leaf', kind = 'state', onEnter = callback },
        } },
    } }
end
CreateThread(function()
    Wait(250)
    local ok, err = xpcall(function()
        local owner, entry, invoking
        local h = create(definition(function(ctx)
            owner, entry, invoking = ctx.owner, ctx.entryToken, GetInvokingResource()
            assert(ctx.statePath == '/Nested/Leaf')
            local reentered, why = hfsm:Tick(ctx.handle, 1)
            assert(reentered == false and why == 'callback_reentry', tostring(why))
        end))
        assert(hfsm:Start(h)); assert(owner == GetCurrentResourceName()); assert(type(entry) == 'string')
        assert(invoking == 'ExHFSM', 'callback caller identity: ' .. tostring(invoking))
        local snapshot = hfsm:GetSnapshot(h); assert(snapshot.activePath[2] == '/Nested/Leaf')
        assert(hfsm:Stop(h)); assert(hfsm:Start(h)); assert(hfsm:DestroyMachine(h))
        local missing, why = hfsm:GetSnapshot(h)
        assert(missing == nil and why == 'invalid_handle', ('stale query returned %s / %s'):format(tostring(missing), tostring(why)))

        h = create(definition(function() error('intentional probe error') end))
        local started, fault = hfsm:Start(h)
        assert(started == false and fault == 'callback_error', 'remote exception not detected: ' .. tostring(fault))
        assert(hfsm:GetSnapshot(h).status == 'faulted'); assert(hfsm:DestroyMachine(h))

        local continued = false
        h = create(definition(function() Wait(25); continued = true end))
        started, fault = hfsm:Start(h)
        assert(started == false and fault == 'callback_error', 'remote Wait not detected: ' .. tostring(fault))
        assert(hfsm:GetSnapshot(h).status == 'faulted')
        Wait(75)
        assert(hfsm:GetSnapshot(h).status == 'faulted', 'remote continuation resumed core')
        print(('[ExHFSM probe/%s] remote continuation after Wait=%s (outside core control)'):format(side, tostring(continued)))
        assert(hfsm:DestroyMachine(h))

        local automatic, autoErr = hfsm:CreateMachine(definition(function() end), { tickIntervalMs = 10 })
        assert(automatic, autoErr)
        assert(hfsm:SetTickInterval(automatic, 20)); assert(hfsm:Start(automatic))
        local stepped, driverErr = hfsm:Tick(automatic, 1)
        assert(stepped == false and driverErr == 'wrong_driver')
        Wait(120)
        assert(hfsm:GetSnapshot(automatic).tick >= 1, 'auto scheduler did not advance')
        assert(hfsm:DestroyMachine(automatic))
        print(('[ExHFSM probe/%s] PASS auto scheduler and driver isolation'):format(side))

        h = create(definition(function() end)); assert(hfsm:Start(h))
        -- Internal test event; receiver is another opt-in test resource.
        TriggerEvent('ExHFSMProbe:shared:handle', h, GetCurrentResourceName())
        print(('[ExHFSM probe/%s] PASS nested references, owner, reentry, throw, Wait, stale handles'):format(side))
    end, debug.traceback)
    if not ok then print(('[ExHFSM probe/%s] FAIL %s'):format(side, err)) end
end)
AddEventHandler('onResourceStop', function(resource)
    if resource == GetCurrentResourceName() then handles = {} end
end)
