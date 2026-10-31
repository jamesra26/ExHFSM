local runtime = ExHFSMRuntime
CreateThread(function()
    while not runtime.stopped do Wait(runtime.scheduler:pump()) end
end)
AddEventHandler('onClientResourceStop', function(resource)
    if resource == GetCurrentResourceName() then
        runtime.stopped = true
        SetNuiFocus(false, false)
        runtime.registry:cleanup()
    else runtime.registry:cleanup(resource) end
end)
