local T = require 'tests.support'
local U = require 'shared.core.util'
local function harness(enabled)
    local r, wall = T.registry({ debug = enabled })
    local clock, handlers, messages, threads, denied, counter = 0, {}, {}, {}, {}, 0
    local env = setmetatable({
        ExHFSMRuntime = { config = { debug = enabled }, registry = r, stopped = false,
            now = function() return clock end, token = function() counter = counter + 1; return 'session-' .. counter end },
        GetPlayerName = function(player) return player > 0 and 'player' or nil end,
        IsPlayerAceAllowed = function(player) return not denied[player] end,
        RegisterNetEvent = function(name, fn) handlers[name] = fn end,
        AddEventHandler = function(name, fn) handlers[name] = fn end,
        TriggerClientEvent = function(_, player, message) messages[#messages + 1] = { player = player, message = U.copy(message) } end,
        CreateThread = function(fn) threads[#threads + 1] = coroutine.create(fn) end,
        Wait = coroutine.yield, json = { encode = T.encode },
    }, { __index = _G })
    assert(loadfile('/hfsm/server/debug.lua', 't', env))()
    local function send(player, data)
        env.source = player
        handlers['ExHFSM:server:debugSubscribe'](data)
    end
    local function pump(ms)
        clock = ms; wall(ms)
        for _, co in ipairs(threads) do local ok, err = coroutine.resume(co); assert(ok, err) end
    end
    return { r = r, send = send, pump = pump, messages = messages, denied = denied, handlers = handlers, env = env }
end
T.test('debug disabled registers no network handlers', function() T.eq(harness(false).handlers, {}) end)
T.test('ACE, session cap, replay, rate limit, authorization revocation', function()
    local h = harness(true)
    h.denied[9] = true
    h.send(9, { action = 'open', requestId = 'denied' }); T.eq(#h.messages, 0)
    for i = 1, 8 do h.send(i, { action = 'open', requestId = tostring(i) }) end
    h.send(10, { action = 'open', requestId = 'overflow' }); T.eq(h.messages[#h.messages].message.kind, 'denied')
    local session = h.messages[1].message.session
    local machine = T.create(h.r)
    h.send(1, { action = 'select', session = 'old-session', sequence = 1, side = 'server', handle = machine })
    h.pump(200)
    for _, item in ipairs(h.messages) do assert(item.message.kind ~= 'snapshot') end
    h.send(1, { action = 'select', session = session, sequence = 1, side = 'server', handle = machine })
    h.pump(400)
    local snapshotCount = 0
    for _, item in ipairs(h.messages) do if item.message.kind == 'snapshot' then snapshotCount = snapshotCount + 1 end end
    T.eq(snapshotCount, 1)
    local previous = #h.messages
    h.send(1, { action = 'select', session = session, sequence = 1, side = 'server', handle = machine })
    h.pump(600); T.eq(#h.messages, previous)
    h.denied[1] = true; h.pump(800)
    local found = false
    for _, item in ipairs(h.messages) do if item.player == 1 and item.message.kind == 'closed' then found = true end end
    assert(found)
    -- A burst cannot rotate unlimited sessions.
    local before = #h.messages
    for _ = 1, 20 do h.send(2, { action = 'open', requestId = 'burst' }) end
    assert(#h.messages - before <= 4)
end)
T.test('graph chunk bounds, no unchanged push, redaction and destroy', function()
    local h = harness(true)
    local d = { id = 'Root', kind = 'machine', initial = 'S1', states = {}, transitions = {} }
    for i = 1, 200 do d.states[i] = { id = 'S' .. i, label = string.rep('x', 100), kind = 'state' } end
    local machine = T.create(h.r, d, { driver = 'manual', context = { secret = 'hidden', public = true }, debugContextKeys = { 'public' } })
    h.send(1, { action = 'open', requestId = 'one' }); local session = h.messages[1].message.session
    h.send(1, { action = 'select', session = session, sequence = 1, side = 'server', handle = machine })
    h.pump(200)
    local chunks = 0
    for _, item in ipairs(h.messages) do
        if item.message.kind == 'graphChunk' then
            chunks = chunks + 1
            local data = item.message.data; assert(#data.chunk <= 16384 and data.bytes <= 262144 and data.index <= data.total)
        elseif item.message.kind == 'snapshot' then T.eq(item.message.data.context, { public = true }) end
    end
    assert(chunks > 1)
    local previous = #h.messages; h.pump(400); T.eq(#h.messages, previous)
    T.call(h.r, 'DestroyMachine', machine); h.pump(600)
    T.eq(h.messages[#h.messages].message.kind, 'removed')
end)
print(('ExHFSM debug: %d tests passed'):format(T.count))
