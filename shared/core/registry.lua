local U = require 'shared.core.util'
local Compiler = require 'shared.core.compiler'
local Engine = require 'shared.core.engine'
local R = {}
R.__index = R

function R.new(config, adapter)
    local self = setmetatable({ config = config, adapter = adapter, instances = {}, order = {},
        owners = {}, callbackDepth = 0, sequence = 0 }, R)
    self.engineAdapter = { token = adapter.token, invoke = function(fn, ctx)
        self.callbackDepth = self.callbackDepth + 1
        local ok, accepted, value = pcall(adapter.invoke, fn, ctx)
        self.callbackDepth = self.callbackDepth - 1
        if not ok then return false, accepted end
        return accepted, value
    end }
    return self
end

function R:create(owner, definition, options)
    if type(owner) ~= 'string' or owner == '' then return nil, 'not_owner' end
    if options == nil then options = {} end
    if type(options) ~= 'table' or getmetatable(options) then return nil, 'invalid_argument' end
    if #self.order >= self.config.maxInstances or (self.owners[owner] or 0) >= self.config.maxOwnerInstances then
        return nil, 'limit_exceeded'
    end
    local driver = options.driver or 'auto'
    if driver ~= 'auto' and driver ~= 'manual' then return nil, 'invalid_argument' end
    if options.driver == false or options.label ~= nil and not U.string(options.label, 128) then return nil, 'invalid_argument' end
    if driver == 'manual' and options.tickIntervalMs ~= nil then return nil, 'invalid_argument' end
    local interval = options.tickIntervalMs == nil and self.config.tickIntervalMs or options.tickIntervalMs
    if not U.integer(interval, 10, 60000) then return nil, 'invalid_argument' end
    local keys = options.debugContextKeys == nil and {} or options.debugContextKeys
    if not U.array(keys) or #keys > 128 then return nil, 'invalid_argument' end
    for _, key in ipairs(keys) do if not U.string(key, 128) then return nil, 'invalid_argument' end end
    local context, err = U.data(options.context == nil and {} or options.context,
        self.config.contextBytes, self.config.dataDepth, self.adapter.encode)
    if not context then return nil, err end
    local compiled
    compiled, err = Compiler.compile(definition, self.config, self.adapter.callable)
    if not compiled then return nil, err end
    local handle = self.adapter.token()
    local machine = Engine.new(compiled, { handle = handle, owner = owner, side = self.adapter.side,
        context = context, label = options.label or compiled.root.id, debugContextKeys = U.copy(keys) }, self.engineAdapter, self.config)
    machine.driver, machine.interval = driver, interval
    machine:publish()
    self.instances[handle] = machine
    self.order[#self.order + 1] = handle
    self.owners[owner] = (self.owners[owner] or 0) + 1
    return handle
end

function R:remove(machine)
    self.instances[machine.handle] = nil
    for i, handle in ipairs(self.order) do if handle == machine.handle then table.remove(self.order, i); break end end
    self.owners[machine.owner] = self.owners[machine.owner] - 1
    if self.owners[machine.owner] == 0 then self.owners[machine.owner] = nil end
    -- Ensure retained local references cannot retain user callbacks after destroy.
    machine.compiled, machine.root, machine.active, machine.snapshot = nil, nil, {}, nil
    machine.commands, machine.events = {}, {}
end

function R:summary(machine)
    return { handle = machine.handle, label = machine.label, owner = machine.owner,
        side = machine.side, status = machine.status }
end

function R:list(owner)
    local result = {}
    for _, handle in ipairs(self.order) do
        local machine = self.instances[handle]
        if owner == nil or machine.owner == owner then result[#result + 1] = self:summary(machine) end
    end
    return result
end

function R:queue(machine, command)
    if #machine.commands >= self.config.commandQueue then return false, 'queue_full' end
    machine.commands[#machine.commands + 1] = command
    return true
end

local queries = { CreateMachine = true, GetGraph = true, GetSnapshot = true, ListMachines = true }
local lifecycle = { Start = true, Stop = true, Tick = true, DestroyMachine = true }
function R:call(owner, name, handle, ...)
    local failure = false
    if queries[name] then failure = nil end
    if type(owner) ~= 'string' or owner == '' then return failure, 'not_owner' end
    if name == 'CreateMachine' then return self:create(owner, handle, ...) end
    if name == 'ListMachines' then return self:list(owner) end
    if type(handle) ~= 'string' or not self.instances[handle] then return failure, 'invalid_handle' end
    local m = self.instances[handle]
    if m.owner ~= owner then return failure, 'not_owner' end
    if name == 'GetSnapshot' then return U.copy(m.snapshot) end
    if name == 'GetGraph' then return U.copy(m.compiled.graph) end
    if lifecycle[name] and self.callbackDepth > 0 then return false, 'callback_reentry' end
    local a, b, c = ...
    if name == 'Trigger' then
        if m.status ~= 'running' then return false, 'invalid_status' end
        if not U.string(a, 64) then return false, 'invalid_argument' end
        local payload, err = U.data(b == nil and {} or b, self.config.payloadBytes, self.config.dataDepth, self.adapter.encode)
        if not payload then return false, err end
        local queued = #m.events
        for _, command in ipairs(m.commands) do if command.kind == 'trigger' then queued = queued + 1 end end
        if queued >= self.config.eventQueue then return false, 'queue_full' end
        m.eventSequence = m.eventSequence + 1
        local event = { name = a, payload = payload, sequence = m.eventSequence }
        -- All callback-triggered commands cross the same next-step boundary.
        if m.busy or self.callbackDepth > 0 then return self:queue(m, { kind = 'trigger', event = event }) end
        m.events[#m.events + 1] = event
        return true
    elseif name == 'SetContext' then
        if m.status == 'faulted' then return false, 'invalid_status' end
        local data, err = U.data(a, self.config.contextBytes, self.config.dataDepth, self.adapter.encode)
        if not data then return false, err end
        if m.status == 'running' or m.busy then return self:queue(m, { kind = 'context', data = data }) end
        m.context = data; m:publish(); return true
    elseif name == 'RequestStateChange' then
        if m.status ~= 'running' then return false, 'invalid_status' end
        if type(a) ~= 'string' or not U.id(b) or (c ~= nil and (type(c) ~= 'table' or getmetatable(c))) then
            return false, 'invalid_argument'
        end
        c = c or {}
        for _, key in ipairs({ 'forceInstantly', 'reenter' }) do
            if c[key] ~= nil and type(c[key]) ~= 'boolean' then return false, 'invalid_argument' end
        end
        local scope = m.active[a]
        if not scope or not scope.child then return false, 'inactive_scope' end
        if not scope.node.children[b] then return false, 'invalid_argument' end
        if scope.pending and not c.forceInstantly then return false, 'pending_transition' end
        if scope.child.node.id == b and not c.reenter then return true end
        return self:queue(m, { kind = 'request', path = a, target = b, token = scope.token,
            forceInstantly = c.forceInstantly == true, reenter = c.reenter == true })
    elseif name == 'StateCanExit' then
        if m.status ~= 'running' then return false, 'invalid_status' end
        if type(a) ~= 'string' or type(b) ~= 'string' or type(c) ~= 'string' then return false, 'invalid_argument' end
        return m:signal(a, b, c)
    end
    if m.busy then return false, 'busy' end
    if name == 'Start' then
        local ok, err = m:start()
        if ok then m.lastWall = self.adapter.now(); m.due = m.lastWall + m.interval end
        return ok, err
    elseif name == 'Stop' then return m:stop()
    elseif name == 'DestroyMachine' then
        local ok, err = m:stop('destroy')
        self:remove(m)
        return ok, err
    elseif name == 'Tick' then
        if m.driver ~= 'manual' then return false, 'wrong_driver' end
        if not U.integer(a, 1, 60000) then return false, 'invalid_argument' end
        return m:step(a)
    elseif name == 'SetTickInterval' then
        if m.status == 'faulted' then return false, 'invalid_status' end
        if m.driver ~= 'auto' then return false, 'wrong_driver' end
        if not U.integer(a, 10, 60000) then return false, 'invalid_argument' end
        m.interval, m.due = a, self.adapter.now() + a
        return true
    end
    return false, 'invalid_argument'
end

function R:cleanup(owner)
    local handles = U.copy(self.order)
    for _, handle in ipairs(handles) do
        local m = self.instances[handle]
        if owner == nil or m.owner == owner then
            -- The owner's VM may already be unavailable. Release unconditionally.
            pcall(function() m:stop('destroy') end)
            self:remove(m)
        end
    end
end

function R:debugSnapshot(handle)
    local m = self.instances[handle]
    if not m then return nil end
    local snapshot = U.copy(m.snapshot)
    snapshot.context = {}
    for _, key in ipairs(m.debugContextKeys) do snapshot.context[key] = U.copy(m.snapshot.context[key]) end
    -- Error strings can contain user data / code; only the owner sees messages.
    if snapshot.lastError then snapshot.lastError.message = 'callback_error (owner snapshot contains details)' end
    snapshot.additionalErrors = nil
    for _, pending in ipairs(snapshot.pending) do
        for _, waiting in ipairs(pending.waiting) do waiting.entryToken, waiting.exitRequestToken = nil, nil end
    end
    return snapshot
end

return R
