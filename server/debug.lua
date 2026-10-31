local runtime = ExHFSMRuntime
if not runtime.config.debug then return end
local config = require 'config.server'
local U = require 'shared.core.util'
local sessions, rates = {}, {}
local channel = 'ExHFSM:client:debugSnapshot'

local function authorized(player)
    return type(player) == 'number' and player > 0 and GetPlayerName(player) ~= nil
        and IsPlayerAceAllowed(player, config.ace)
end
local function limited(player)
    local now = runtime.now()
    local rate = rates[player]
    if not rate or now - rate.since >= 1000 then rate = { since = now, count = 0 }; rates[player] = rate end
    rate.count = rate.count + 1
    return rate.count > config.requestsPerSecond
end
local function send(player, session, kind, data)
    session.sequence = session.sequence + 1
    TriggerClientEvent(channel, player, { session = session.id, sequence = session.sequence,
        requestId = session.requestId, kind = kind, data = data })
end
local function close(player, reason)
    local session = sessions[player]
    if session then send(player, session, 'closed', { reason = reason }); sessions[player] = nil end
end
local function graph(player, session, machine)
    local encoded = json.encode(machine.compiled.graph)
    if #encoded > config.graphBytes then send(player, session, 'error', { message = 'graph_too_large' }); return false end
    local total = math.ceil(#encoded / config.chunkBytes)
    for index = 1, total do
        send(player, session, 'graphChunk', { handle = machine.handle, graphVersion = machine.compiled.graph.graphVersion,
            index = index, total = total, bytes = #encoded,
            chunk = encoded:sub((index - 1) * config.chunkBytes + 1, index * config.chunkBytes) })
    end
    return true
end
RegisterNetEvent('ExHFSM:server:debugSubscribe', function(request)
    local player = source
    if limited(player) then return end
    if not authorized(player) then close(player, 'not_authorized'); return end
    if type(request) ~= 'table' or not U.string(request.action, 16) then return end
    if request.action == 'open' then
        if not U.string(request.requestId, 128) then return end
        local count = 0; for _ in pairs(sessions) do count = count + 1 end
        if not sessions[player] and count >= config.maxSubscribers then
            TriggerClientEvent(channel, player, { kind = 'denied', requestId = request.requestId, data = { reason = 'subscriber_limit' } })
            return
        end
        local session = { id = runtime.token(), sequence = 0, requestSequence = 0,
            requestId = request.requestId, touched = runtime.now(), lastAuth = 0 }
        sessions[player] = session
        send(player, session, 'opened', {})
        return
    end
    local session = sessions[player]
    if not session or request.session ~= session.id or not U.integer(request.sequence, 1, 2147483647)
        or request.sequence <= session.requestSequence then return end
    session.requestSequence, session.touched = request.sequence, runtime.now()
    if request.action == 'select' then
        if request.side ~= 'client' and request.side ~= 'server' then return end
        if not U.string(request.handle, 256) then return end
        if request.side == 'server' and not runtime.registry.instances[request.handle] then return end
        session.handle = request.side == 'server' and request.handle or nil
        session.graphVersion, session.snapshotVersion = nil, nil
    elseif request.action == 'heartbeat' then
        -- Authorization is rechecked above and by the push loop below.
    end
end)
RegisterNetEvent('ExHFSM:server:debugUnsubscribe', function(id)
    local player = source
    if sessions[player] and sessions[player].id == id then close(player, 'closed') end
end)
AddEventHandler('playerDropped', function() sessions[source], rates[source] = nil, nil end)

CreateThread(function()
    while not runtime.stopped do
        local now = runtime.now()
        for player, session in pairs(sessions) do
            if not authorized(player) or now - session.touched > config.sessionTimeoutMs then close(player, 'expired')
            else
                if now - session.lastAuth >= 1000 then
                    session.lastAuth = now
                    send(player, session, 'authorized', {})
                end
                local list = runtime.registry:list()
                local encoded = json.encode(list)
                if encoded ~= session.list then session.list = encoded; send(player, session, 'list', list) end
                if session.handle then
                    local m = runtime.registry.instances[session.handle]
                    if not m then
                        send(player, session, 'removed', { handle = session.handle }); session.handle = nil
                    else
                        if session.graphVersion ~= m.compiled.graph.graphVersion then
                            if graph(player, session, m) then session.graphVersion = m.compiled.graph.graphVersion end
                        end
                        if session.snapshotVersion ~= m.snapshot.snapshotVersion then
                            session.snapshotVersion = m.snapshot.snapshotVersion
                            send(player, session, 'snapshot', runtime.registry:debugSnapshot(m.handle))
                        end
                    end
                end
            end
        end
        Wait(config.pushIntervalMs)
    end
end)
