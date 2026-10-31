local U = require 'shared.core.util'
local C = {}
local callbacks = { 'onEnter', 'onLogic', 'onExit', 'onExitRequest', 'canExit' }

function C.compile(definition, config, callable)
    local seen, nodes, transitions, byPath = {}, {}, {}, {}
    local failure
    local function fail(code) failure = failure or code or 'invalid_definition'; return nil end
    local function build(d, parent, depth)
        if type(d) ~= 'table' or getmetatable(d) or seen[d] then return fail() end
        seen[d] = true
        if depth > config.maxDepth or #nodes >= config.maxNodes then return fail('limit_exceeded') end
        if not U.id(d.id) or (d.kind ~= 'state' and d.kind ~= 'machine' and d.kind ~= 'hybrid') then return fail() end
        if d.label ~= nil and not U.string(d.label, 128) then return fail() end
        if d.needsExitTime ~= nil and type(d.needsExitTime) ~= 'boolean' then return fail() end
        if not parent and (d.kind == 'state' or d.needsExitTime) then return fail() end
        local n = { id = d.id, kind = d.kind, label = d.label or d.id,
            needsExitTime = d.needsExitTime == true, parent = parent,
            path = parent and ((parent.path == '/' and '' or parent.path) .. '/' .. d.id) or '/',
            states = {}, children = {}, transitions = {}, initial = d.initial }
        for _, key in ipairs(callbacks) do
            if d[key] ~= nil then
                if d.kind == 'machine' or not callable(d[key]) then return fail() end
                n[key] = d[key]
            end
        end
        nodes[#nodes + 1], byPath[n.path] = n, n
        if n.kind == 'state' then
            if d.states ~= nil or d.transitions ~= nil or d.initial ~= nil then return fail() end
            return n
        end
        if not U.array(d.states) or #d.states == 0 or not U.id(d.initial) then return fail() end
        for _, child in ipairs(d.states) do
            local c = build(child, n, depth + 1)
            if not c then return nil end
            if n.children[c.id] then return fail() end
            n.states[#n.states + 1], n.children[c.id] = c, c
        end
        if not n.children[n.initial] or (d.transitions ~= nil and not U.array(d.transitions)) then return fail() end
        local ids, hasExit = {}, false
        for index, t in ipairs(d.transitions or {}) do
            if #transitions >= config.maxTransitions then return fail('limit_exceeded') end
            if type(t) ~= 'table' or getmetatable(t) or not U.id(t.id) or ids[t.id] then return fail() end
            if t.kind ~= 'poll' and t.kind ~= 'trigger' then return fail() end
            if type(t.from) ~= 'string' or (t.from ~= '*' and not n.children[t.from]) then return fail() end
            if type(t.to) ~= 'string' or (t.to ~= '$exit' and not n.children[t.to]) then return fail() end
            if t.to == '$exit' and not parent then return fail() end
            if t.kind == 'trigger' and not U.string(t.event, 64) or t.kind == 'poll' and t.event ~= nil then return fail() end
            if t.guard ~= nil and not callable(t.guard) then return fail() end
            if not U.integer(t.priority == nil and 0 or t.priority, -1000, 1000) then return fail() end
            for _, key in ipairs({ 'forceInstantly', 'reenter' }) do
                if t[key] ~= nil and type(t[key]) ~= 'boolean' then return fail() end
            end
            local compiled = { id = t.id, kind = t.kind, from = t.from, to = t.to, event = t.event,
                guard = t.guard, priority = t.priority or 0, forceInstantly = t.forceInstantly == true,
                reenter = t.reenter == true, index = index, machinePath = n.path }
            n.transitions[#n.transitions + 1], transitions[#transitions + 1] = compiled, compiled
            ids[t.id], hasExit = true, hasExit or t.to == '$exit'
        end
        if n.needsExitTime and not hasExit then return fail('missing_exit_transition') end
        table.sort(n.transitions, function(a, b)
            if a.priority ~= b.priority then return a.priority > b.priority end
            if (a.from == '*') ~= (b.from == '*') then return a.from == '*' end
            return a.index < b.index
        end)
        return n
    end
    local root = build(definition, nil, 1)
    if not root then return nil, failure end
    local graph = { graphVersion = 1, rootId = root.id, nodes = {}, transitions = {} }
    for _, n in ipairs(nodes) do
        graph.nodes[#graph.nodes + 1] = { path = n.path, parentPath = n.parent and n.parent.path,
            id = n.id, label = n.label, kind = n.kind, initial = n.initial, needsExitTime = n.needsExitTime }
    end
    for _, t in ipairs(transitions) do
        graph.transitions[#graph.transitions + 1] = { machinePath = t.machinePath, id = t.id,
            kind = t.kind, from = t.from, to = t.to, event = t.event, priority = t.priority,
            forceInstantly = t.forceInstantly, reenter = t.reenter, hasGuard = t.guard ~= nil }
    end
    return { root = root, byPath = byPath, graph = graph }
end

return C
