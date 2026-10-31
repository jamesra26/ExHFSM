local T = require 'tests.support'
local Scheduler = require 'shared.core.scheduler'
for _, debugEnabled in ipairs({ false, true }) do
    for _, count in ipairs({ 100, 500, 1000 }) do
        collectgarbage('collect')
        local baseline, callbacks = collectgarbage('count'), 0
        local r, wall = T.registry()
        local handles, rejected = {}, 0
        for i = 1, count do
            local owner = 'owner-' .. math.ceil(i / 128)
            local d = T.definition({ id = 'A', kind = 'state', onLogic = function() callbacks = callbacks + 1 end })
            local h = r:call(owner, 'CreateMachine', d, { driver = 'auto' })
            if h then r:call(owner, 'Start', h); handles[#handles + 1] = h else rejected = rejected + 1 end
        end
        local scheduler = Scheduler.new(r, r.adapter.now, 2)
        local start, slowSteps, maxMs = os.clock(), 0, 0
        for step = 1, 50 do
            wall(step * 100)
            local before = os.clock()
            scheduler:pump()
            -- Model the specified maximum eight subscriptions, at 5 Hz.
            if debugEnabled and step % 2 == 0 then
                for i = 1, math.min(8, #handles) do T.encode(r:debugSnapshot(handles[i])) end
            end
            local ms = (os.clock() - before) * 1000
            maxMs = math.max(maxMs, ms)
            if ms > 16.67 then slowSteps = slowSteps + 1 end
        end
        local elapsed = (os.clock() - start) * 1000
        print(('BENCH debug=%s requested=%d accepted=%d rejected=%d callbacks=%d totalMs=%.2f averageMs=%.2f maxMs=%.2f stepsOver16.67ms=%d memoryKiB=%.1f'):format(
            tostring(debugEnabled), count, #handles, rejected, callbacks, elapsed, elapsed / 50, maxMs, slowSteps, collectgarbage('count') - baseline))
        r:cleanup()
    end
end
local r, accepted, rejected = T.registry(), 0, 0
for _ = 1, 1000 do
    if r:call('single-owner', 'CreateMachine', T.definition()) then accepted = accepted + 1 else rejected = rejected + 1 end
end
print(('QUOTA single-owner requested=1000 accepted=%d rejected=%d'):format(accepted, rejected))
assert(accepted == 128 and rejected == 872)
