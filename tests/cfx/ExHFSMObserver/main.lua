local side = IsDuplicityVersion() and 'server' or 'client'
local observed, owner
AddEventHandler('ExHFSMProbe:shared:handle', function(handle, resource)
    observed, owner = handle, resource
    local value, err = exports.ExHFSM:GetSnapshot(handle)
    assert(value == nil and err == 'not_owner')
    local ok, reason = exports.ExHFSM:Trigger(handle, 'forged')
    assert(ok == false and reason == 'not_owner')
    print(('[ExHFSM observer/%s] PASS read/write owner isolation'):format(side))
end)
local function stopped(resource)
    if resource ~= owner then return end
    SetTimeout(100, function()
        local value, err = exports.ExHFSM:GetSnapshot(observed)
        assert(value == nil and err == 'invalid_handle')
        print(('[ExHFSM observer/%s] PASS owner-stop invalidates handle'):format(side))
    end)
end
AddEventHandler(IsDuplicityVersion() and 'onResourceStop' or 'onClientResourceStop', stopped)
if IsDuplicityVersion() and GetConvarInt('exhfsm_test_autostop', 0) == 1 then
    SetTimeout(1500, function() StopResource('ExHFSMProbe') end)
    SetTimeout(2500, function() ExecuteCommand('quit "ExHFSM_validation_complete"') end)
end
