local runtime = ExHFSMRuntime
local U = require 'shared.core.util'
local state = { sequence = 0, requestSequence = 0, serverList = {}, localList = {} }
local function nui(kind, data) SendNUIMessage({ type = 'ExHFSM', kind = kind, data = data }) end
local function close()
    if state.session then TriggerServerEvent('ExHFSM:server:debugUnsubscribe', state.session) end
    state = { sequence = 0, requestSequence = 0, serverList = {}, localList = {} }
    SetNuiFocus(false, false)
    nui('closed', {})
end
local function request(action, fields)
    if not state.session then return end
    state.requestSequence = state.requestSequence + 1
    local data = fields or {}
    data.action, data.session, data.sequence = action, state.session, state.requestSequence
    TriggerServerEvent('ExHFSM:server:debugSubscribe', data)
end
local function list()
    local combined = {}
    for _, m in ipairs(state.localList) do combined[#combined + 1] = m end
    for _, m in ipairs(state.serverList) do combined[#combined + 1] = m end
    nui('list', combined)
end
RegisterCommand('exhfsm', function()
    if not runtime.config.debug then lib.notify({ description = 'ExHFSM debug is disabled.', type = 'error' }); return end
    if state.session or state.requestId then close(); return end
    state.requestId, state.openedAt = runtime.token(), runtime.now()
    TriggerServerEvent('ExHFSM:server:debugSubscribe', { action = 'open', requestId = state.requestId })
end, false)
RegisterNetEvent('ExHFSM:client:debugSnapshot', function(message)
    if type(message) ~= 'table' or not state.requestId or message.requestId ~= state.requestId then return end
    if message.kind == 'denied' then close(); return end
    if message.kind == 'opened' then
        if state.session or not U.string(message.session, 256) or message.sequence ~= 1 then return end
        state.session, state.authorizedAt = message.session, runtime.now()
        SetNuiFocus(true, true); nui('opened', {})
    end
    if message.session ~= state.session or not U.integer(message.sequence, 1, 2147483647)
        or message.sequence <= state.sequence then return end
    state.sequence = message.sequence
    local kind, data = message.kind, message.data
    if kind == 'closed' then close()
    elseif kind == 'authorized' then state.authorizedAt = runtime.now()
    elseif kind == 'list' then state.serverList = data; list()
    elseif kind == 'graphChunk' and state.side == 'server' and type(data) == 'table' and data.handle == state.handle then
        if not U.integer(data.total, 1, 16) or not U.integer(data.index, 1, data.total)
            or not U.integer(data.bytes, 1, 262144) or type(data.chunk) ~= 'string' or #data.chunk > 16384 then return end
        if data.index == 1 then state.assembly = { version = data.graphVersion, total = data.total, bytes = data.bytes, size = 0, chunks = {} } end
        local assembly = state.assembly
        if not assembly or assembly.version ~= data.graphVersion or assembly.total ~= data.total or assembly.bytes ~= data.bytes
            or data.index ~= #assembly.chunks + 1 then return end
        assembly.size = assembly.size + #data.chunk
        if assembly.size > assembly.bytes then state.assembly = nil; return end
        assembly.chunks[data.index] = data.chunk
        if data.index == data.total then
            if assembly.size == assembly.bytes then
                local ok, value = pcall(json.decode, table.concat(assembly.chunks))
                if ok then nui('graph', value) end
            end
            state.assembly = nil
        end
    elseif kind == 'snapshot' and state.side == 'server' and data.handle == state.handle then nui(kind, data)
    elseif kind == 'removed' and data.handle == state.handle then state.handle = nil; nui(kind, data)
    elseif kind == 'error' then nui(kind, data) end
end)
RegisterNUICallback('close', function(_, cb) close(); cb({ ok = true }) end)
RegisterNUICallback('select', function(data, cb)
    if not state.session or runtime.now() - state.authorizedAt > 2500 or type(data) ~= 'table'
        or not U.string(data.handle, 256) or (data.side ~= 'client' and data.side ~= 'server') then cb({ ok = false }); return end
    if data.side == 'client' and not runtime.registry.instances[data.handle] then cb({ ok = false }); return end
    state.handle, state.side, state.version, state.graph, state.assembly = data.handle, data.side, nil, nil, nil
    request('select', { handle = data.handle, side = data.side })
    cb({ ok = true })
end)
CreateThread(function()
    local lastHeartbeat = 0
    while not runtime.stopped do
        local now = runtime.now()
        if state.session then
            if now - state.authorizedAt > 2500 then close()
            else
                if now - lastHeartbeat >= 2000 then request('heartbeat'); lastHeartbeat = now end
                local localList = runtime.registry:list()
                local encoded = json.encode(localList)
                if encoded ~= state.listEncoded then state.localList, state.listEncoded = localList, encoded; list() end
                if state.side == 'client' and state.handle then
                    local m = runtime.registry.instances[state.handle]
                    if not m then nui('removed', { handle = state.handle }); state.handle = nil
                    else
                        if state.graph ~= m.compiled.graph.graphVersion then
                            state.graph = m.compiled.graph.graphVersion; nui('graph', m.compiled.graph)
                        end
                        if state.version ~= m.snapshot.snapshotVersion then
                            state.version = m.snapshot.snapshotVersion; nui('snapshot', runtime.registry:debugSnapshot(m.handle))
                        end
                    end
                end
            end
        elseif state.requestId and now - state.openedAt > 5000 then
            close(); lib.notify({ description = 'ExHFSM debug authorization unavailable.', type = 'error' })
        end
        Wait(state.session and 200 or 500)
    end
end)
AddEventHandler('onClientResourceStop', function(resource) if resource == GetCurrentResourceName() then close() end end)
