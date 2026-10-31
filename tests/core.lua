local T = require 'tests.support'
local U = require 'shared.core.util'
local Scheduler = require 'shared.core.scheduler'
local test, call, eq = T.test, T.call, T.eq

test('enter, logic, sibling, self reentry and stop order', function()
    local log, r = {}, T.registry()
    local function state(id)
        return { id = id, kind = 'state', onEnter = function() log[#log + 1] = id .. '+' end,
            onLogic = function() log[#log + 1] = id .. '.' end, onExit = function() log[#log + 1] = id .. '-' end }
    end
    local d = T.definition(state('A'), state('B')); d.kind = 'hybrid'
    d.onEnter = function() log[#log + 1] = 'R+' end
    d.onLogic = function() log[#log + 1] = 'R.' end
    d.onExit = function() log[#log + 1] = 'R-' end
    local h = T.create(r, d)
    eq(log, {}); call(r, 'Start', h); call(r, 'Tick', h, 10)
    call(r, 'Trigger', h, 'go'); T.path(r, h, { '/A' }); call(r, 'Tick', h, 10)
    call(r, 'RequestStateChange', h, '/', 'B', { reenter = true }); call(r, 'Tick', h, 10)
    call(r, 'Stop', h)
    eq(log, { 'R+', 'A+', 'R.', 'A.', 'A-', 'B+', 'R.', 'B.', 'B-', 'B+', 'R.', 'B.', 'B-', 'R-' })
end)

test('frozen callback data and deferred commands', function()
    local r, h = T.registry()
    local seen = {}
    local d = T.definition({ id = 'A', kind = 'state', onLogic = function(ctx)
        seen[#seen + 1] = ctx.data.x
        call(r, 'SetContext', h, { x = 2 })
        call(r, 'Trigger', h, 'go')
        ctx.data.x = 99
    end })
    h = T.create(r, d, { driver = 'manual', context = { x = 1 } })
    call(r, 'Start', h); call(r, 'Tick', h, 100); T.path(r, h, { '/A' })
    eq(call(r, 'GetSnapshot', h).context, { x = 1 })
    call(r, 'Tick', h, 100); T.path(r, h, { '/B' })
    eq(call(r, 'GetSnapshot', h).context, { x = 2 }); eq(seen, { 1 })
end)

test('delayed exit, request once, stale tokens, no premature permission', function()
    local r, request, entries, count = T.registry(), nil, {}, 0
    local h = T.create(r, T.definition({ id = 'A', kind = 'state', needsExitTime = true,
        onEnter = function(ctx) entries[#entries + 1] = ctx end,
        onExitRequest = function(ctx) request = ctx; count = count + 1 end }))
    call(r, 'Start', h)
    T.error(r, 'StateCanExit', h, 'no_pending_exit', '/A', entries[1].entryToken, 'none')
    call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10); call(r, 'Tick', h, 10)
    T.path(r, h, { '/A' }); eq(count, 1)
    call(r, 'StateCanExit', h, '/A', request.entryToken, request.exitRequestToken)
    call(r, 'StateCanExit', h, '/A', request.entryToken, request.exitRequestToken)
    call(r, 'Tick', h, 10); T.path(r, h, { '/B' })
    T.error(r, 'StateCanExit', h, 'stale_token', '/A', request.entryToken, request.exitRequestToken)
    call(r, 'Stop', h); call(r, 'Start', h)
    T.error(r, 'StateCanExit', h, 'stale_token', '/A', request.entryToken, request.exitRequestToken)
end)

test('OnLogic permission commits after logic without target logic', function()
    local r, h, log = T.registry(), nil, {}
    h = T.create(r, T.definition({ id = 'A', kind = 'state', needsExitTime = true,
        onLogic = function(ctx)
            log[#log + 1] = 'A'
            if ctx.exitRequestToken then call(r, 'StateCanExit', h, ctx.statePath, ctx.entryToken, ctx.exitRequestToken) end
        end }, { id = 'B', kind = 'state', onLogic = function() log[#log + 1] = 'B' end }))
    call(r, 'Start', h); call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10)
    T.path(r, h, { '/B' }); eq(log, { 'A' })
end)

local function nested()
    return T.definition({ id = 'A', kind = 'hybrid', initial = 'Work', needsExitTime = true,
        canExit = function(ctx) return ctx.data.outer == true end,
        states = { { id = 'Work', kind = 'state' }, { id = 'Ready', kind = 'state', needsExitTime = true,
            canExit = function(ctx) return ctx.data.inner == true end } },
        transitions = {
            { id = 'next', kind = 'poll', from = 'Work', to = 'Ready', guard = function(ctx) return ctx.data.next == true end },
            { id = 'exit', kind = 'poll', from = 'Ready', to = '$exit' },
        } })
end
test('nested exit permits internal progress and hybrid AND gate', function()
    local r = T.registry(); local h = T.create(r, nested())
    call(r, 'Start', h); call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10)
    T.path(r, h, { '/A', '/A/Work' })
    call(r, 'SetContext', h, { next = true, inner = true }); call(r, 'Tick', h, 10)
    T.path(r, h, { '/A', '/A/Ready' })
    call(r, 'Tick', h, 10); T.path(r, h, { '/A', '/A/Ready' })
    call(r, 'SetContext', h, { outer = true, inner = true }); call(r, 'Tick', h, 10)
    T.path(r, h, { '/B' })
end)
test('force exit cannot bypass hybrid own gate; parent force can', function()
    local r = T.registry(); local d = nested(); d.states[1].transitions[2].forceInstantly = true
    local h = T.create(r, d)
    call(r, 'Start', h); call(r, 'SetContext', h, { next = true }); call(r, 'Tick', h, 10)
    call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10); T.path(r, h, { '/A', '/A/Ready' })
    call(r, 'RequestStateChange', h, '/', 'B', { forceInstantly = true }); call(r, 'Tick', h, 10)
    T.path(r, h, { '/B' })
end)
test('exit inactive until parent requests and immediate machine ignores descendants', function()
    local d = nested(); d.states[1].needsExitTime = false; d.states[1].initial = 'Ready'
    local r = T.registry(); local h = T.create(r, d)
    call(r, 'Start', h); call(r, 'Tick', h, 10); T.path(r, h, { '/A', '/A/Ready' })
    call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10); T.path(r, h, { '/B' })
end)
test('priority, FromAny and stable array order', function()
    for _, priority in ipairs({ 0, 2 }) do
        local r = T.registry(); local d = T.definition(nil, nil, {
            { id = 'specific', kind = 'poll', from = 'A', to = 'B', priority = priority },
            { id = 'any', kind = 'poll', from = '*', to = 'C' },
            { id = 'tie', kind = 'poll', from = '*', to = 'B' },
        }); d.states[3] = { id = 'C', kind = 'state' }
        local h = T.create(r, d); call(r, 'Start', h); call(r, 'Tick', h, 10)
        T.path(r, h, { priority == 0 and '/C' or '/B' })
    end
end)
test('forced child beats ordinary parent; ordinary parent beats child', function()
    for _, force in ipairs({ false, true }) do
        local r = T.registry(); local d = nested(); d.states[1].needsExitTime = false
        d.states[1].transitions[1].guard = nil; d.states[1].transitions[1].forceInstantly = force
        d.transitions[1] = { id = 'parent', kind = 'poll', from = 'A', to = 'B' }
        local h = T.create(r, d); call(r, 'Start', h); call(r, 'Tick', h, 10)
        T.path(r, h, force and { '/A', '/A/Ready' } or { '/B' })
    end
end)
test('FIFO events, dropped unmatched events, and bounded queue', function()
    local r = T.registry({ eventQueue = 2, eventBatch = 1 }); local h = T.create(r)
    call(r, 'Start', h); call(r, 'Trigger', h, 'missing'); call(r, 'Trigger', h, 'go')
    T.error(r, 'Trigger', h, 'queue_full', 'go')
    call(r, 'Tick', h, 10); T.path(r, h, { '/A' }); call(r, 'Tick', h, 10); T.path(r, h, { '/B' })
    eq(call(r, 'GetSnapshot', h).stats.triggersDropped, 1)
end)
test('one structural transition per tick even unconditional loops', function()
    local r = T.registry(); local h = T.create(r, T.definition(nil, nil, {
        { id = 'ab', kind = 'poll', from = 'A', to = 'B' }, { id = 'ba', kind = 'poll', from = 'B', to = 'A' },
    }))
    call(r, 'Start', h)
    for i = 1, 20 do call(r, 'Tick', h, 1); T.path(r, h, { i % 2 == 1 and '/B' or '/A' }) end
end)
test('callback error, yield and nonboolean guard isolate instances', function()
    for _, fn in ipairs({ function() error('bad') end, function() coroutine.yield() end, function() return 1 end }) do
        local r = T.registry(); local d = T.definition(); d.transitions[1].guard = fn
        local h, other = T.create(r, d), T.create(r)
        call(r, 'Start', h); call(r, 'Start', other); call(r, 'Trigger', h, 'go')
        T.error(r, 'Tick', h, 'callback_error', 10)
        eq(call(r, 'GetSnapshot', h).status, 'faulted'); T.path(r, h, {})
        call(r, 'Tick', other, 10); T.error(r, 'Start', h, 'invalid_status')
        call(r, 'DestroyMachine', h); T.error(r, 'GetGraph', h, 'invalid_handle')
    end
end)
test('partial enter compensation and failing exit never invoked twice', function()
    local r, log = T.registry(), {}
    local d = T.definition({ id = 'A', kind = 'state', onEnter = function() error('enter') end,
        onExit = function() log[#log + 1] = 'A'; error('exit') end }); d.kind = 'hybrid'
    d.onExit = function() log[#log + 1] = 'root' end
    local h = T.create(r, d); T.error(r, 'Start', h, 'callback_error')
    eq(log, { 'A', 'root' }); eq(call(r, 'GetSnapshot', h).lastError.phase, 'onEnter')
    call(r, 'DestroyMachine', h); eq(log, { 'A', 'root' })
end)
test('cross-instance lifecycle reentry rejected; last completed snapshot', function()
    local r, h = T.registry(); local other = T.create(r)
    h = T.create(r, T.definition({ id = 'A', kind = 'state', onLogic = function()
        T.error(r, 'Start', other, 'callback_reentry')
        T.error(r, 'Tick', h, 'callback_reentry', 10)
        eq(call(r, 'GetSnapshot', h).tick, 0)
    end }))
    call(r, 'Start', h); call(r, 'Tick', h, 10)
end)
test('validation, quotas, ownership and defensive copies', function()
    local r = T.registry({ maxOwnerInstances = 1 })
    local d = T.definition(); local h = T.create(r, d)
    d.states[1].id = 'changed'; eq(call(r, 'GetGraph', h).nodes[2].id, 'A')
    local value, err = r:call('intruder', 'GetGraph', h); eq(value, nil); eq(err, 'not_owner')
    T.error(r, 'CreateMachine', T.definition(), 'limit_exceeded')
    T.error(r, 'SetContext', h, 'invalid_argument', { bad = 0 / 0 })
    T.error(r, 'SetContext', h, 'invalid_argument', setmetatable({}, {}))
    local cycle = {}; cycle.self = cycle; T.error(r, 'SetContext', h, 'invalid_argument', cycle)
    T.error(r, 'SetContext', h, 'limit_exceeded', { string.rep('a', 9000), string.rep('b', 9000) })
    call(r, 'DestroyMachine', h)
    d = nested(); d.states[1].transitions = {}; T.error(r, 'CreateMachine', d, 'missing_exit_transition')
    d = T.definition(); d.states[2] = d.states[1]; T.error(r, 'CreateMachine', d, 'invalid_definition')
    d = T.definition(); d.transitions[1].to = '$exit'; T.error(r, 'CreateMachine', d, 'invalid_definition')
end)
test('clock wrap, driver isolation, scheduler clamp and interval edit', function()
    local raw = 4294967290; local clock = Scheduler.clock(function() return raw end)
    raw = 4; eq(clock(), 10)
    local r, wall = T.registry(); local h = T.create(r, nil, { driver = 'auto' })
    local s = Scheduler.new(r, r.adapter.now, 2)
    call(r, 'Start', h); T.error(r, 'Tick', h, 'wrong_driver', 10)
    wall(100); s:pump(); eq(call(r, 'GetSnapshot', h).tick, 1)
    call(r, 'SetTickInterval', h, 500); wall(599); s:pump(); eq(call(r, 'GetSnapshot', h).tick, 1)
    wall(70000); s:pump(); eq(call(r, 'GetSnapshot', h).nowMs, 60100); assert(s.metrics.discardedMs > 0)
end)
test('owner stop always removes handles and debug redaction', function()
    local r = T.registry(); local h = T.create(r, nil, { driver = 'manual', context = { secret = 'hidden', ok = 3 }, debugContextKeys = { 'ok' } })
    eq(r:debugSnapshot(h).context, { ok = 3 }); call(r, 'Start', h); r:cleanup('owner')
    eq(r:list(), {}); T.error(r, 'GetSnapshot', h, 'invalid_handle')
end)
test('deterministic replay', function()
    local snapshots = {}
    for i = 1, 2 do
        local r = T.registry(); local h = T.create(r, nested()); call(r, 'Start', h)
        call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 11)
        call(r, 'SetContext', h, { next = true }); call(r, 'Tick', h, 23)
        call(r, 'SetContext', h, { inner = true, outer = true }); call(r, 'Tick', h, 41)
        snapshots[i] = call(r, 'GetSnapshot', h)
    end
    eq(snapshots[1], snapshots[2])
end)
test('three machine levels propagate exit without empty active machines', function()
    local leaf = { id = 'Leaf', kind = 'state', needsExitTime = true, canExit = function(ctx) return ctx.data.ready == true end }
    local function wrap(id, child)
        return { id = id, kind = 'machine', needsExitTime = true, initial = child.id, states = { child },
            transitions = { { id = 'exit', kind = 'poll', from = child.id, to = '$exit' } } }
    end
    local r = T.registry(); local h = T.create(r, T.definition(wrap('A', wrap('Inner', leaf))))
    call(r, 'Start', h); call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10)
    T.path(r, h, { '/A', '/A/Inner', '/A/Inner/Leaf' }); eq(#call(r, 'GetSnapshot', h).pending, 3)
    call(r, 'SetContext', h, { ready = true }); call(r, 'Tick', h, 10); T.path(r, h, { '/B' })
    eq(call(r, 'GetSnapshot', h).stats.transitions, 1)
end)
test('canExit approval is latched for its request, guard runs once', function()
    local r, guards, own = T.registry(), 0, 0
    local d = nested(); d.states[1].initial = 'Ready'
    d.transitions[1].guard = function() guards = guards + 1; return true end
    d.states[1].canExit = function() own = own + 1; return own == 1 end
    local h = T.create(r, d); call(r, 'Start', h); call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10)
    call(r, 'Tick', h, 10); call(r, 'SetContext', h, { inner = true }); call(r, 'Tick', h, 10)
    T.path(r, h, { '/B' }); eq(guards, 1); eq(own, 1)
end)
test('event FIFO survives callback/external Trigger interleaving', function()
    local r, h = T.registry()
    local d = T.definition({ id = 'A', kind = 'state', onEnter = function() call(r, 'Trigger', h, 'first') end }, nil, {
        { id = 'first', kind = 'trigger', event = 'first', from = 'A', to = 'B', priority = -1000 },
        { id = 'second', kind = 'trigger', event = 'second', from = 'A', to = 'C', priority = 1000 },
    }); d.states[3] = { id = 'C', kind = 'state' }
    h = T.create(r, d); call(r, 'Start', h); call(r, 'Trigger', h, 'second'); call(r, 'Tick', h, 10)
    T.path(r, h, { '/B' }); eq(call(r, 'GetSnapshot', h).stats.triggersDropped, 1)
end)
test('false guard trigger is dropped and does not replay', function()
    local r = T.registry(); local d = T.definition(); d.transitions[1].guard = function(ctx) return ctx.data.ready == true end
    local h = T.create(r, d); call(r, 'Start', h); call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10)
    call(r, 'SetContext', h, { ready = true }); call(r, 'Tick', h, 10); T.path(r, h, { '/A' })
end)
test('force invalidates old request even when node remains entered', function()
    local r, signal = T.registry()
    local d = nested(); d.states[1].onExitRequest = function(ctx) signal = ctx end
    d.states[1].transitions[1].forceInstantly = true
    local h = T.create(r, d); call(r, 'Start', h); call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10)
    local old = signal
    call(r, 'SetContext', h, { next = true }); call(r, 'Tick', h, 10)
    T.error(r, 'StateCanExit', h, 'stale_token', old.statePath, old.entryToken, old.exitRequestToken)
    call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10)
    T.error(r, 'StateCanExit', h, 'stale_token', old.statePath, old.entryToken, old.exitRequestToken)
end)
test('stop/destroy exit errors clean up all entered ancestors once', function()
    for _, action in ipairs({ 'Stop', 'DestroyMachine' }) do
        local r, log = T.registry(), {}
        local d = T.definition({ id = 'A', kind = 'state', onExit = function() log[#log + 1] = 'A'; error('exit') end })
        d.kind = 'hybrid'; d.onExit = function() log[#log + 1] = 'root' end
        local h = T.create(r, d); call(r, 'Start', h); T.error(r, action, h, 'callback_error')
        eq(log, { 'A', 'root' })
        if action == 'Stop' then eq(call(r, 'GetSnapshot', h).status, 'faulted')
        else T.error(r, 'GetSnapshot', h, 'invalid_handle') end
    end
end)
test('pending locks ordinary direct requests and bounds command queue', function()
    local r = T.registry({ commandQueue = 2 })
    local h = T.create(r, T.definition({ id = 'A', kind = 'state', needsExitTime = true }))
    call(r, 'Start', h); call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10)
    T.error(r, 'RequestStateChange', h, 'pending_transition', '/', 'B')
    call(r, 'SetContext', h, { n = 1 }); call(r, 'SetContext', h, { n = 2 })
    T.error(r, 'SetContext', h, 'queue_full', { n = 3 }); call(r, 'Tick', h, 10)
    eq(call(r, 'GetSnapshot', h).context, { n = 2 })
end)
test('invalid scalar fields, depths and transition budgets are rejected', function()
    local r = T.registry()
    local d = T.definition(); d.transitions = false; T.error(r, 'CreateMachine', d, 'invalid_definition')
    d = T.definition(); d.transitions[1].priority = false; T.error(r, 'CreateMachine', d, 'invalid_definition')
    d = T.definition(); d.states[1].onLogic = 1; T.error(r, 'CreateMachine', d, 'invalid_definition')
    d = T.definition(); d.kind = 'state'; T.error(r, 'CreateMachine', d, 'invalid_definition')
    d = T.definition(); d.states = { [1] = d.states[1], [3] = d.states[2] }; T.error(r, 'CreateMachine', d, 'invalid_definition')
    local tiny = T.registry({ maxNodes = 2 }); T.error(tiny, 'CreateMachine', T.definition(), 'limit_exceeded')
    tiny = T.registry({ maxTransitions = 0 }); T.error(tiny, 'CreateMachine', T.definition(), 'limit_exceeded')
    tiny = T.registry({ maxDepth = 1 }); T.error(tiny, 'CreateMachine', T.definition(), 'limit_exceeded')
end)
test('forced exit wins over a deeper forced internal transition', function()
    local r = T.registry()
    local d = T.definition({ id = 'A', kind = 'machine', initial = 'Inner', needsExitTime = true,
        states = { { id = 'Inner', kind = 'machine', initial = 'X', states = {
            { id = 'X', kind = 'state' }, { id = 'Y', kind = 'state' },
        }, transitions = { { id = 'inside', kind = 'poll', from = 'X', to = 'Y', forceInstantly = true,
            guard = function(ctx) return ctx.data.go == true end } } } },
        transitions = { { id = 'exit', kind = 'poll', from = 'Inner', to = '$exit', forceInstantly = true,
            guard = function(ctx) return ctx.data.go == true end } },
    })
    local h = T.create(r, d); call(r, 'Start', h); call(r, 'Trigger', h, 'go'); call(r, 'Tick', h, 10)
    T.path(r, h, { '/A', '/A/Inner', '/A/Inner/X' })
    call(r, 'SetContext', h, { go = true }); call(r, 'Tick', h, 10); T.path(r, h, { '/B' })
end)
print(('ExHFSM: %d tests passed'):format(T.count))
