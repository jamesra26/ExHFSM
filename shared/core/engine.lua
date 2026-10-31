local U = require 'shared.core.util'
local E = {}
E.__index = E

function E.new(compiled, options, adapter, config)
    return setmetatable({ compiled = compiled, config = config, adapter = adapter,
        handle = options.handle, owner = options.owner, side = options.side, label = options.label,
        context = options.context, debugContextKeys = options.debugContextKeys,
        status = 'stopped', tick = 0, nowMs = 0, dtMs = 0, version = 0,
        events = {}, commands = {}, trace = {}, traceSequence = 0, eventSequence = 0,
        active = {}, stats = { transitions = 0, triggersDropped = 0, commandsDropped = 0 },
    }, E)
end

function E:record(kind, state, candidate, reason)
    self.traceSequence = self.traceSequence + 1
    local trace = self.trace
    trace[#trace + 1] = { sequence = self.traceSequence, tick = self.tick, nowMs = self.nowMs,
        kind = kind, statePath = state and state.node.path,
        transitionId = candidate and candidate.t.id, reason = reason }
    if #trace > self.config.traceSize then table.remove(trace, 1) end
end

function E:ctx(state, candidate, reason)
    local t = candidate and candidate.t
    return { handle = self.handle, owner = self.owner, side = self.side,
        statePath = state.node.path, machinePath = state.node.parent and state.node.parent.path or '/',
        entryToken = state.token, exitRequestToken = state.request and state.request.token,
        tick = self.tick, dtMs = self.dtMs, nowMs = self.nowMs, elapsedMs = self.nowMs - state.enteredAt,
        data = U.copy(self.context), event = candidate and U.copy(candidate.event),
        transition = t and { machinePath = t.machinePath, id = t.id, from = t.from, to = t.to,
            forceInstantly = t.forceInstantly }, reason = reason or 'transition' }
end

function E:call(state, phase, candidate, reason, boolean)
    local fn = phase == 'guard' and candidate.t.guard or state.node[phase]
    if not fn then return true end
    local ok, result = self.adapter.invoke(fn, self:ctx(state, candidate, reason))
    if ok and boolean and type(result) ~= 'boolean' then ok, result = false, 'expected boolean' end
    if not ok then
        local err = { code = 'callback_error', phase = phase, statePath = state.node.path,
            tick = self.tick, message = tostring(result):sub(1, 1024) }
        if not self.lastError then self.lastError = err else
            self.additionalErrors = self.additionalErrors or {}
            if #self.additionalErrors < self.config.maxDepth then self.additionalErrors[#self.additionalErrors + 1] = err end
        end
        self.failed = true
        return false
    end
    if boolean then return result end
    return true
end

function E:enter(node, parent, candidate, reason)
    local state = { node = node, parent = parent, token = self.adapter.token(), enteredAt = self.nowMs }
    self.active[node.path] = state
    if parent then parent.child = state else self.root = state end
    self:record('enter', state, candidate, reason)
    if not self:call(state, 'onEnter', candidate, reason) then return end
    if node.kind ~= 'state' then self:enter(node.children[node.initial], state, candidate, reason) end
end

function E:leave(state, candidate, reason)
    if not state then return end
    if state.child then self:leave(state.child, candidate, reason); state.child = nil end
    -- Remove before invoking Exit, including an Exit that throws.
    self.active[state.node.path] = nil
    if not state.exited then
        state.exited = true
        self:record('exit', state, candidate, reason)
        self:call(state, 'onExit', candidate, reason)
    end
    state.pending, state.request = nil, nil
end

function E:clear(reason)
    self:leave(self.root, nil, reason)
    self.root, self.active, self.events, self.commands = nil, {}, {}, {}
end

function E:finish()
    if self.failed then
        self:record('fault', nil, nil, self.lastError.phase)
        self:clear('fault')
        self.status = 'faulted'
    end
    self.busy = false
    self:publish()
    if self.failed then return false, 'callback_error' end
    return true
end

