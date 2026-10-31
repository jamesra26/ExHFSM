-- One fair due-time queue per side. A due list is rebuilt once per pump;
-- sorting <= 1024 roots avoids unbounded stale heap entries after interval edits.
local S = {}
S.__index = S
function S.new(registry, now, budget)
    return setmetatable({ registry = registry, now = now, budget = budget,
        metrics = { ticks = 0, overdueMs = 0, discardedMs = 0, deferred = 0 } }, S)
end
function S:pump()
    local started, due, nextAt = self.now(), {}, nil
    for index, handle in ipairs(self.registry.order) do
        local m = self.registry.instances[handle]
        if m.driver == 'auto' and m.status == 'running' and not m.busy then
            if m.due <= started then due[#due + 1] = { machine = m, index = index }
            elseif not nextAt or m.due < nextAt then nextAt = m.due end
        end
    end
    table.sort(due, function(a, b)
        if a.machine.due ~= b.machine.due then return a.machine.due < b.machine.due end
        return a.index < b.index
    end)
    for i, item in ipairs(due) do
        if i > 1 and self.now() - started >= self.budget then
            self.metrics.deferred = self.metrics.deferred + #due - i + 1
            return 10
        end
        local m, wall = item.machine, self.now()
        if self.registry.instances[m.handle] and m.status == 'running' then
            local elapsed = math.max(1, wall - m.lastWall)
            self.metrics.overdueMs = self.metrics.overdueMs + math.max(0, wall - m.due)
            self.metrics.discardedMs = self.metrics.discardedMs + math.max(0, elapsed - 60000)
            m.lastWall, m.due = wall, wall + m.interval
            m:step(math.min(60000, elapsed))
            self.metrics.ticks = self.metrics.ticks + 1
            if m.status == 'running' and (not nextAt or m.due < nextAt) then nextAt = m.due end
        end
    end
    return nextAt and math.max(10, math.min(500, nextAt - self.now())) or 500
end
-- Works across the signed and unsigned 32-bit GetGameTimer boundaries.
function S.clock(raw)
    local last, total = raw() % 4294967296, 0
    return function()
        local current = raw() % 4294967296
        total = total + (current - last) % 4294967296
        last = current
        return total
    end
end
return S
