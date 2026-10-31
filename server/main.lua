local runtime = ExHFSMRuntime
CreateThread(function()
    while not runtime.stopped do Wait(runtime.scheduler:pump()) end
end)
AddEventHandler('onResourceStop', function(resource)
    if resource == GetCurrentResourceName() then
        runtime.stopped = true
        runtime.registry:cleanup()
    else runtime.registry:cleanup(resource) end
end)