function E:publish()
    self.version = self.version + 1
    local snapshot = { handle = self.handle, owner = self.owner, side = self.side, label = self.label,
        status = self.status, snapshotVersion = self.version, graphVersion = self.compiled.graph.graphVersion,
        tick = self.tick, nowMs = self.nowMs, activePath = {}, context = U.copy(self.context),
        pending = {}, trace = U.copy(self.trace), lastError = U.copy(self.lastError),
        additionalErrors = U.copy(self.additionalErrors), stats = U.copy(self.stats) }
    local state = self.root
    while state do
        if state.parent then snapshot.activePath[#snapshot.activePath + 1] = state.node.path end
        if state.pending then
            local p, waiting, child = state.pending, {}, state.child
            while child do
                if child.request then waiting[#waiting + 1] = {
                    statePath = child.node.path, entryToken = child.token,
                    exitRequestToken = child.request.token, ready = child.request.ready == true,
                } end
                child = child.child
            end
            snapshot.pending[#snapshot.pending + 1] = { machinePath = state.node.path,
                from = p.t.from, to = p.t.to, transitionId = p.t.id,
                requestedAtMs = p.at, waiting = waiting,
                warning = self.nowMs - p.at >= self.config.pendingWarningMs }
        end
        state = state.child
    end
    self.snapshot = snapshot
end

function E:start()
    if self.status ~= 'stopped' then return false, 'invalid_status' end
    self.busy, self.failed, self.status = true, false, 'running'
    self.tick, self.nowMs, self.dtMs = 0, 0, 0
    self.events, self.commands = {}, {}
    self:enter(self.compiled.root, nil, nil, 'start')
    return self:finish()
end

function E:stop(reason)
    if self.status == 'faulted' or self.status == 'stopped' then return true end
    self.busy, self.dtMs = true, 0
    self:clear(reason or 'stop')
    self.status = 'stopped'
    return self:finish()
end

function E:signal(path, entryToken, requestToken)
    local state = self.active[path]
    if not state or state.token ~= entryToken then return false, 'stale_token' end
    if not state.request then return false, state.hadExitRequest and 'stale_token' or 'no_pending_exit' end
    if state.request.token ~= requestToken then return false, 'stale_token' end
    state.request.allowed = true
    return true
end

function E:cancel(state)
    if not state then return end
    state.pending, state.request = nil, nil
    self:cancel(state.child)
end

function E:select(state, force, exits)
    local child = state.child
    if not child then return end
    if not exits then
        for _, command in ipairs(self.requests or {}) do
            if not command.used and command.path == state.node.path and command.forceInstantly == force then
                command.used = true
                if command.token == state.token and (command.target ~= child.node.id or command.reenter) then
                    return { t = { id = '$request', machinePath = state.node.path, from = child.node.id,
                        to = command.target, forceInstantly = force, reenter = command.reenter }, at = self.nowMs }
                end
                self:record('command_dropped', state, nil, 'stale_command')
                self.stats.commandsDropped = self.stats.commandsDropped + 1
            end
        end
    end
    local function matches(t, event)
        if t.forceInstantly ~= force or (t.to == '$exit') ~= exits then return false end
        if exits and not state.request then return false end
        if t.from ~= '*' and t.from ~= child.node.id then return false end
        if t.to == child.node.id and not t.reenter then return false end
        if event then return t.kind == 'trigger' and t.event == event.name end
        return t.kind == 'poll'
    end
    local function check(event)
        for _, t in ipairs(state.node.transitions) do
            if matches(t, event) then
                local candidate = { t = t, event = event and { name = event.name,
                    payload = event.payload, sequence = event.sequence }, at = self.nowMs }
                local accepted = self:call(child, 'guard', candidate, 'transition', true)
                if self.config.traceGuards then self:record('guard', child, candidate, tostring(accepted)) end
                if self.failed then return end
                if accepted then
                    if event then event.used = true end
                    return candidate
                end
            end
        end
    end
    for _, event in ipairs(self.batch or {}) do
        if not event.used then
            local candidate = check(event)
            if candidate or self.failed then return candidate end
        end
    end
    return check(nil)
end

function E:setPending(state, candidate)
    state.pending = candidate
    self:record('pending', state.child, candidate)
end

function E:ready(state, candidate, scan)
    if not state.node.needsExitTime or candidate.t.forceInstantly then return true end
    if not state.request then
        state.request = { token = self.adapter.token(), at = self.nowMs, candidate = candidate }
        state.hadExitRequest = true
        if not self:call(state, 'onExitRequest', candidate) then return false end
    end
    local request = state.request
    local own = request.allowed or (state.node.kind ~= 'state' and not state.node.canExit)
    if not own and state.node.canExit and (request.checkedTick ~= self.tick or request.checkedPhase ~= self.gatePhase) then
        request.checkedTick, request.checkedPhase = self.tick, self.gatePhase
        own = self:call(state, 'canExit', request.candidate, 'transition', true)
        if own then request.allowed = true end
    end
    if self.failed then return false end
    local inside = true
    if state.node.kind ~= 'state' then
        if not state.pending and scan then
            local exit = self:select(state, true, true) or (not self.failed and self:select(state, false, true))
            if exit then self:setPending(state, exit) end
        end
        inside = state.pending and state.pending.t.to == '$exit'
            and self:ready(state.child, state.pending, scan) or false
    end
    local ready = own and inside
    if ready and not request.ready then self:record('ready', state, candidate) end
    request.ready = ready
    return ready
end

function E:commit(state, candidate)
    if candidate.t.to == '$exit' then return false end
    self:leave(state.child, candidate, 'transition')
    state.child, state.pending = nil, nil
    if self.failed then return false end
    self:record('transition', state, candidate)
    self.stats.transitions = self.stats.transitions + 1
    self.committed = true
    self:enter(state.node.children[candidate.t.to], state, candidate, 'transition')
    return true
end

function E:forcePass(state)
    if not state or not state.child or self.failed then return end
    local candidate
    if state.request and not (state.pending and state.pending.t.to == '$exit' and state.pending.t.forceInstantly) then
        candidate = self:select(state, true, true)
    end
    candidate = candidate or (not self.failed and self:select(state, true, false))
    if self.failed then return end
    if candidate then
        if candidate.t.to == '$exit' then
            self:cancel(state.child)
            self:setPending(state, candidate)
            -- This scope won the forced pass. Do not let a deeper forced
            -- transition cancel the exit just selected by its ancestor.
            return
        else
            -- Cancel the affected ancestor exit chain; old async permits expire.
            self:cancel(self.root)
            self:commit(state, candidate)
            return
        end
    end
    self:forcePass(state.child)
end

function E:advance(state, scan)
    if not state or not state.child or self.failed or self.committed then return end
    if not state.pending and scan then
        local candidate
        if state.request then candidate = self:select(state, false, true) end
        candidate = candidate or (not self.failed and self:select(state, false, false))
        if candidate then self:setPending(state, candidate) end
    end
    if self.failed then return end
    if state.pending then
        if self:ready(state.child, state.pending, scan) and state.pending.t.to ~= '$exit' then
            self:commit(state, state.pending)
            return
        end
    end
    self:advance(state.child, scan)
    -- A child exit can become ready without spending the structural budget.
    if not self.committed and not self.failed and state.pending and state.pending.t.to ~= '$exit'
        and self:ready(state.child, state.pending, false) then self:commit(state, state.pending) end
end

function E:step(dt)
    if self.status ~= 'running' then return false, 'invalid_status' end
    self.busy, self.committed = true, false
    self.tick, self.nowMs, self.dtMs = self.tick + 1, self.nowMs + dt, dt
    local commands = self.commands
    self.commands, self.requests = {}, {}
    for _, command in ipairs(commands) do
        if command.kind == 'context' then self.context = command.data
        elseif command.kind == 'trigger' then self.events[#self.events + 1] = command.event
        else
            local scope = self.active[command.path]
            if scope and scope.token == command.token and (not scope.pending or command.forceInstantly) then
                self.requests[#self.requests + 1] = command
            else
                self.stats.commandsDropped = self.stats.commandsDropped + 1
                self:record('command_dropped', scope, nil, 'stale_command')
            end
        end
    end
    -- A callback command and an outside Trigger can interleave between steps.
    table.sort(self.events, function(a, b) return a.sequence < b.sequence end)
    self.batch = {}
    for _ = 1, math.min(#self.events, self.config.eventBatch) do
        self.batch[#self.batch + 1] = table.remove(self.events, 1)
    end
    self.gatePhase = 'before'
    self:forcePass(self.root)
    if not self.committed then self:advance(self.root, true) end
    local state = self.root
    while state and not self.failed do
        self:call(state, 'onLogic', state.request and state.request.candidate, 'transition')
        state = state.child
    end
    self.gatePhase = 'after'
    if not self.committed and not self.failed then self:advance(self.root, false) end
    for _, event in ipairs(self.batch) do
        if not event.used then
            self.stats.triggersDropped = self.stats.triggersDropped + 1
            self:record('trigger_dropped', nil, nil, 'unhandled')
        end
    end
    for _, command in ipairs(self.requests) do
        if not command.used then
            self.stats.commandsDropped = self.stats.commandsDropped + 1
            self:record('command_dropped', nil, nil, 'stale_command')
        end
    end
    self.batch, self.requests = nil, nil
    return self:finish()
end

return E
