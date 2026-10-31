local T = require 'tests.support'
local U = require 'shared.core.util'
local function harness()
    local r = T.registry()
    local now, handlers, commands, callbacks, messages, network, threads, focus = 0, {}, {}, {}, {}, {}, {}, false
    local env = setmetatable({
        ExHFSMRuntime = { config = { debug = true }, registry = r, stopped = false,
            now = function() return now end, token = function() return 'request-' .. now end },
        RegisterNetEvent = function(name, fn) handlers[name] = fn end,
        RegisterCommand = function(name, fn) commands[name] = fn end,
        RegisterNUICallback = function(name, fn) callbacks[name] = fn end,
        AddEventHandler = function(name, fn) handlers[name] = fn end,
        GetCurrentResourceName = function() return 'ExHFSM' end,
        SetNuiFocus = function(value) focus = value end,
        SendNUIMessage = function(message) messages[#messages + 1] = U.copy(message) end,
        TriggerServerEvent = function(name, data) network[#network + 1] = { name = name, data = U.copy(data) } end,
        CreateThread = function(fn) threads[#threads + 1] = coroutine.create(fn) end,
        Wait = coroutine.yield, json = { encode = T.encode }, lib = { notify = function() end },
    }, { __index = _G })
    assert(loadfile('/hfsm/client/debug.lua', 't', env))()
    local h = { r = r, messages = messages, network = network, handlers = handlers, commands = commands, callbacks = callbacks }
    function h.pump(time)
        now = time
        for _, co in ipairs(threads) do local ok, err = coroutine.resume(co); assert(ok, err) end
    end
    function h.receive(message) handlers['ExHFSM:client:debugSnapshot'](message) end
    function h.focus() return focus end
    function h.open()
        commands.exhfsm()
        local id = network[#network].data.requestId
        h.receive({ kind = 'opened', requestId = id, session = 'session', sequence = 1, data = {} })
        return id
    end
    return h
end
T.test('local debugger requires grant, closes on expiry and ignores old grant', function()
    local h = harness(); h.commands.exhfsm(); assert(not h.focus())
    local request = h.network[1].data.requestId
    h.receive({ kind = 'opened', requestId = 'old', session = 'old', sequence = 1, data = {} }); assert(not h.focus())
    h.receive({ kind = 'opened', requestId = request, session = 'session', sequence = 1, data = {} }); assert(h.focus())
    h.pump(2600); assert(not h.focus())
    h.receive({ kind = 'opened', requestId = request, session = 'session', sequence = 1, data = {} }); assert(not h.focus())
end)
T.test('local snapshot redaction, stale sequence rejection, close focus cleanup', function()
    local h = harness(); h.open()
    local machine = T.create(h.r, nil, { driver = 'manual', context = { secret = 'hidden' } })
    h.callbacks.select({ side = 'client', handle = machine }, function(result) assert(result.ok) end)
    h.pump(200)
    local found = false
    for _, message in ipairs(h.messages) do
        if message.kind == 'snapshot' then found = true; T.eq(message.data.context, {}) end
    end
    assert(found)
    local before = #h.messages
    h.receive({ kind = 'closed', requestId = 'request-0', session = 'session', sequence = 1, data = {} })
    T.eq(#h.messages, before); assert(h.focus())
    h.callbacks.close({}, function(result) assert(result.ok) end); assert(not h.focus())
    T.eq(h.network[#h.network].name, 'ExHFSM:server:debugUnsubscribe')
end)
T.test('oversized or out-of-order graph chunks cannot reach NUI', function()
    local h = harness(); local id = h.open()
    h.callbacks.select({ side = 'server', handle = 'remote' }, function(result) assert(result.ok) end)
    for index, data in ipairs({
        { handle = 'remote', index = 1, total = 17, bytes = 270000, chunk = 'x' },
        { handle = 'remote', index = 2, total = 2, bytes = 10, chunk = 'x' },
        { handle = 'remote', index = 1, total = 1, bytes = 20000, chunk = string.rep('x', 20000) },
    }) do h.receive({ kind = 'graphChunk', requestId = id, session = 'session', sequence = index + 1, data = data }) end
    for _, message in ipairs(h.messages) do assert(message.kind ~= 'graph') end
end)
print(('ExHFSM client bridge: %d tests passed'):format(T.count))
